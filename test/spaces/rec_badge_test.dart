// The REC badge in the app chrome (#54174): inside the "In meeting" bar on
// other screens, and as a strip above the meeting screen and any sheet or
// dialog on it. It has no close control and nothing covers it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/services/active_call_service.dart';
import 'package:itp_voice/spaces/codec.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/meeting/meeting_session.dart';
import 'package:itp_voice/spaces/placement.dart';
import 'package:itp_voice/spaces/recording.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/ui/meeting_bar.dart';
import 'package:itp_voice/spaces/ui/rec_badge.dart';

MeetingSession _session() => MeetingSession(
      grant: JoinGrant.fromJson({
        'livekitUrl': 'wss://lk',
        'token': 't',
        'identity': 'u5',
        'room': 'space-7',
        'me': {'userPk': 5, 'name': 'Ana'},
        'settings': {
          'recording': {'always': true, 'openFloor': true, 'off': [], 'live': []},
        },
      }),
      spacePk: 7,
      spaceName: 'Our office',
      map: SpaceMap(
        id: 'main',
        name: 'Main',
        width: 20,
        height: 14,
        floor: List.filled(280, 1),
        floorPalette: const [FloorTileRef('', 0, null), FloorTileRef('wood', 0, null)],
        zones: const [
          Zone(id: 'office', type: ZoneType.private, name: 'Office', rect: ZoneRect(2, 2, 5, 4)),
          Zone(id: 'booth', type: ZoneType.dnd, name: 'Booth', rect: ZoneRect(10, 2, 3, 3)),
        ],
        spawn: (x: 16, y: 11),
      ),
      library: Library.empty,
    );

void main() {
  late MeetingSession s;

  Future<void> host(WidgetTester t, String route) async {
    ActiveCallService.instance.currentRoute.value = route;
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MeetingBarHost(child: child ?? const SizedBox.shrink()),
      home: const Scaffold(body: Text('screen')),
    ));
    await t.pump();
  }

  setUp(() {
    s = _session()..moveToZone('office');
    MeetingManager.instance.current.value = s;
  });
  tearDown(() async {
    MeetingManager.instance.current.value = null;
    ActiveCallService.instance.currentRoute.value = '';
    await s.leave();
  });

  testWidgets('in the meeting bar on other screens: "REC on" while armed, "Recording" while live', (t) async {
    await host(t, '/home');
    expect(find.textContaining('In meeting'), findsOneWidget);
    expect(find.byKey(const ValueKey('rec-badge')), findsOneWidget);
    expect(find.text('REC'), findsOneWidget);
    expect(find.text('on'), findsOneWidget);

    s.onServerPacket(const RecPacket(RecordingPolicy(always: true, openFloor: true), ['main:office']));
    await t.pump();
    expect(find.text('Recording'), findsOneWidget);
    await s.leave();
  });

  testWidgets('a strip of its own on the meeting screen, above a dialog and a sheet', (t) async {
    await host(t, SpacesNavigator.meetingRoute);
    expect(find.textContaining('In meeting'), findsNothing);
    expect(find.byKey(const ValueKey('rec-strip')), findsOneWidget);
    expect(find.text(recExplain(RecState.armed)), findsOneWidget);

    final ctx = t.element(find.text('screen'));
    showDialog<void>(context: ctx, builder: (_) => const AlertDialog(title: Text('knock')));
    await t.pumpAndSettle();
    showModalBottomSheet<void>(context: ctx, builder: (_) => const SizedBox(height: 900, child: Text('sheet')));
    await t.pumpAndSettle();
    // The strip is outside the Navigator: still there, and still on top of the screen.
    final strip = find.byKey(const ValueKey('rec-strip'));
    expect(strip, findsOneWidget);
    expect(t.getRect(strip).top, 0);
    expect(t.getRect(find.text('sheet')).top, greaterThanOrEqualTo(t.getRect(strip).bottom));
    await s.leave();
  });

  testWidgets('gone in a phone booth and when recording is turned off', (t) async {
    await host(t, SpacesNavigator.meetingRoute);
    expect(find.byKey(const ValueKey('rec-strip')), findsOneWidget);
    s.moveToZone('booth');
    await t.pump();
    expect(find.byKey(const ValueKey('rec-strip')), findsNothing);

    s.moveToZone('office');
    await t.pump();
    expect(find.byKey(const ValueKey('rec-strip')), findsOneWidget);
    s.onServerPacket(const RecPacket(RecordingPolicy(always: false, openFloor: true), []));
    await t.pump();
    expect(find.byKey(const ValueKey('rec-strip')), findsNothing);
    expect(find.text('screen'), findsOneWidget);
    await s.leave();
  });
}
