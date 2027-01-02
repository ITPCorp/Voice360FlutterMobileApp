import 'dart:async';
import 'dart:convert';

import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:itp_voice/locator.dart';
import 'package:itp_voice/routes.dart';
import 'package:itp_voice/services/global_socket_service.dart';
import 'package:itp_voice/storage_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// On-demand call recording (#54275), for users whose recording setting is
/// "optional". The server decides who may record which call and announces it
/// when the account asks for that; the app shows what the server says, from
/// the GET/POST answers and the `recording_event` frames.

enum RecordingPhase { stopped, announcing, recording }

const _phases = {
  'stopped': RecordingPhase.stopped,
  'announcing': RecordingPhase.announcing,
  'recording': RecordingPhase.recording,
};

/// What the call screen shows.
class CallRecording {
  const CallRecording({
    this.allowed = false,
    this.phase = RecordingPhase.stopped,
    this.automatic = false,
    this.busy = false,
    this.error,
  });

  /// The server lets this user record this call.
  final bool allowed;
  final RecordingPhase phase;

  /// Recorded anyway: there is nothing for this user to stop.
  final bool automatic;
  final bool busy;
  final String? error;

  bool get running => phase != RecordingPhase.stopped;
  bool get showButton => allowed && !automatic;

  /// Null when the call is not being recorded.
  String? get label => switch (phase) {
        RecordingPhase.stopped => null,
        RecordingPhase.announcing => 'Announcing...',
        RecordingPhase.recording => automatic ? 'Recorded' : 'Recording',
      };
}

class RecordingStatus {
  const RecordingStatus(this.state, [this.source]);
  final String state;

  /// "automatic": recorded, but not by this user's Record button.
  final String? source;
}

class RecordingRefused implements Exception {
  const RecordingRefused(this.reason);
  final String reason;
}

abstract class RecordingApi {
  Future<RecordingStatus> status(String sipCallId);
  Future<RecordingStatus> set(String sipCallId, String action);
}

