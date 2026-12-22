// The server ends a meeting (joined on another device, removed, ...): the text the phone shows.
// The names must be LiveKit's own, or every case silently falls back to the generic one.
import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/spaces/rules.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

void main() {
  test('each reason we name exists in LiveKit and has its own message', () {
    final generic = droppedMessage(null);
    for (final r in [lk.DisconnectReason.duplicateIdentity, lk.DisconnectReason.participantRemoved, lk.DisconnectReason.roomDeleted]) {
      expect(droppedMessage(r.name), isNot(generic), reason: r.name);
    }
    expect(droppedMessage(lk.DisconnectReason.duplicateIdentity.name).title, 'You joined on another device');
  });
  test('anything else is a plain disconnect', () {
    expect(droppedMessage('somethingNew'), droppedMessage(null));
  });
}
