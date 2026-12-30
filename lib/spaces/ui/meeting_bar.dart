// "In meeting · <room>" bar above every screen while a Spaces meeting runs
// and the meeting screen is not on top. Tapping it goes back to the meeting.
//
// It also carries the REC badge (#54174, rec_badge.dart): inside the bar, or,
// when the bar is not drawn (the meeting screen is on top, or the SIP call bar
// wins), as a red strip of its own. This host wraps the Navigator in
// main.dart, so no route, sheet or dialog can cover either one.
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:itp_voice/services/active_call_service.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/recording.dart';
import 'package:itp_voice/spaces/ui/rec_badge.dart';

class MeetingBarHost extends StatelessWidget {
  final Widget child;
  const MeetingBarHost({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final s = MeetingManager.instance.current.value;
      final route = ActiveCallService.instance.currentRoute.value;
      final rec = s?.recBadge.value ?? RecState.none;
      // The SIP call bar wins while a phone call is up.
      if (s == null || route == SpacesNavigator.meetingRoute || ActiveCallService.instance.barVisible) {
        if (rec == RecState.none) return child;
        return _withStrip(context, rec, child);
      }
      final mq = MediaQuery.of(context);
      return Column(children: [
        Material(
          color: const Color(0xFF4338CA),
          child: InkWell(
            onTap: SpacesNavigator.openMeeting,
            child: Container(
              constraints: BoxConstraints(minHeight: mq.padding.top + 44),
              padding: EdgeInsets.fromLTRB(16, mq.padding.top + 8, 16, 8),
              child: Row(children: [
                Icon(s.micOn.value ? Icons.graphic_eq_rounded : Icons.mic_off_rounded, color: Colors.white, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s.held.value ? 'Meeting on hold · ${s.roomName.value}' : 'In meeting · ${s.roomName.value}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
                if (rec != RecState.none) ...[
                  RecBadge(state: rec),
                  const SizedBox(width: 8),
                ],
                const Text('Return', style: TextStyle(color: Colors.white70, fontSize: 13)),
              ]),
            ),
          ),
        ),
        Expanded(
          child: MediaQuery.removePadding(context: context, removeTop: true, child: child),
        ),
      ]);
    });
  }

  static Widget _withStrip(BuildContext context, RecState rec, Widget child) => Column(children: [
        RecStrip(state: rec),
        Expanded(child: MediaQuery.removePadding(context: context, removeTop: true, child: child)),
      ]);
}
