import 'dart:async';

/// The ringing sound the caller hears while an outgoing call rings.
///
/// Our servers usually answer an outgoing call with "180 Ringing" and no audio,
/// so the phone has to make the sound itself (Caesar 12/24: silence until the
/// other side picked up). When the far end does send its own audio before the
/// answer (a carrier ringing sound, an announcement), only that is played.
class RingbackTone {
  RingbackTone(this._play, {this.delay = const Duration(milliseconds: 200)});

  /// Starts (true) or stops (false) the native tone.
  final void Function(bool on) _play;

  /// "Ringing" and the far end's audio arrive in the same SIP message, one right
  /// after the other. The short wait keeps the tone from blipping first.
  final Duration delay;

  Timer? _pending;
  bool _playing = false;
  bool _done = true;

  bool get playing => _playing;

  /// A new outgoing call.
  void begin() {
    _stop();
    _done = false;
  }

  /// The other phone is ringing. Safe to call more than once per call.
  void ringing() {
    if (_done || _playing || _pending != null) return;
    _pending = Timer(delay, () {
      _pending = null;
      _playing = true;
      _play(true);
    });
  }

  /// Far-end audio, answer, hang up or failure: no more tone for this call.
  void finish() {
    _done = true;
    _stop();
  }

  void _stop() {
    _pending?.cancel();
    _pending = null;
    if (!_playing) return;
    _playing = false;
    _play(false);
  }
}
