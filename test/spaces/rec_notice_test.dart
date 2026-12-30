// Pre-join recording notice (#54174): a space with "Always record" on says so
// before anyone joins. Members ask GET /spaces/<pk>/recording, visitors read
// the grant they hold. Any failure, a 404 from an older voice-api or a
// malformed answer shows nothing.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';
import 'package:itp_voice/spaces/ui/prejoin_screen.dart';
import 'package:itp_voice/spaces/ui/rec_badge.dart';
import 'package:itp_voice/storage_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _env(int status, Object? result) => http.Response(
    jsonEncode({'result': result, 'errors': status >= 400 ? true : null, 'message': 'x'}), status,
    headers: {'content-type': 'application/json'});

SpacesApi _api(http.Response Function() answer, {List<String>? seen}) => SpacesApi(client: MockClient((r) async {
      seen?.add('${r.method} ${r.url.path}');
      return answer();
    }));

JoinGrant _grant(Object? recording) => JoinGrant.fromJson({
      'livekitUrl': 'wss://lk',
      'token': 't',
      'identity': 'ext:186:774',
      'room': 'space-7',
      'me': {'userPk': null, 'name': 'Jacob · T&S'},
      'settings': {if (recording != null) 'recording': recording},
    });

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({StorageKeys.API_ID: 'acct186', StorageKeys.REFRESH_TOKEN: 'jwt-1'});
    Get.put<SharedPreferences>(await SharedPreferences.getInstance());
  });

  group('prejoinRecordsAlways, members', () {
    test('always=true from GET /spaces/<pk>/recording', () async {
      final seen = <String>[];
      final api = _api(
          () => _env(200, {'always': true, 'openFloor': true, 'off': [], 'transcribe': 'auto', 'canManage': false}),
          seen: seen);
      expect(await prejoinRecordsAlways(api, memberSpacePk: 7), isTrue);
      expect(seen.single, startsWith('GET '));
      expect(seen.single, endsWith('/acct186/my-extension/spaces/7/recording'));
    });
    test('always=false', () async {
      final api = _api(() => _env(200, {'always': false, 'openFloor': true, 'off': []}));
      expect(await prejoinRecordsAlways(api, memberSpacePk: 7), isFalse);
    });
    test('404 from an older voice-api', () async {
      final api = _api(() => http.Response('<html>Not Found</html>', 404));
      expect(await prejoinRecordsAlways(api, memberSpacePk: 7), isFalse);
    });
    test('500 and network errors', () async {
      expect(await prejoinRecordsAlways(_api(() => _env(500, null)), memberSpacePk: 7), isFalse);
      final broken = SpacesApi(client: MockClient((_) async => throw http.ClientException('offline')));
      expect(await prejoinRecordsAlways(broken, memberSpacePk: 7), isFalse);
    });
    test('malformed answer', () async {
      expect(await prejoinRecordsAlways(_api(() => _env(200, {'always': 'yes'})), memberSpacePk: 7), isFalse);
      expect(await prejoinRecordsAlways(_api(() => _env(200, null)), memberSpacePk: 7), isFalse);
    });
    test('no space: no call, nothing shown', () async {
      final seen = <String>[];
      expect(await prejoinRecordsAlways(_api(() => _env(200, {}), seen: seen)), isFalse);
      expect(seen, isEmpty);
    });
  });

  group('prejoinRecordsAlways, visitors', () {
    test('reads the grant, no extra call', () async {
      final seen = <String>[];
      final api = _api(() => _env(200, {}), seen: seen);
      expect(
          await prejoinRecordsAlways(api,
              memberSpacePk: 7, visitorGrant: _grant({'always': true, 'openFloor': false, 'off': [], 'live': []})),
          isTrue);
      expect(await prejoinRecordsAlways(api, visitorGrant: _grant({'always': false, 'openFloor': true, 'off': []})),
          isFalse);
      expect(await prejoinRecordsAlways(api, visitorGrant: _grant(null)), isFalse);
      expect(seen, isEmpty);
    });
  });

  testWidgets('RecNotice: red dot and the line, nothing to close', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: RecNotice())));
    expect(find.text(kRecNoticeText), findsOneWidget);
    expect(kRecNoticeText,
        'This space records meetings. Rooms with a REC sign record when 2 or more people are inside.');
    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(InkWell), findsNothing);
    expect(find.byType(Dismissible), findsNothing);
    final dot = tester.widgetList<Container>(find.descendant(of: find.byKey(const ValueKey('rec-notice')), matching: find.byType(Container)))
        .map((c) => c.decoration)
        .whereType<BoxDecoration>()
        .where((d) => d.shape == BoxShape.circle && d.color == kRecRed);
    expect(dot, hasLength(1));
    expect(tester.getSemantics(find.byKey(const ValueKey('rec-notice'))).label, kRecNoticeText);
  });
}
