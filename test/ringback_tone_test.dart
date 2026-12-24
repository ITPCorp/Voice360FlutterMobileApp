import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/services/ringback_tone.dart';

void main() {
  late List<bool> sent;
  late RingbackTone tone;
  const wait = Duration(milliseconds: 300);
  setUp(() {
    sent = [];
    tone = RingbackTone(sent.add);
  });

  test('rings after 180 and stops on answer', () => fakeAsync((t) {
        tone.begin();
        tone.ringing();
        tone.ringing(); // a second 180
        t.elapse(wait);
        tone.ringing();
        t.elapse(wait);
        expect(sent, [true]);
        tone.finish();
        tone.finish();
        expect(sent, [true, false]);
      }));

  test('183 with audio never plays our tone, even if a 180 follows', () => fakeAsync((t) {
        tone.begin();
        tone.ringing();
        tone.finish();
        t.elapse(wait);
        tone.ringing();
        t.elapse(wait);
        expect(sent, isEmpty);
      }));

  test('carrier audio that starts later replaces the tone', () => fakeAsync((t) {
        tone.begin();
        tone.ringing();
        t.elapse(wait);
        tone.finish();
        tone.ringing();
        t.elapse(wait);
        expect(sent, [true, false]);
      }));

  test('hang up before the wait is over stays silent', () => fakeAsync((t) {
        tone.begin();
        tone.ringing();
        tone.finish();
        t.elapse(wait);
        expect(sent, isEmpty);
      }));

  test('nothing rings without an outgoing call (incoming calls)', () => fakeAsync((t) {
        tone.ringing();
        t.elapse(wait);
        expect(sent, isEmpty);
      }));

  test('the next call rings again', () => fakeAsync((t) {
        for (var i = 0; i < 2; i++) {
          tone.begin();
          tone.ringing();
          t.elapse(wait);
          tone.finish();
        }
        expect(sent, [true, false, true, false]);
      }));
}
