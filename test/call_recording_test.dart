import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:itp_voice/controllers/call_screen_controller.dart';
import 'package:itp_voice/screens/call_screen.dart';
import 'package:itp_voice/services/active_call_service.dart';
import 'package:itp_voice/services/call_recording.dart';
import 'package:itp_voice/services/global_socket_service.dart';
import 'package:itp_voice/storage_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sip_ua/sip_ua.dart';
// Call.session's type is not exported.
// ignore: implementation_imports
import 'package:sip_ua/src/event_manager/event_manager.dart' show EventType;
// ignore: implementation_imports
import 'package:sip_ua/src/rtc_session.dart' show RTCSession;

class _Api implements RecordingApi {
  final asked = <String>[];
  final sent = <List<String>>[];
  Future<RecordingStatus> Function(String id) onStatus =
      (_) async => const RecordingStatus('stopped');
  Future<RecordingStatus> Function(String id, String action) onSet =
      (_, action) async => RecordingStatus(action == 'start' ? 'recording' : 'stopped');

  @override
  Future<RecordingStatus> status(String sipCallId) {
    asked.add(sipCallId);
    return onStatus(sipCallId);
  }

  @override
  Future<RecordingStatus> set(String sipCallId, String action) {
    sent.add([sipCallId, action]);
    return onSet(sipCallId, action);
  }
}

Future<RecordingStatus> _refuse(String reason) async => throw RecordingRefused(reason);

/// The shape itp-ws delivers, as GlobalSocketService hands it on.
GlobalSocketEvent _frame(String state, {String id = 'a@x', Object? ts}) => GlobalSocketEvent(
    outerType: 'recording_event',
    innerType: 'recording_event',
    data: {'sip_call_id': id, 'state': state, if (ts != null) 'ts': ts});

class _CallController extends CallScreenController {
  @override
  // No SIP or device session is needed to exercise the controls.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onReady() {}
}

class _Request {
  _Request(this.call_id);
  // ignore: non_constant_identifier_names
  final String call_id;
}

class _Session extends Fake implements RTCSession {
  _Session(this.request);
  @override
  final dynamic request;

  /// The ringback tone listens for the far end's audio on outgoing calls.
  @override
  void on<T extends EventType>(T eventType, void Function(T event) listener) {}
}

class _SipCall extends Fake implements Call {
  _SipCall(String callId) : session = _Session(_Request(callId));
  @override
  final RTCSession session;
  @override
  String get id => '${session.request.call_id}from-tag';
  @override
  CallStateEnum state = CallStateEnum.CALL_INITIATION;
  @override
  Direction get direction => Direction.outgoing;
  @override
  // ignore: non_constant_identifier_names
  String? get remote_identity => '100';
  @override
  // ignore: non_constant_identifier_names
  String? get remote_display_name => 'Peer';
  @override
  bool get voiceOnly => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Api api;
  late StreamController<GlobalSocketEvent> socket;
  late CallRecordingService service;

  setUp(() {
    api = _Api();
    socket = StreamController<GlobalSocketEvent>.broadcast(sync: true);
    service = CallRecordingService(api: api, events: () => socket.stream);
    CallRecordingService.instance = service;
  });

  tearDown(() {
    service.ended();
    socket.close();
  });

  CallRecording view() => service.view.value;

  /// Answer the call and let the first question come back.
  Future<void> answered(WidgetTester tester, [String id = 'a@x']) async {
    service.answered(id);
    await tester.pump();
  }

  group('the server decides who gets the control', () {
    testWidgets('asks once per answered call', (tester) async {
      await answered(tester);
      await answered(tester);
      expect(api.asked, ['a@x']);
      expect(view().showButton, isTrue);
      expect(view().label, isNull);
    });

    testWidgets('403 recording_not_optional shows no control and is not asked again', (tester) async {
      api.onStatus = (_) => _refuse('recording_not_optional');
      await answered(tester);
      await tester.pump(const Duration(minutes: 1));
      expect(view().showButton, isFalse);
      expect(view().error, isNull);
      expect(api.asked.length, 1);
    });

    testWidgets('retries while the server has not seen the answer, then gives up', (tester) async {
      api.onStatus = (_) => _refuse('not_answered');
      await answered(tester);
      for (final s in [1, 3, 8, 30]) {
        await tester.pump(Duration(seconds: s));
      }
      expect(api.asked.length, 4);
      expect(view().showButton, isFalse);
    });

    testWidgets('shows the control when a retry succeeds', (tester) async {
      api.onStatus = (_) => _refuse('backend_unavailable');
      await answered(tester);
      api.onStatus = (_) async => const RecordingStatus('stopped');
      await tester.pump(const Duration(seconds: 1));
      expect(view().showButton, isTrue);
    });

    testWidgets('drops an answer that arrives after the call ended', (tester) async {
      final late = Completer<RecordingStatus>();
      api.onStatus = (_) => late.future;
      await answered(tester);
      service.ended();
      late.complete(const RecordingStatus('recording'));
      await tester.pump();
      expect(view().showButton, isFalse);
      expect(view().label, isNull);
    });

    testWidgets('an automatic recording is only an indicator', (tester) async {
      api.onStatus = (_) async => const RecordingStatus('recording', 'automatic');
      await answered(tester);
      expect(view().showButton, isFalse);
      expect(view().label, 'Recorded');
      socket.add(_frame('recording', ts: 5));
      expect(view().label, 'Recorded');
    });
  });

