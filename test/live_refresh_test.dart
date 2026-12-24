import 'dart:async';

import 'package:async/async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:itp_voice/controllers/messages_controller.dart';
import 'package:itp_voice/models/get_message_threads_response_model/get_message_threads_response_model.dart';
import 'package:itp_voice/services/global_socket_service.dart';
import 'package:itp_voice/storage_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _Sink extends DelegatingStreamSink<dynamic> implements WebSocketSink {
  _Sink(super.sink);
  @override
  Future<void> close([int? closeCode, String? closeReason]) async {}
}

/// A connection the test controls; silent unless [answer] is on.
class _FakeSocket extends StreamChannelMixin<dynamic> implements WebSocketChannel {
  _FakeSocket({required this.answer}) {
    _out.stream.listen((m) {
      sent.add(m);
      if (answer && '$m'.contains('ping')) _in.add('{"type":"pong"}');
    });
  }
  bool answer;
  final sent = <dynamic>[];
  final _in = StreamController<dynamic>();
  final _out = StreamController<dynamic>();
  @override
  Stream<dynamic> get stream => _in.stream;
  @override
  late final WebSocketSink sink = _Sink(_out.sink);
  @override
  Future<void> get ready async {}
  @override
  int? get closeCode => null;
  @override
  String? get closeReason => null;
  @override
  String? get protocol => null;
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    await p.setString(StorageKeys.REFRESH_TOKEN, 't');
    await p.setString(StorageKeys.API_ID, '1');
    await p.setString(StorageKeys.USER_ID, '2');
    if (!Get.isRegistered<SharedPreferences>()) Get.put<SharedPreferences>(p);
  });

  testWidgets('a silent connection is replaced and listeners are told',
      (tester) async {
    final opened = <_FakeSocket>[];
    final service = GlobalSocketService(open: (_) {
      final s = _FakeSocket(answer: opened.isNotEmpty);
      opened.add(s);
      return s;
    });
    final events = <GlobalSocketEvent>[];
    service.events.listen(events.add);
    await service.connect();
    await tester.pump(const Duration(seconds: 60));
    expect(opened, hasLength(1));
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    expect(opened, hasLength(2));
    expect(events.where((e) => e.isReconnected), hasLength(1));
    // The new one answers, so it stays.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 30));
    }
    expect(opened, hasLength(2));
    service.disconnect();
    await tester.pump(const Duration(minutes: 2));
  });

  testWidgets('resume keeps a live connection, a network change replaces it',
      (tester) async {
    var opened = 0;
    final service = GlobalSocketService(open: (_) {
      opened++;
      return _FakeSocket(answer: true);
    });
    await service.connect();
    await tester.pump();
    service.checkAlive();
    expect(opened, 1);
    service.checkAlive(networkChanged: true);
    await tester.pump();
    expect(opened, 2);
    service.disconnect();
    service.checkAlive(networkChanged: true);
    expect(opened, 2);
    await tester.pump(const Duration(minutes: 2));
  });

  test('leaving a conversation puts its newest message on the row', () {
    final row = MessageThreads(
        pk: 1, lastMessage: 'Thank you!', lastUpdated: '2026-12-24T14:37:29Z');
    expect(
        showNewerMessage(row,
            text: "I can't get in", timestamp: '2026-12-24T10:23:40-05:00'),
        isTrue);
    expect(row.lastMessage, "I can't get in");
    expect(DateTime.parse(row.lastUpdated!), DateTime.utc(2026, 12, 24, 15, 23, 40));
    expect(
        showNewerMessage(row, text: 'old', timestamp: '2026-12-24T14:00:00Z'),
        isFalse);
    expect(showNewerMessage(row, text: 'x', timestamp: null), isFalse);
    expect(row.lastMessage, "I can't get in");
  });
}
