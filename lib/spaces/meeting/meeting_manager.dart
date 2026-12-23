// The one meeting this phone is in. Owns the MeetingSession (LiveKit) and the
// OS call (meeting_call.dart) and keeps them in step with the rest of the app:
//
//  * a Voice360 phone call (SIP) on this phone holds the meeting and the
//    meeting resumes when it ends;
//  * the OS holding the meeting (cellular call, CallKit "Hold & Accept",
//    Telecom) does the same;
//  * going to the background pauses only the camera;
//  * knocks, DMs, invites, bells and guests arriving show as notifications
//    while the app is not in front.
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:itp_voice/locator.dart';
import 'package:itp_voice/services/active_call_service.dart';
import 'package:itp_voice/services/push_service.dart';
import 'package:itp_voice/spaces/meeting/meeting_call.dart';
import 'package:itp_voice/spaces/meeting/meeting_session.dart';
import 'package:itp_voice/spaces/rules.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:permission_handler/permission_handler.dart';

void _log(String m) {
  // ignore: avoid_print
  print('[SpacesMeeting] $m');
}

/// What the pre-join screen hands over.
class MeetingPlan {
  final JoinGrant grant;
  final int spacePk;
  final String spaceName;
  final SpaceMap map;
  final String? zoneId;
  final String? guestToken;
  final Map<String, String> knownNames;
  const MeetingPlan({
    required this.grant,
    required this.spacePk,
    required this.spaceName,
    required this.map,
    this.zoneId,
    this.guestToken,
    this.knownNames = const {},
  });
}

class MeetingManager with WidgetsBindingObserver {
  MeetingManager._();
  static final MeetingManager instance = MeetingManager._();

  final current = Rxn<MeetingSession>();
  final speakerRoute = 'speaker'.obs;
  bool _observing = false;
  bool _foreground = true;
  bool _sipHold = false;
  bool _osHold = false;
  bool _cellHold = false;
  String _routeBeforeHold = '';
  Worker? _sipWatch;
  StreamSubscription<MeetingEvent>? _events;

  bool get inMeeting => current.value != null;

  Future<String?> ensurePermissions({required bool camera}) async {
    final mic = await Permission.microphone.request();
    if (!mic.isGranted) return 'Voice360 needs the microphone to join. Allow it in Settings.';
    if (camera) {
      final cam = await Permission.camera.request();
      if (!cam.isGranted) return 'camera';
    }
    if (Platform.isAndroid) {
      // The ongoing-meeting notification (Mute / Leave) needs this on Android 13+.
      await Permission.notification.request();
    }
    return null;
  }

  /// Join. Throws on failure (the pre-join screen shows the error).
  Future<MeetingSession> join(MeetingPlan plan, {required bool mic, required bool cam, bool frontCam = true}) async {
    if (current.value != null) await leave();
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    final lib = await SpacesApi.instance.library();
    final s = MeetingSession(
      grant: plan.grant,
      spacePk: plan.spacePk,
      spaceName: plan.spaceName,
      map: plan.map,
      library: lib,
      targetZoneId: plan.zoneId,
      guestToken: plan.guestToken,
      knownNames: plan.knownNames,
    );
    final roomTitle = _title(plan);
    // The OS call first: CallKit activates the audio session for us, Telecom
    // grants audio focus, and the foreground service is up before the mic opens.
    final osOk = await MeetingCall.instance.start(name: roomTitle, video: cam, onEvent: (e, d) => _onOsEvent(s, e, d));
    if (!osOk) _log('no OS call (unsupported or refused); audio may stop in the background');
    current.value = s;
    _events = s.events.stream.listen(_onMeetingEvent);
    s.onDropped = (reason) => unawaited(_dropped(s, reason));
    try {
      await s.connect(mic: mic, cam: cam, frontCam: frontCam);
    } catch (e) {
      _log('connect failed: $e');
      await _teardown();
      rethrow;
    }
    await MeetingCall.instance.connected();
    await MeetingCall.instance.update(name: roomTitle, muted: !mic);
    _sipWatch = ever(ActiveCallService.instance.call, (_) => _syncSipHold());
    _syncSipHold();
    unawaited(_defaultRoute());
    return s;
  }

  String _title(MeetingPlan plan) {
    final z = plan.zoneId == null ? null : plan.map.zones.where((z) => z.id == plan.zoneId).firstOrNull;
    return z != null ? '${z.name} · ${plan.spaceName}' : plan.spaceName;
  }

