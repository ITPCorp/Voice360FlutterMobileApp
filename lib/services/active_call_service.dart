import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:get/get.dart';
import 'package:itp_voice/routes.dart';
import 'package:itp_voice/services/app_wake/call_wake_service.dart';
import 'package:itp_voice/services/call_recording.dart';
import 'package:itp_voice/services/ringback_tone.dart';
import 'package:itp_voice/services/sip_settings.dart';
import 'package:sip_ua/sip_ua.dart';
// EventSdp and SdpType are not exported by sip_ua.dart.
// ignore: implementation_imports
import 'package:sip_ua/src/event_manager/internal_events.dart';

void _log(String m) {
  // ignore: avoid_print
  print('[ActiveCall] $m');
}

/// The call in progress, for every kind of call (outbound, in-app incoming,
/// woken by a push), independent of which screen is showing.
///
/// Before this, the call's state (mute, speaker, streams, timer) lived in the
/// call screen's controller, which GetX disposes when the screen is popped:
/// Android Back left the call running with its mic stream disposed and no way
/// back to it. Now the state lives here, the call screen only shows it, a bar
/// on every screen leads back, and on Android an ongoing-call notification
/// (foreground service, phoneCall type) does the same from anywhere.
class ActiveCallService with WidgetsBindingObserver implements SipUaHelperListener {
  ActiveCallService._();
  static final ActiveCallService instance = ActiveCallService._();

  static const MethodChannel _channel = MethodChannel('voice360/app_wake');

  final Rxn<Call> call = Rxn<Call>();
  final Rx<CallStateEnum> state = CallStateEnum.NONE.obs;
  final RxString peerName = ''.obs;
  final RxString peerNumber = ''.obs;
  final RxBool muted = false.obs;
  /// True while the audio route is the loudspeaker (kept in sync with [route]).
  final RxBool speaker = false.obs;

  /// Real current audio route: speaker | earpiece | bluetooth | wired.
  final RxString route = 'earpiece'.obs;
  final RxList<String> routes = <String>['earpiece', 'speaker'].obs;
  final RxnString bluetoothName = RxnString();
  /// Last native route state (with one row per Bluetooth device), for the picker.
  Map? routeSnapshot;
  Timer? _routePoll;
  int _lastRouteSequence = 0;
  final RxBool hold = false.obs;
  final RxString elapsed = ''.obs;
  final RxString currentRoute = ''.obs;
  DateTime? connectedAt;

  MediaStream? localStream;
  MediaStream? remoteStream;

  Timer? _ticker;
  bool _initialized = false;
  bool _notifShown = false;
  bool _ending = false;

  final RingbackTone _ringback = RingbackTone((on) {
    _channel.invokeMethod<void>('ringback', {'on': on}).catchError((Object e) => _log('ringback failed: $e'));
  });

  SIPUAHelper get helper => SipHolder.helper;

  bool get hasCall => call.value != null;
  bool get isIncomingRinging =>
      call.value?.direction == Direction.incoming && !_connectedStates.contains(state.value);
  bool get isConnected => _connectedStates.contains(state.value);

  static const _connectedStates = {
    CallStateEnum.ACCEPTED,
    CallStateEnum.CONFIRMED,
    CallStateEnum.STREAM,
    CallStateEnum.HOLD,
    CallStateEnum.UNHOLD,
    CallStateEnum.MUTED,
    CallStateEnum.UNMUTED,
  };

  /// Show the "On call" bar: a call exists and the call screen is not on top.
  bool get barVisible => hasCall && currentRoute.value != Routes.CALL_SCREEN_ROUTE;

  void init() {
    if (_initialized) return;
    _initialized = true;
    helper.addSipUaHelperListener(this);
    WidgetsBinding.instance.addObserver(this);
  }

  // ─────────────────────────── SIP events ───────────────────────────