  group('start, stop and what the frames say', () {
    testWidgets('announcing, then recording from the frame, then stopped', (tester) async {
      await answered(tester);
      api.onSet = (_, __) async => const RecordingStatus('announcing');
      await service.start();
      expect(view().label, 'Announcing...');
      socket.add(_frame('recording', ts: 100));
      expect(view().label, 'Recording');
      api.onSet = (_, __) async => const RecordingStatus('stopped');
      await service.stop();
      expect(view().label, isNull);
      expect(view().showButton, isTrue);
      expect(api.sent, [['a@x', 'start'], ['a@x', 'stop']]);
    });

    testWidgets('a late answer does not overwrite a newer frame', (tester) async {
      await answered(tester);
      final late = Completer<RecordingStatus>();
      api.onSet = (_, __) => late.future;
      final started = service.start();
      expect(view().busy, isTrue);
      socket.add(_frame('recording', ts: 100));
      late.complete(const RecordingStatus('announcing'));
      await started;
      expect(view().label, 'Recording');
      expect(view().busy, isFalse);
    });

    testWidgets('ignores older frames and frames of other calls', (tester) async {
      await answered(tester);
      socket.add(_frame('recording', ts: '2027-01-02T10:00:05Z'));
      socket.add(_frame('announcing', ts: '2027-01-02T10:00:01Z'));
      socket.add(_frame('stopped', id: 'other@x', ts: '2027-01-02T10:00:09Z'));
      expect(view().label, 'Recording');
    });

    testWidgets('asks again when an announcement never reports its end', (tester) async {
      await answered(tester);
      api.onSet = (_, __) async => const RecordingStatus('announcing');
      await service.start();
      api.onStatus = (_) async => const RecordingStatus('recording');
      await tester.pump(const Duration(seconds: 5));
      expect(view().label, 'Recording');
    });

    testWidgets('asks again when the live connection comes back', (tester) async {
      await answered(tester);
      api.onStatus = (_) async => const RecordingStatus('recording');
      socket.add(GlobalSocketEvent(outerType: GlobalSocketEvent.reconnectedType, data: const {}));
      await tester.pump();
      expect(view().label, 'Recording');
    });
  });

  group('refusals are said in plain words', () {
    const words = {
      'recording_not_yours': "You didn't start this recording, so you can't stop it.",
      'no_active_call': "This call can't be recorded. It has ended or is in a conference.",
      'not_answered': 'Wait until the call is answered, then press Record again.',
      'backend_unavailable': "Recording isn't available right now. Try again in a moment.",
      'something_else': "Couldn't start recording. Try again.",
    };
    words.forEach((reason, text) {
      testWidgets(reason, (tester) async {
        await answered(tester);
        api.onSet = (_, __) => _refuse(reason);
        await service.start();
        await tester.pump();
        expect(view().error, text);
        expect(view().busy, isFalse);
      });
    });

    testWidgets('recording_not_optional takes the control away and says why', (tester) async {
      await answered(tester);
      api.onSet = (_, __) => _refuse('recording_not_optional');
      await service.start();
      expect(view().showButton, isFalse);
      expect(view().error, contains("isn't turned on for you"));
    });
  });

