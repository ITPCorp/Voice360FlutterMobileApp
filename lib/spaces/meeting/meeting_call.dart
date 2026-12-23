// A Spaces meeting registered with the OS as a call, so it keeps audio with
// the screen locked or the app in the background, shows on the lock screen
// with mute and leave, follows AirPods/Bluetooth/speaker routing, and gets
// held (not killed) by an incoming phone call.
//
//   iOS:     AppDelegate.swift AppWakeCalls: CXStartCallAction on our
//            CXProvider (outgoing call "Spaces: <room>"), CXSetHeldCallAction
//            is honored for the meeting and resumes itself when the other
//            call ends.
//   Android: AppWake.kt: flutter_callkit_incoming's self-managed Telecom
//            outgoing connection (Telecom holds it for a cellular call and
//            the plugin resumes it) + MeetingOngoingService, a phoneCall |
//            microphone foreground service with Mute / Leave buttons.
//
// Both sides talk over the existing voice360/app_wake channel; native events
// for the meeting arrive through CallWakeService, which forwards them here.
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show Helper;
import 'package:uuid/uuid.dart';

void _log(String m) {
  // ignore: avoid_print
  print('[SpacesCall] $m');
}

typedef MeetingCallHandler = void Function(String event, Map<dynamic, dynamic> data);

class MeetingCall {
  MeetingCall._();
  static final MeetingCall instance = MeetingCall._();
  static const MethodChannel _channel = MethodChannel('voice360/app_wake');

  String? _id;
  MeetingCallHandler? _handler;

  String? get id => _id;
  bool get active => _id != null;
  bool owns(String? id) => id != null && id.isNotEmpty && id.toLowerCase() == _id?.toLowerCase();

  /// Register the meeting with the OS. Returns once the OS accepted it (iOS:
  /// the start action was fulfilled; Android: the Telecom request was sent).
  Future<bool> start({required String name, bool video = false, required MeetingCallHandler onEvent}) async {
    if (_id != null) await end();
    final id = const Uuid().v4();
    _id = id;
    _handler = onEvent;
    try {
      final ok = await _channel.invokeMethod<bool>('meetingStart', {'call_id': id, 'name': name, 'video': video});
      _log('start $id ($name) -> $ok');
      return ok ?? true;
    } on MissingPluginException {
      return false;
    } catch (e) {
      _log('start failed: $e');
      return false;
    }
  }

  Future<void> connected() => _invoke('meetingConnected');

  Future<void> update({required String name, required bool muted, String status = 'In meeting'}) =>
      _invoke('meetingUpdate', {'name': name, 'muted': muted, 'status': status});

  /// Tell CallKit the meeting's mute changed in the app (keeps the lock screen in step).
  Future<void> setMuted(bool muted) => _invoke('meetingMute', {'muted': muted});

  /// Android: take the meeting off hold now (the Resume button).
  Future<void> resume() => _invoke('meetingResume');

  Future<void> end() async {
    final id = _id;
    if (id == null) return;
    await _invoke('meetingEnd');
    _id = null;
    _handler = null;
  }

  Future<void> _invoke(String method, [Map<String, Object?> extra = const {}]) async {
    final id = _id;
    if (id == null) return;
    try {
      await _channel.invokeMethod<void>(method, {'call_id': id, ...extra});
    } catch (e) {
      _log('$method failed: $e');
    }
  }

  /// From CallWakeService: meetingEnd / meetingMute / meetingHold /
  /// meetingAction / meetingAudio (iOS + Android notification buttons) and the
  /// Android plugin's hold/end events for our Telecom connection.
  void onNativeEvent(String event, Map<dynamic, dynamic> data) {
    final cid = (data['call_id'] ?? data['uuid'] ?? data['id'] ?? '').toString();
    if (cid.isNotEmpty && !owns(cid)) {
      _log('$event for $cid ignored (meeting is $_id)');
      return;
    }
    _handler?.call(event, data);
    if (event == 'meetingEnd') {
      _id = null;
      _handler = null;
    }
  }

  static bool get supported => Platform.isIOS || Platform.isAndroid;

  // ---------------------------------------------------------------- audio route

  /// {route, available[], bluetooth_name, via}. Android reads the meeting's
  /// Telecom connection (Telecom owns the route of a self-managed call), iOS
  /// reads AVAudioSession.
  Future<Map<String, dynamic>?> routeState() async {
    try {
      final m = await _channel.invokeMethod<dynamic>('audioRoute', {'uuid': _id});
      return m is Map ? m.map((k, v) => MapEntry(k.toString(), v)) : null;
    } catch (_) {
      return null;
    }
  }

  /// [device] = an id from routeState()['devices'] (one Bluetooth device among several).
  Future<Map<String, dynamic>?> setRoute(String route, {String? device}) async {
    try {
      if (Platform.isIOS) {
        await _channel.invokeMethod<dynamic>('setAudioRoute', {'route': route, 'device': device});
      } else {
        final viaTelecom =
            await _channel.invokeMethod<bool>('setAudioRoute', {'uuid': _id, 'route': route, 'device': device});
        if (viaTelecom != true) {
          if (route == 'speaker' || route == 'earpiece') {
            await Helper.setSpeakerphoneOn(route == 'speaker');
          } else {
            await Helper.selectAudioOutput(route == 'wired' ? 'wired-headset' : route);
          }
        }
      }
    } catch (e) {
      _log('route $route failed: $e');
    }
    await Future<void>.delayed(const Duration(milliseconds: 350));
    return routeState();
  }
}