  @override
  void callStateChanged(Call c, CallState s) {
    final current = call.value;
    switch (s.state) {
      case CallStateEnum.CALL_INITIATION:
        if (current == null || _ended(current)) _start(c);
        return;
      case CallStateEnum.STREAM:
        if (current?.id != c.id) return;
        final stream = s.stream;
        if (stream == null) return;
        if (s.originator == Originator.remote) {
          remoteStream = stream;
          unawaited(refreshRoute());
        } else {
          for (final t in stream.getAudioTracks()) {
            t.enabled = !muted.value;
          }
          localStream = stream;
        }
        _syncProximity();
        return;
      case CallStateEnum.MUTED:
        if (current?.id == c.id && (s.audio ?? false)) muted.value = true;
        _pushNotification();
        return;
      case CallStateEnum.UNMUTED:
        if (current?.id == c.id && (s.audio ?? false)) muted.value = false;
        _pushNotification();
        return;
      case CallStateEnum.HOLD:
      case CallStateEnum.UNHOLD:
        if (current?.id == c.id) {
          hold.value = s.state == CallStateEnum.HOLD;
          _syncProximity();
        }
        return;
      case CallStateEnum.ENDED:
      case CallStateEnum.FAILED:
        if (current?.id == c.id) _clear();
        return;
      default:
        if (current?.id != c.id) return;
        state.value = s.state;
        if (s.state == CallStateEnum.PROGRESS) _ringback.ringing();
        final answered =
            s.state == CallStateEnum.ACCEPTED || s.state == CallStateEnum.CONFIRMED;
        if (answered) {
          _ringback.finish();
          CallRecordingService.instance.answered(_sipCallId(c));
        }
        if (answered &&
            connectedAt == null &&
            CallWakeService.instance.androidWakeFor(c.id) == null) {
          _startConnectedCall(DateTime.now());
        }
        _pushNotification();
    }
  }

  /// The SIP Call-ID (not [Call.id], which appends our tag): how the server
  /// knows this call.
  static String? _sipCallId(Call c) {
    try {
      return c.session.request.call_id?.toString();
    } catch (_) {
      return null;
    }
  }

  bool _ended(Call c) => c.state == CallStateEnum.ENDED || c.state == CallStateEnum.FAILED;

  void _start(Call c) {
    _ending = false;
    CallRecordingService.instance.ended();
    if (Platform.isIOS) {
      unawaited(_channel.invokeMethod<void>('audioCallStarted'));
    }
    call.value = c;
    state.value = CallStateEnum.CALL_INITIATION;
    connectedAt = null;
    elapsed.value = '';
    muted.value = false;
    speaker.value = false;
    hold.value = false;
    localStream = null;
    remoteStream = null;
    final (name, number) = _peer(c);
    peerName.value = name;
    peerNumber.value = number;
    _log('call ${c.id} ${c.direction == Direction.incoming ? 'from' : 'to'} $number');
    // An incoming call that is still ringing is shown by the call screen or
    // the system call UI; the ongoing notification starts once it is answered.
    if (c.direction != Direction.incoming) {
      _pushNotification();
      _ringback.begin();
      // The far end's own audio (183 with SDP, or the answer) replaces our tone.
      c.session.on(EventSdp(), (EventSdp e) {
        if (e.originator == Originator.remote && call.value?.id == c.id) _ringback.finish();
      });
    } else {
      _ringback.finish();
    }
  }

  void _clear() {
    _log('call ${call.value?.id} ended');
    _ringback.finish();
    call.value = null;
    CallRecordingService.instance.ended();
    _syncProximity();
    state.value = CallStateEnum.NONE;
    connectedAt = null;
    elapsed.value = '';
    _ticker?.cancel();
    _ticker = null;
    _routePoll?.cancel();
    _routePoll = null;
    route.value = 'earpiece';
    try {
      localStream?.getTracks().forEach((t) => t.stop());
      localStream?.dispose();
    } catch (_) {}
    localStream = null;
    remoteStream = null;
    muted.value = false;
    speaker.value = false;
    if (_notifShown || Platform.isIOS) {
      _notifShown = false;
      _channel.invokeMethod('callEnded').catchError((Object _) => null);
    }
  }

  void wakeAudioReady(Call c, int mediaAt) {
    if (call.value?.id != c.id || _ending || connectedAt != null) return;
    _startConnectedCall(DateTime.fromMillisecondsSinceEpoch(mediaAt));
    _pushNotification();
  }

  void _startConnectedCall(DateTime at) {
    connectedAt = at;
    _startTicker();
    _startRoutePoll();
    _syncProximity();
  }

