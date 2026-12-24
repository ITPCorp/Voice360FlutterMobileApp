import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/helpers/group_chat.dart';
import 'package:itp_voice/services/chat_media_kind.dart';

void main() {
  test('attachments are told apart by their stored name', () {
    expect(chatMediaKind('0123abcd.mp4'), ChatMediaKind.video);
    expect(chatMediaKind('0123abcd.MOV'), ChatMediaKind.video);
    expect(chatMediaKind('0123abcd.m4a'), ChatMediaKind.audio);
    expect(chatMediaKind('0123abcd.pdf'), ChatMediaKind.file);
    expect(chatMediaKind('0123abcd.jpg'), ChatMediaKind.photo);
    expect(chatMediaKind('https://example.org/a.mp4?x=1.jpg'), ChatMediaKind.video);
    expect(chatMediaKind('no-extension'), ChatMediaKind.photo);
    expect(chatFileLabel('card.vcf'), 'Contact card');
  });

  test('a refused video shows the reason the server gave', () {
    expect(
        attachmentRefusal({
          'error': {'error_code': 'SMS-02', 'error_detailed': 'This video is 90 seconds long.'}
        }),
        'This video is 90 seconds long.');
    expect(attachmentRefusal({'error': {'error_code': 'SMS-03', 'error_detailed': 'x'}}), '');
    expect(attachmentRefusal(null), '');
  });
}
