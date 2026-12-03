import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/services/chat_photo.dart';
import 'package:itp_voice/services/global_socket_service.dart';

void main() {
  test('stored photos request a thumbnail and keep credentials out of the URL',
      () {
    final photo = ChatPhoto.resolve('example 1.jpg', '24', 'token')!;
    expect(photo.original.pathSegments.last, 'example 1.jpg');
    expect(photo.original.pathSegments,
        containsAllInOrder(['24', 'chat', 'media']));
    expect(photo.original.hasQuery, isFalse);
    expect(photo.preview.queryParameters, {'preview': '1'});
    expect(photo.headers, {'Authorization': 'Bearer token'});
  });

  test('external legacy photos never receive Voice360 credentials', () {
    final photo =
        ChatPhoto.resolve('https://example.org/a.png', '24', 'token')!;
    expect(photo.headers, isEmpty);
    expect(photo.preview, photo.original);
    expect(ChatPhoto.resolve('//example.org/a.png', '24', 'token'), isNull);
  });

  test('WhatsApp refresh follows the selected number and new-message action',
      () {
    final event = GlobalSocketEvent(outerType: 'assigned_number_update', data: {
      'action': 'new_message',
      'phone_number': '+15550101234',
    });
    expect(event.newMessageOnLine('1 (555) 010-1234'), isTrue);
    expect(event.newMessageOnLine('+15550109876'), isFalse);
  });
}