  Future<void> leave() async {
    final s = current.value;
    if (s == null) return;
    _log('leaving');
    await MeetingCall.instance.end();
    await _teardown();
  }

  /// The server ended the session (Caesar 12/22: opened Spaces on the desktop and the phone stayed on the
  /// meeting screen with its OS call up, still holding the Bluetooth headset). End the call, release the
  /// audio, close the screen and say why.
  Future<void> _dropped(MeetingSession s, lk.DisconnectReason? reason) async {
    if (!identical(current.value, s)) return;
    _log('dropped: $reason');
    final m = droppedMessage(reason?.name);
    await _teardown();
    if (!_foreground) {
      _notify(m.title, m.text, 'spaces_ended');
    } else {
      SpacesNavigator.say('${m.title}. ${m.text}');
    }
  }

  Future<void> _teardown() async {
    final s = current.value;
    current.value = null;
    _sipWatch?.dispose();
    _sipWatch = null;
    await _events?.cancel();
    _events = null;
    _sipHold = false;
    _osHold = false;
    _cellHold = false;
    if (MeetingCall.instance.active) await MeetingCall.instance.end();
    await s?.leave();
  }

  // ---------------------------------------------------------------- mic / route

  Future<void> setMic(bool on) async {
    final s = current.value;
    if (s == null) return;
    await s.setMic(on);
    await MeetingCall.instance.setMuted(!on);
    await MeetingCall.instance.update(name: s.roomName.value, muted: !on);
  }

  /// Meetings default to the loudspeaker unless a headset is connected (like a video call).
  Future<void> _defaultRoute() async {
    final st = await MeetingCall.instance.routeState();
    if (st == null) return;
    final available = (st['available'] as List?)?.map((e) => e.toString()).toList() ?? const [];
    final route = (st['route'] ?? '').toString();
    speakerRoute.value = route;
    if (!available.contains('bluetooth') && !available.contains('wired') && route != 'speaker') {
      await setRoute('speaker');
    }
  }

  Future<void> setRoute(String route, {String? device}) async {
    final st = await MeetingCall.instance.setRoute(route, device: device);
    if (st != null) speakerRoute.value = (st['route'] ?? route).toString();
  }

  Future<Map<String, dynamic>?> routeState() async {
    final st = await MeetingCall.instance.routeState();
    if (st != null) speakerRoute.value = (st['route'] ?? '').toString();
    return st;
  }

  // ---------------------------------------------------------------- hold

  void _syncSipHold() {
    final sip = ActiveCallService.instance.hasCall;
    if (sip == _sipHold) return;
    _sipHold = sip;
    _applyHold();
  }

  void _applyHold() {
    final s = current.value;
    if (s == null) return;
    final on = _sipHold || _osHold || _cellHold;
    if (on && !s.held.value) _routeBeforeHold = speakerRoute.value;
    if (!on && s.held.value) unawaited(_restoreRoute(s));
    unawaited(s.setHeld(on));
    unawaited(MeetingCall.instance.update(
        name: s.roomName.value, muted: !s.micOn.value, status: on ? 'On hold' : 'In meeting'));
  }

  /// The Resume button: back to the meeting even if the phone never told us the other call ended.
  Future<void> resumeFromHold() async {
    if (current.value == null) return;
    _log('resume asked (sip $_sipHold os $_osHold cell $_cellHold)');
    _osHold = false;
    _cellHold = false;
    await MeetingCall.instance.resume();
    _applyHold();
  }

