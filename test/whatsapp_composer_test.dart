import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/helpers/whatsapp_composer.dart';
import 'package:itp_voice/screens/contact_activity_screen.dart';
import 'package:itp_voice/screens/chat_screen.dart';
import 'package:itp_voice/widgets/whatsapp_icon.dart';

void main() {
  test('approved templates, closed windows, opt-out and repeated named fields',
      () {
    expect(const ChatScreen(), isA<Widget>());
    final options = WhatsAppOptions({
      'enabled': true,
      'free_text_allowed': true,
      'template_allowed': true,
      'window': {'expires_at': '2022-01-01T09:00:00'},
      'templates': [
        {
          'status': 'APPROVED',
          'name': 'welcome',
          'language': 'en_US',
          'body': 'Hi {{name}}, thanks {{name}}!'
        },
        {'status': 'REJECTED', 'name': 'unused'}
      ]
    });
    expect(options.canWrite, isFalse);
    expect(options.templatesAllowed, isTrue);
    final t = options.templates.single;
    expect(t.variables, ['name']);
    expect(() => t.form({}), throwsArgumentError);
    final form = t.form({'name': 'Test'});
    expect(form['body'], 'Hi Test, thanks Test!');
    expect(
        jsonDecode(form['template_components'])[0]['parameters']
            .single['parameter_name'],
        'name');
    expect(
        WhatsAppOptions({
          'enabled': true,
          'free_text_allowed': false,
          'template_allowed': false
        }).canWrite,
        isFalse);
    final positional = WhatsAppTemplate({'body': '{{2}} {{1}}'});
    expect(positional.variables, ['1', '2']);
  });

  testWidgets('contact activity identifies incoming photos and outgoing status',
      (tester) async {
    for (final outbound in [true, false]) {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ContactActivityTile(row: {
        'type': 'whatsapp',
        'history_data': {
          'direction': outbound ? 'outbound' : 'inbound',
          'message_content': {
            'message_mms_media': 'photo',
            'mms_file_type': 'jpg',
            'message_status': 'read'
          }
        }
      }))));
      expect(find.byType(WhatsAppIcon), findsOneWidget);
      expect(find.text(outbound ? 'Outbound WhatsApp' : 'Inbound WhatsApp'),
          findsOneWidget);
      expect(find.textContaining('Attachment'), findsOneWidget);
      expect(find.textContaining('read'),
          outbound ? findsOneWidget : findsNothing);
    }
  });
}