  group('the request', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final p = await SharedPreferences.getInstance();
      await p.setString(StorageKeys.REFRESH_TOKEN, 'jwt');
      await p.setString(StorageKeys.API_ID, '61');
    });

    test('uses the contract routes and reads state and source', () async {
      final requests = <http.Request>[];
      final real = HttpRecordingApi(client: MockClient((r) async {
        requests.add(r);
        return http.Response(
            jsonEncode({'errors': false, 'result': {'state': 'recording', 'sip_call_id': 'a@x', 'source': 'automatic'}}),
            200);
      }));
      final got = await real.status('a@x');
      await real.set('a@x', 'start');
      expect([got.state, got.source], ['recording', 'automatic']);
      expect(requests.first.url.path, endsWith('/portal/itpvoice/v2/61/my-extension/recording'));
      expect(requests.first.url.queryParameters, {'sip_call_id': 'a@x'});
      expect(requests.first.headers['Authorization'], 'Bearer jwt');
      expect(requests.last.method, 'POST');
      expect(jsonDecode(requests.last.body), {'action': 'start', 'sip_call_id': 'a@x'});
    });

    test('a refusal carries error.reason; anything else only its status', () async {
      Future<String> reason(http.Response response) async {
        try {
          await HttpRecordingApi(client: MockClient((_) async => response)).status('a@x');
          return '';
        } on RecordingRefused catch (e) {
          return e.reason;
        }
      }

      expect(
          await reason(http.Response(
              jsonEncode({'errors': true, 'error': {'reason': 'recording_not_optional'}}), 403)),
          'recording_not_optional');
      expect(await reason(http.Response('<html>', 502)), 'http_502');
      expect(await reason(http.Response('{"msg":"expired"}', 401)), 'http_401');
    });
  });

  testWidgets('a call is asked about when answered, by its SIP Call-ID, and forgotten at the end',
      (tester) async {
    final active = ActiveCallService.instance;
    final call = _SipCall('abc@phone');
    active.callStateChanged(call, CallState(CallStateEnum.CALL_INITIATION));
    active.callStateChanged(call, CallState(CallStateEnum.PROGRESS));
    expect(api.asked, isEmpty);
    active.callStateChanged(call, CallState(CallStateEnum.ACCEPTED));
    active.callStateChanged(call, CallState(CallStateEnum.CONFIRMED));
    await tester.pump();
    expect(api.asked, ['abc@phone']);
    active.callStateChanged(call, CallState(CallStateEnum.ENDED));
    expect(service.sipCallId, isNull);
    expect(view().showButton, isFalse);
  });

  group('call screen', () {
    Future<void> open(WidgetTester tester) async {
      Get.put<CallScreenController>(_CallController());
      addTearDown(Get.reset);
      addTearDown(() => ActiveCallService.instance.hold.value = false);
      await tester.pumpWidget(GetMaterialApp(home: CallScreen()));
      await tester.pumpAndSettle();
    }

    Future<void> press(WidgetTester tester, String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    testWidgets('Record, Announcing, Recording, Stop', (tester) async {
      await open(tester);
      expect(find.text('Record'), findsNothing);
      await answered(tester);
      await tester.pumpAndSettle();
      api.onSet = (_, __) async => const RecordingStatus('announcing');
      await press(tester, 'Record');
      expect(find.text('Announcing...'), findsOneWidget);
      socket.add(_frame('recording', ts: 1));
      await tester.pumpAndSettle();
      expect(find.text('Recording'), findsOneWidget);
      api.onSet = (_, __) async => const RecordingStatus('stopped');
      await press(tester, 'Stop');
      expect(find.text('Recording'), findsNothing);
      expect(find.text('Record'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Record is off while the call is on hold, Stop still works', (tester) async {
      await open(tester);
      await answered(tester);
      ActiveCallService.instance.hold.value = true;
      await tester.pumpAndSettle();
      await press(tester, 'Record');
      expect(api.sent, isEmpty);
      socket.add(_frame('recording', ts: 1));
      await tester.pumpAndSettle();
      await press(tester, 'Stop');
      expect(api.sent, [['a@x', 'stop']]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('no control for a user the server refuses; automatic says Recorded', (tester) async {
      api.onStatus = (_) => _refuse('recording_not_optional');
      await open(tester);
      await answered(tester);
      await tester.pumpAndSettle();
      expect(find.text('Record'), findsNothing);
      expect(find.text('Hold'), findsOneWidget);
      api.onStatus = (_) async => const RecordingStatus('recording', 'automatic');
      await answered(tester, 'b@x');
      await tester.pumpAndSettle();
      expect(find.text('Recorded'), findsOneWidget);
      expect(find.text('Stop'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a refusal is shown on the screen', (tester) async {
      await open(tester);
      await answered(tester);
      await tester.pumpAndSettle();
      api.onSet = (_, __) => _refuse('no_active_call');
      await press(tester, 'Record');
      expect(find.text("This call can't be recorded. It has ended or is in a conference."), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
