import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:itp_voice/controllers/call_settings_controller.dart';
import 'package:itp_voice/repo/base_requester.dart';
import 'package:itp_voice/screens/settings_screen.dart';
import 'package:itp_voice/storage_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Requester extends BaseRequester {
  Map<String, dynamic> extension = {};
  final patches = <Object?>[];
  Object? patchAnswer = const {'errors': false};

  @override
  Future baseGetAPI(url,
          {successMsg, loading, status, utfDecoded, bool return404 = false, bool errorToast = true, bool direct = false}) async =>
      {'result': '$url'.endsWith('/my-extension') ? extension : []};

  @override
  Future basePatchAPI(url, body, {successMsg, loading, protected = false, bool jsonType = true}) async {
    patches.add(jsonDecode(body as String));
    return patchAnswer;
  }
}

void main() {
  late _Requester requester;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    await p.setString(StorageKeys.API_ID, '61');
    Get.put<SharedPreferences>(p);
    requester = _Requester();
    Get.put<BaseRequester>(requester);
  });

  Future<CallSettingsController> load(Map<String, dynamic> extension) async {
    requester
      ..extension = extension
      ..patches.clear()
      ..patchAnswer = const {'errors': false};
    final con = CallSettingsController()..onInit();
    await Future<void>.delayed(Duration.zero);
    return con;
  }

  test('optional is read as optional and nothing is sent until the user changes it', () async {
    final con = await load({'call_recording_internal': 'optional', 'call_recording_external': 'enabled'});
    expect(con.callRecordingInternal.value, 'optional');
    await con.setCallRecordingInternal('optional');
    await con.setCallRecordingExternal('enabled');
    expect(requester.patches, isEmpty);
  });

  test('a change sends only the field the user changed', () async {
    final con = await load({'call_recording_internal': 'optional', 'call_recording_external': 'optional'});
    await con.setCallRecordingExternal('disabled');
    expect(requester.patches, [
      {'call_recording_external': 'disabled'}
    ]);
    expect(con.callRecordingInternal.value, 'optional');
  });

  // The toast for a failed save needs a running app.
  testWidgets('a refused save goes back to the stored value', (tester) async {
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
    final con = await tester.runAsync(() => load({'call_recording_internal': 'optional'}));
    requester.patchAnswer = const {'errors': true};
    await con!.setCallRecordingInternal('enabled');
    expect(con.callRecordingInternal.value, 'optional');
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('three choices, with the help line on On demand', (tester) async {
    final picked = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RecordingChoice(
                title: 'External calls', description: 'd', value: 'optional', onChanged: picked.add))));
    expect(find.text('Always'), findsOneWidget);
    expect(find.text('On demand (Record button)'), findsOneWidget);
    expect(find.text('Not recorded unless the user presses Record during the call'), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_checked_rounded), findsOneWidget);
    await tester.tap(find.text('Never'));
    expect(picked, ['disabled']);
  });
}