  void _startTicker() {
    _ticker?.cancel();
    void tick() {
      final at = connectedAt;
      if (at == null) return;
      final d = DateTime.now().difference(at);
      final h = d.inHours;
      final mm = d.inMinutes.remainder(60).toString().padLeft(2, '0');
      final ss = d.inSeconds.remainder(60).toString().padLeft(2, '0');
      elapsed.value = h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
    }

    tick();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => tick());
  }

  static (String, String) _peer(Call c) {
    String name = '';
    String number = '';
    try {
      name = c.remote_display_name ?? '';
      number = c.remote_identity ?? '';
    } catch (_) {}
    if (name.isEmpty) name = number.isEmpty ? 'Caller ID unavailable' : number;
    return (name, number);
  }

  // ─────────────────────────── controls ───────────────────────────

  void setMuted(bool on) {
    final c = call.value;
    if (c == null) return;
    muted.value = on;
    try {
      on ? c.mute(true, false) : c.unmute(true, false);
    } catch (e) {
      _log('mute failed: $e');
    }
    _pushNotification();
  }

  void toggleMute() => setMuted(!muted.value);

  void setSpeaker(bool on) {
    if (on) {
      unawaited(setRoute('speaker'));
    } else {
      // Off = back to the headset if there is one, else the earpiece.
      unawaited(setRoute(routes.contains('bluetooth')
          ? 'bluetooth'
          : routes.contains('wired')
              ? 'wired'
              : 'earpiece'));
    }
  }

  void toggleSpeaker() {
    if (Platform.isIOS) {
      unawaited(setRoute('toggleSpeaker'));
    } else {
      setSpeaker(route.value != 'speaker');
    }
  }

  /// More than earpiece + speaker available: the Speaker button opens a picker.
  bool get hasRouteChoice => routes.contains('bluetooth') || routes.contains('wired');

  /// Native id of the call's system UI (Telecom connection on Android).
  String? get _nativeUuid {
    final c = call.value;
    return c?.id == null ? null : CallWakeService.instance.nativeUuidFor(c!.id!);
  }

  /// Switch the audio route. Android woken calls go through their Telecom
  /// connection (Telecom owns the route there and reverts anything else);
  /// other Android calls through WebRTC's device switch; iOS through
  /// AVAudioSession (also works under CallKit).
  /// [device] = an id from the route state's `devices` (one Bluetooth device
  /// among several, e.g. a car and a headset); null = any device of kind [r].
  Future<void> setRoute(String r, {String? device}) async {
    if (call.value == null) return;
    _log('route -> $r ${device ?? ''}');
    try {
      if (Platform.isIOS) {
        final snapshot = await _channel.invokeMapMethod('setAudioRoute', {'route': r, 'device': device});
        if (snapshot != null) applyAudioRoute(snapshot);
        return;
      } else if (Platform.isAndroid) {
        route.value = r;
        speaker.value = r == 'speaker';
        final viaTelecom = await _channel
            .invokeMethod<bool>('setAudioRoute', {'uuid': _nativeUuid, 'route': r, 'device': device});
        if (viaTelecom != true) {
          // No Telecom call (outbound, in-app incoming): the WebRTC switch that
          // already works for outbound calls. Explicit device pick only for a
          // headset.
          if (r == 'speaker' || (r == 'earpiece' && !hasRouteChoice)) {
            await Helper.setSpeakerphoneOn(r == 'speaker');
          } else {
            await Helper.selectAudioOutput(_webrtcKind(r));
          }
        }
      }
    } catch (e) {
      _log('route $r failed: $e');
    }
    _pushNotification();
    Future.delayed(const Duration(milliseconds: 400), refreshRoute);
    Future.delayed(const Duration(milliseconds: 1500), refreshRoute);
  }

  static String _webrtcKind(String r) => switch (r) {
        'speaker' => 'speaker',
        'bluetooth' => 'bluetooth',
        'wired' => 'wired-headset',
        _ => 'earpiece',
      };

  /// Read the route that is really in use (the system call UI, a headset
  /// connecting or Telecom can change it without us).
  Future<void> refreshRoute() async {
    await routeState();
  }

  /// Read and apply the native route state; returns it (the picker's rows).
  Future<Map?> routeState() async {
    if (call.value == null || kIsWeb) return null;
    try {
      final m = await _channel.invokeMethod<dynamic>('audioRoute', {'uuid': _nativeUuid});
      if (m is Map) {
        applyAudioRoute(m);
        return m;
      }
    } catch (_) {}
    return null;
  }

  void applyAudioRoute(Map snapshot) {
    if (!hasCall) return;
    // A pending method reply can arrive after a newer native route event.
    final sequence = snapshot['sequence'];
    if (sequence is int) {
      if (sequence <= _lastRouteSequence) return;
      _lastRouteSequence = sequence;
    }
    final output = snapshot['route'];
    if (output is! String) return; // No output during session activation.
    routeSnapshot = snapshot;
    final changed = output != route.value;
    route.value = output;
    speaker.value = output == 'speaker';
    final available = snapshot['available'];
    if (available is List && available.isNotEmpty) {
      routes.assignAll(available.whereType<String>());
    }
    bluetoothName.value = snapshot['bluetooth_name']?.toString();
    if (changed) _pushNotification();
  }

  void _syncProximity() {
    if (!Platform.isAndroid) return;
    final c = call.value;
    final eligible = c != null && connectedAt != null && !_ending &&
        c.voiceOnly && !hold.value && !c.session.isOnHold().containsValue(true) &&
        (localStream?.getVideoTracks().isEmpty ?? true) &&
        (remoteStream?.getVideoTracks().isEmpty ?? true);
    _channel.invokeMethod<void>('setCallProximity', {
      'eligible': eligible, 'uuid': eligible ? _nativeUuid : null,
    }).catchError((Object error) => _log('proximity update failed: $error'));
  }

  void _startRoutePoll() {
    _routePoll?.cancel();
    unawaited(refreshRoute());
    if (Platform.isIOS) return; // AVAudioSession publishes route changes.
    _routePoll = Timer.periodic(const Duration(seconds: 2), (_) => refreshRoute());
  }

  void hangup() {
    final c = call.value;
    if (c == null) return;
    try {
      _ending = true;
      _ringback.finish();
      _syncProximity();
      c.hangup();
    } catch (e) {
      _log('hangup failed: $e');
      _clear();
    }
  }

  /// Bring the in-call screen back (bar tap, notification tap, iOS return).
  void openCallScreen() {
    final c = call.value;
    if (c == null) return;
    if (Get.key.currentState == null) return;
    if (Get.currentRoute == Routes.CALL_SCREEN_ROUTE) return;
    // The call screen needs the home screen's controllers below it.
    if (Get.currentRoute == Routes.LOGIN_SCREEN_ROUTE) return;
    try {
      Get.toNamed(Routes.CALL_SCREEN_ROUTE, arguments: c);
    } catch (e) {
      _log('could not open the call screen: $e');
    }
  }

  /// Native → Dart (notification actions and taps), routed by CallWakeService.
  void onNativeAction(String action) {
    switch (action) {
      case 'open':
        openCallScreen();
        break;
      case 'mute':
        toggleMute();
        break;
      case 'speaker':
        toggleSpeaker();
        break;
      case 'hangup':
        hangup();
        break;
    }
  }

  // ─────────────── Android ongoing-call notification ───────────────

  void _pushNotification() {
    if (!Platform.isAndroid) return;
    final c = call.value;
    if (c == null) return;
    if (c.direction == Direction.incoming && !isConnected) return;
    _notifShown = true;
    _channel.invokeMethod('callOngoing', {
      'name': peerName.value,
      'number': peerNumber.value,
      'connected_at_ms': connectedAt?.millisecondsSinceEpoch ?? 0,
      'muted': muted.value,
      'speaker': speaker.value,
      'status': CallWakeService.instance.connectingCall.value?.inviteId == c.id
          ? 'Connecting…' : (isConnected ? 'On call' : 'Calling'),
    }).catchError((Object e) {
      _log('ongoing notification failed: $e');
      return null;
    });
  }

  // ─────────────────────────── lifecycle ───────────────────────────

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // iOS: the green call pill, the status bar and CallKit's app button all
    // just bring the app forward; show the call when that happens.
    // The recording state may have moved while the app was away.
    if (s == AppLifecycleState.resumed && hasCall) {
      CallRecordingService.instance.resync();
    }
    if (s == AppLifecycleState.resumed && Platform.isIOS && hasCall) {
      unawaited(refreshRoute());
      Future.delayed(const Duration(milliseconds: 300), openCallScreen);
    }
  }

  @override
  void onNewMessage(SIPMessageRequest msg) {}

  @override
  void onNewNotify(Notify ntf) {}

  @override
  void onNewReinvite(ReInvite event) {}

  @override
  void registrationStateChanged(RegistrationState state) {}

  @override
  void transportStateChanged(TransportState state) {}
}
