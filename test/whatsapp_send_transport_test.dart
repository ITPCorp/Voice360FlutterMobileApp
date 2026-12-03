import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:itp_voice/helpers/whatsapp_composer.dart';
import 'package:itp_voice/repo/base_requester.dart';
import 'package:itp_voice/repo/messages_repo.dart';
import 'package:itp_voice/storage_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MockTransport extends BaseRequester {
  final calls = <String>[];
  Map fields = {};
  bool refuse = false;
  @override
  Future basePostAPI(url, body,
      {successMsg,
      loading,
      protected = false,
      bool useDio = false,
      void Function(Object?)? errorBody}) async {
    expect(protected, isTrue);
    expect(useDio, isTrue);
    calls.add(url);
    fields = body;
    if (refuse) {
      errorBody?.call({
        'result': {'code': 'WA_OPTED_OUT', 'error': 'Recipient opted out'}
      });
      return null;
    }
    return {
      'errors': false,
      'result': {
        'id': 7,
        'message_thread_id': 3,
        'message_status': 'sent',
        'message_body': body['body']
      }
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'mobile sends direct WhatsApp and templates to the chosen line and preserves refusal',
      () async {
    SharedPreferences.setMockInitialValues({StorageKeys.API_ID: '24'});
    Get.put<SharedPreferences>(await SharedPreferences.getInstance());
    final transport = MockTransport();
    Get.put<BaseRequester>(transport);
    final repo = MessagesRepo();
    const line = '+12025550190', peer = '2025550191';
    final text = await repo.sendWhatsApp(line, peer, 'Example');
    expect(text?.messageStatus, 'sent');
    expect(transport.fields, {'body': 'Example', 'to_number': '+12025550191'});
    final t = WhatsAppTemplate(
        {'name': 'reminder', 'language': 'en_US', 'body': 'Hi {{name}}'});
    final msg = await repo.sendWhatsApp(line, peer, 'unrelated draft',
        template: t.form({'name': 'Test'}));
    expect(msg?.messageBody, 'Hi Test');
    expect(transport.fields['template_name'], 'reminder');
    expect(transport.fields['template_language'], 'en_US');
    transport.refuse = true;
    expect(await repo.sendWhatsApp(line, peer, 'Example'), isNull);
    expect((repo.lastSendErrorBody as Map)['result']['code'], 'WA_OPTED_OUT');
    expect(transport.calls.length, 3);
    expect(
        transport.calls.every((url) => Uri.parse(url)
            .path
            .endsWith('/24/my-extension/chat/whatsapp/$line/send')),
        isTrue);
  });
}
