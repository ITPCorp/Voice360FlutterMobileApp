// The REC badge (#54174, docs/SPACES.md "Recording and transcripts"). Consent
// UI: Florida and other states need every person's consent, so anyone standing
// in a recording unit sees it. Nothing here can be closed or swiped away.
//
// MeetingBarHost (meeting_bar.dart) draws it from MeetingSession.recBadge:
// inside the "In meeting" bar on every other screen, and as a strip of its own
// above the meeting screen, the SIP call bar's screens and every sheet or
// dialog (the host sits outside the Navigator, so no route can cover it).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:itp_voice/spaces/recording.dart';

const Color kRecRed = Color(0xFFDC2626);

/// Same words as the web badge's title.
String recExplain(RecState s) => s == RecState.live
    ? 'This conversation is recorded and transcribed.'
    : 'This area records when 2 or more people are in it.';

/// The pill: dot, "REC", then "Recording" while live or "on" while armed.
class RecBadge extends StatelessWidget {
  final RecState state;

  /// On a red background (the strip) the pill turns white with red text.
  final bool inverted;
  const RecBadge({super.key, required this.state, this.inverted = false});

  @override
  Widget build(BuildContext context) {
    if (state == RecState.none) return const SizedBox.shrink();
    final live = state == RecState.live;
    final bg = inverted ? Colors.white : kRecRed;
    final fg = inverted ? kRecRed : Colors.white;
    return Semantics(
      container: true,
      liveRegion: true,
      label: live ? 'Recording. ${recExplain(state)}' : 'Recording on. ${recExplain(state)}',
      excludeSemantics: true,
      child: Container(
        key: const ValueKey('rec-badge'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: live ? fg : Colors.transparent,
              border: Border.all(color: fg, width: 1.5),
            ),
          ),
          const SizedBox(width: 5),
          Text('REC', style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 0.5)),
          const SizedBox(width: 4),
          Text(live ? 'Recording' : 'on', style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }
}

/// Full-width red strip with the pill and one line of explanation. Takes the
/// status bar's top padding, like the "In meeting" bar does.
class RecStrip extends StatelessWidget {
  final RecState state;
  const RecStrip({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: IgnorePointer(
        child: Material(
          key: const ValueKey('rec-strip'),
          color: kRecRed,
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, top + 4, 12, 4),
            child: Row(children: [
              RecBadge(state: state, inverted: true),
              const SizedBox(width: 8),
              Expanded(
                child: ExcludeSemantics(
                  child: Text(recExplain(state),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500)),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The pre-join line for a space with "Always record" on.
const String kRecNoticeText =
    'This space records meetings. Rooms with a REC sign record when 2 or more people are inside.';

/// Red dot and [kRecNoticeText] on the pre-join screen, before anyone enters a
/// recording space. Like the badge it has no close control.
class RecNotice extends StatelessWidget {
  const RecNotice({super.key});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: kRecNoticeText,
      excludeSemantics: true,
      child: Container(
        key: const ValueKey('rec-notice'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: kRecRed.withValues(alpha: 0.08),
          border: Border.all(color: kRecRed.withValues(alpha: 0.45)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 10,
            height: 10,
            margin: const EdgeInsets.only(top: 4),
            decoration: const BoxDecoration(shape: BoxShape.circle, color: kRecRed),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(kRecNoticeText, style: TextStyle(color: kRecRed, fontSize: 14, fontWeight: FontWeight.w600)),
          ),
        ]),
      ),
    );
  }
}
