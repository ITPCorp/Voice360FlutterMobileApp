import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/controllers/chat_controller.dart';
import 'package:itp_voice/models/get_thread_messages_response_model/get_thread_messages_response_model.dart';
import 'package:itp_voice/repo/messages_repo.dart';

class PhotoHistoryRepo extends MessagesRepo {
  List<int> latest = [4, 3];
  bool offline = false;
  final cursors = <int?>[];

  @override
  Future<dynamic> getThreadMessages(String threadId, String myNumber,
      {int? before}) async {
    cursors.add(before);
    if (offline) return 'offline';
    final ids = before == null ? latest : [3, 2, 1];
    return GetThreadMessagesResponseModel(
        result: Result(messages: [
      for (final id in ids)
        Messages(pk: id, itemType: 'whatsapp', messageMmsMedia: '$id.jpg')
    ], nextBefore: before == null ? latest.last : null));
  }
}

void main() {
  test('scroll, retry, and live refresh preserve older WhatsApp photos',
      () async {
    final repo = PhotoHistoryRepo();
    final chat = ChatController()
      ..repo = repo
      ..myNumber = '+15550100200'
      ..threadId.value = '42';
    await chat.fetchChat();
    expect(chat.hasOlderMessages, isTrue);
    repo.offline = true;
    await chat.loadOlderMessages();
    await chat.loadOlderMessages();
    expect(repo.cursors, [null, 3]);
    repo.offline = false;
    await chat.loadOlderMessages(retry: true);
    expect(chat.hasOlderMessages, isFalse);
    repo.latest = [5, 4];
    await chat.fetchChat();
    expect(chat.messages!.result!.messages!.map((m) => m.pk), [5, 4, 3, 2, 1]);
    expect(chat.hasOlderMessages, isFalse);
    chat.onClose();
  });
}