/// Not [BaseRequester] on purpose: this is asked on every answered call, and a
/// 401 there signs the user out, which would drop the call. A refused or
/// failed request only means no Record button for now.
class HttpRecordingApi implements RecordingApi {
  HttpRecordingApi({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;
  static const _timeout = Duration(seconds: 10);

  // SharedPreferences directly: a call woken by a push can be answered before
  // the GetX bindings have registered it.
  Future<(Uri, Map<String, String>)> _request([Map<String, String>? query]) async {
    final prefs = await SharedPreferences.getInstance();
    final apiId = prefs.getString(StorageKeys.API_ID) ?? '';
    return (
      Uri.parse(Endpoints.callRecording(apiId)).replace(queryParameters: query),
      {
        'Content-Type': 'application/json; charset=UTF-8',
        'Authorization': 'Bearer ${prefs.getString(StorageKeys.REFRESH_TOKEN) ?? ''}',
      },
    );
  }

  @override
  Future<RecordingStatus> status(String sipCallId) async {
    final (url, headers) = await _request({'sip_call_id': sipCallId});
    return _read(await _client.get(url, headers: headers).timeout(_timeout));
  }

  @override
  Future<RecordingStatus> set(String sipCallId, String action) async {
    final (url, headers) = await _request();
    return _read(await _client
        .post(url,
            headers: headers,
            body: jsonEncode({'action': action, 'sip_call_id': sipCallId}))
        .timeout(_timeout));
  }

  static RecordingStatus _read(http.Response response) {
    Object? body;
    try {
      body = jsonDecode(response.body);
    } catch (_) {}
    if (body is Map) {
      final result = body['result'];
      if (response.statusCode == 200 && result is Map && _phases.containsKey(result['state'])) {
        return RecordingStatus(result['state'] as String, result['source']?.toString());
      }
      final error = body['error'];
      if (error is Map && error['reason'] is String) {
        throw RecordingRefused(error['reason'] as String);
      }
    }
    throw RecordingRefused('http_${response.statusCode}');
  }
}

/// The recording state of the call in progress. [ActiveCallService] tells it
/// when a call is answered and when it ends.
class CallRecordingService {
  CallRecordingService({RecordingApi? api, Stream<GlobalSocketEvent> Function()? events})
      : _api = api ?? HttpRecordingApi(),
        _events = events ?? _globalEvents;

  static CallRecordingService instance = CallRecordingService();

  static Stream<GlobalSocketEvent> _globalEvents() {
    final socket = locator<GlobalSocketService>();
    // No-op when connected. Without live updates the button still works.
    unawaited(socket.connect().catchError((Object _) {}));
    return socket.events;
  }

  /// The phone can show a call as answered a moment before the server does.
  static const _retry = [Duration(seconds: 1), Duration(seconds: 3), Duration(seconds: 8)];

  /// An announcement ends in seconds. If no frame said so, ask.
  static const _announcingCheck = Duration(seconds: 5);

  static const _words = {
    'recording_not_optional': "Recording on request isn't turned on for you on this call.",
    'recording_not_yours': "You didn't start this recording, so you can't stop it.",
    'no_active_call': "This call can't be recorded. It has ended or is in a conference.",
    'not_answered': 'Wait until the call is answered, then press Record again.',
    'backend_unavailable': "Recording isn't available right now. Try again in a moment.",
  };

  final RecordingApi _api;
  final Stream<GlobalSocketEvent> Function() _events;
  final Rx<CallRecording> view = const CallRecording().obs;

  String? _callId;
  StreamSubscription<GlobalSocketEvent>? _sub;
  Timer? _timer;
  int _tries = 0;

  /// Counts calls and frames, so a late answer is not applied to another call
  /// or over a newer frame.
  int _call = 0;
  int _frames = 0;
  double? _lastTs;

  String? get sipCallId => _callId;

  /// The call with this SIP Call-ID was answered. Repeated answers of the
  /// same call (ACCEPTED then CONFIRMED) ask once.
  void answered(String? sipCallId) {
    if (sipCallId == null || sipCallId.isEmpty || sipCallId == _callId) return;
    ended();
    _callId = sipCallId;
    try {
      _sub = _events().listen(_onEvent);
    } catch (e) {
      // ignore: avoid_print
      print('[Recording] no live updates: $e');
    }
    unawaited(_refresh());
  }

  void ended() {
    _call++;
    _callId = null;
    _lastTs = null;
    _tries = 0;
    _timer?.cancel();
    _timer = null;
    _sub?.cancel();
    _sub = null;
    view.value = const CallRecording();
  }

  /// Ask again: frames may have been missed, or the first question failed.
  void resync() {
    if (_callId == null) return;
    _tries = 0;
    unawaited(_refresh());
  }

  Future<void> start() => _act('start');
  Future<void> stop() => _act('stop');

  void _onEvent(GlobalSocketEvent event) {
    if (event.isReconnected) {
      resync();
      return;
    }
    if (event.outerType != 'recording_event' && event.innerType != 'recording_event') return;
    final data = event.data;
    final phase = _phases[data['state']];
    if (phase == null || data['sip_call_id'] != _callId) return;
    final ts = _seconds(data['ts']);
    if (ts != null && _lastTs != null && ts < _lastTs!) return;
    _lastTs = ts ?? _lastTs;
    _frames++;
    final source = data['source']?.toString();
    final automatic = source == 'automatic' ||
        (source == null && phase == RecordingPhase.recording && view.value.automatic);
    _show(phase, automatic: automatic, allowed: phase != RecordingPhase.stopped || view.value.allowed);
  }

  static double? _seconds(Object? ts) {
    if (ts is num) return ts > 1e12 ? ts / 1000 : ts.toDouble();
    if (ts is! String) return null;
    final n = num.tryParse(ts);
    if (n != null) return _seconds(n);
    final d = DateTime.tryParse(ts);
    return d == null ? null : d.millisecondsSinceEpoch / 1000;
  }

  /// Apply a state the server reported. A new state clears the last error.
  void _show(RecordingPhase phase, {required bool automatic, required bool allowed, String? error}) {
    _timer?.cancel();
    view.value = CallRecording(
      allowed: allowed,
      phase: phase,
      automatic: automatic && phase != RecordingPhase.stopped,
      busy: view.value.busy,
      error: error,
    );
    if (phase == RecordingPhase.announcing) _watch();
  }

  void _set({bool? allowed, bool? busy, String? error, bool keepError = true}) {
    final v = view.value;
    view.value = CallRecording(
      allowed: allowed ?? v.allowed,
      phase: v.phase,
      automatic: v.automatic,
      busy: busy ?? v.busy,
      error: error ?? (keepError ? v.error : null),
    );
  }

  void _watch() {
    _timer?.cancel();
    _timer = Timer(_announcingCheck, () => unawaited(_refresh()));
  }

  Future<void> _refresh() async {
    final id = _callId;
    if (id == null) return;
    _timer?.cancel();
    final call = _call;
    final frames = _frames;
    try {
      final result = await _api.status(id);
      if (call != _call) return;
      if (frames == _frames) {
        _show(_phases[result.state]!,
            automatic: result.source == 'automatic', allowed: true, error: view.value.error);
      } else {
        _set(allowed: true);
      }
    } catch (e) {
      if (call != _call) return;
      if (e is RecordingRefused && e.reason == 'recording_not_optional') {
        _set(allowed: false);
      } else if (view.value.phase == RecordingPhase.announcing) {
        _watch();
      } else if (!view.value.allowed && _tries < _retry.length) {
        _timer = Timer(_retry[_tries++], () => unawaited(_refresh()));
      }
    }
  }

  Future<void> _act(String action) async {
    final id = _callId;
    if (id == null || view.value.busy) return;
    _set(busy: true, keepError: false);
    final call = _call;
    final frames = _frames;
    try {
      final result = await _api.set(id, action);
      if (call != _call) return;
      if (frames == _frames) {
        _show(_phases[result.state]!, automatic: result.source == 'automatic', allowed: true);
      }
    } catch (e) {
      if (call != _call) return;
      final reason = e is RecordingRefused ? e.reason : '';
      final words = _words[reason] ?? "Couldn't $action recording. Try again.";
      if (reason == 'recording_not_optional') {
        _set(allowed: false, error: words);
      } else {
        if (reason == 'recording_not_yours') {
          _show(RecordingPhase.recording, automatic: true, allowed: true, error: words);
        } else {
          _set(error: words);
        }
        unawaited(_refresh());
      }
    } finally {
      if (call == _call) _set(busy: false);
    }
  }
}