  /// Telecom starts the meeting's call again on the earpiece; go back to the loudspeaker if it was on.
  Future<void> _restoreRoute(MeetingSession s) async {
    if (!Platform.isAndroid || _routeBeforeHold != 'speaker') return;
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!identical(current.value, s) || s.held.value) return;
    await _defaultRoute();
  }

  void _onOsEvent(MeetingSession s, String event, Map<dynamic, dynamic> d) {
    if (!identical(current.value, s)) return;
    _log('os $event $d');
    switch (event) {
      case 'meetingEnd':
        unawaited(_teardown());
      case 'meetingMute':
        final muted = d['muted']?.toString() == '1' || d['muted'] == true;
        unawaited(s.setMic(!muted));
        unawaited(MeetingCall.instance.update(name: s.roomName.value, muted: muted));
      case 'meetingHold':
        // Two sources on Android: Telecom (plugin) and the audio-mode backstop.
        final held = d['held']?.toString() == '1' || d['held'] == true;
        if (d['source'] == 'audioMode') {
          _cellHold = held;
        } else {
          _osHold = held;
        }
        _applyHold();
      case 'meetingAction':
        switch ((d['action'] ?? '').toString()) {
          case 'mute':
            unawaited(setMic(!s.micOn.value));
          case 'leave':
          case 'hangup':
            unawaited(leave());
          case 'speaker':
            unawaited(setRoute(speakerRoute.value == 'speaker' ? 'earpiece' : 'speaker'));
          case 'open':
            SpacesNavigator.openMeeting();
        }
      case 'audioRoute':
        // iOS sends the new state; Android only says "changed".
        if (d['route'] != null) {
          speakerRoute.value = d['route'].toString();
        } else {
          unawaited(routeState());
        }
    }
  }

  // ---------------------------------------------------------------- lifecycle

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final s = current.value;
    final fg = state == AppLifecycleState.resumed;
    if (fg == _foreground) return;
    _foreground = fg;
    if (s == null) return;
    unawaited(s.setBackground(!fg));
    if (fg) SpacesNavigator.openMeeting();
  }

  // ---------------------------------------------------------------- notifications

  void _onMeetingEvent(MeetingEvent e) {
    if (_foreground) return;
    final s = current.value;
    final room = s?.roomName.value ?? 'Spaces';
    switch (e) {
      case KnockEvent(:final name, :final zone):
        _notify('$name is knocking', 'On ${zone.name}. Open Voice360 to let them in.', 'spaces_knock');
      case ChatEvent(:final name, :final text, :final dm, :final mine) when dm && !mine:
        _notify('Message from $name', text, 'spaces_dm');
      case InviteEvent(:final name):
        _notify('$name invited you', 'Open Voice360 to join them.', 'spaces_invite');
      case BellEvent(:final name):
        _notify('$name rang the bell', room, 'spaces_bell');
      case PeerJoinedEvent(:final name, :final guest) when guest:
        _notify('$name arrived', 'Guest in $room', 'spaces_guest');
      default:
        break;
    }
  }

  void _notify(String title, String body, String type) {
    try {
      unawaited(locator<PushService>().showSpacesBanner(title, body, {'type': type, 'meeting': '1'}));
    } catch (e) {
      _log('notify: $e');
    }
  }
}

/// Navigation entry points used by notifications, deep links and the OS call.
class SpacesNavigator {
  static const meetingRoute = '/spaces_meeting';
  static const prejoinRoute = '/spaces_prejoin';
  static const spaceRoute = '/spaces_space';

  static void openMeeting() {
    if (!MeetingManager.instance.inMeeting) return;
    if (Get.key.currentState == null || Get.currentRoute == meetingRoute) return;
    Get.toNamed(meetingRoute);
  }

  /// A message on whatever screen is showing (Get.snackbar finds no overlay right after a screen closes).
  static void say(String text) {
    final ctx = Get.context;
    if (ctx == null) return;
    ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(SnackBar(
      content: Text(text),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 6),
    ));
  }

  /// Leave the meeting screen. An open dialog or sheet would swallow a plain back, so close those first.
  static void closeMeeting() {
    final nav = Get.key.currentState;
    if (nav == null) return;
    var onMeeting = false;
    nav.popUntil((r) {
      onMeeting = r.settings.name == meetingRoute;
      return onMeeting || r.isFirst;
    });
    if (onMeeting && nav.canPop()) nav.pop();
  }

  static void openGuestLink(String code) {
    if (Get.key.currentState == null) return;
    Get.toNamed(prejoinRoute, arguments: PrejoinArgs.guest(code));
  }

  static void openShared(SharedSpace s) {
    if (Get.key.currentState == null) return;
    Get.toNamed(prejoinRoute, arguments: PrejoinArgs.shared(s));
  }
}

/// Arguments for the pre-join screen.
class PrejoinArgs {
  final String? guestCode;
  final SpaceSummary? space;
  final String? zoneId;
  final SpaceMap? map;

  /// A space another company shared with this user (accepted).
  final SharedSpace? shared;
  const PrejoinArgs.guest(String code)
      : guestCode = code,
        space = null,
        zoneId = null,
        map = null,
        shared = null;
  const PrejoinArgs.member(SpaceSummary this.space, SpaceMap this.map, this.zoneId)
      : guestCode = null,
        shared = null;
  const PrejoinArgs.shared(SharedSpace this.shared)
      : guestCode = null,
        space = null,
        zoneId = null,
        map = null;
  bool get isGuest => guestCode != null;
  bool get isShared => shared != null;

  /// Joins as a visitor (guest link or shared space): read-only, guest routes.
  bool get visitor => isGuest || isShared;
}
