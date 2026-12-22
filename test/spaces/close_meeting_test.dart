// Leaving a meeting (Leave, or the server ended it) closes the meeting screen and nothing else,
// also with a dialog, a sheet or a snackbar on top of it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';

void main() {
  Future<void> open(WidgetTester t) async {
    await t.pumpWidget(GetMaterialApp(
      initialRoute: '/home',
      getPages: [
        GetPage(name: '/home', page: () => const Scaffold(body: Text('home'))),
        GetPage(name: '/space', page: () => const Scaffold(body: Text('space'))),
        GetPage(name: SpacesNavigator.meetingRoute, page: () => const Scaffold(body: Text('meeting'))),
      ],
    ));
    await t.pumpAndSettle();
    Get.toNamed('/space');
    await t.pumpAndSettle();
    Get.toNamed(SpacesNavigator.meetingRoute);
    await t.pumpAndSettle();
    expect(find.text('meeting'), findsOneWidget);
  }

  Future<void> closes(WidgetTester t) async {
    SpacesNavigator.closeMeeting();
    await t.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));
    expect(find.text('meeting'), findsNothing);
    expect(find.text('knock'), findsNothing);
    expect(find.text('space'), findsOneWidget);
  }

  testWidgets('plain', (t) async {
    await open(t);
    await closes(t);
  });
  testWidgets('with a dialog open', (t) async {
    await open(t);
    showDialog<void>(context: t.element(find.text('meeting')), builder: (_) => const AlertDialog(title: Text('knock')));
    await t.pumpAndSettle();
    await closes(t);
  });
  testWidgets('with a sheet open', (t) async {
    await open(t);
    showModalBottomSheet<void>(context: t.element(find.text('meeting')), builder: (_) => const Text('knock'));
    await t.pumpAndSettle();
    await closes(t);
  });
  testWidgets('and the reason shows afterwards', (t) async {
    await open(t);
    SpacesNavigator.closeMeeting();
    SpacesNavigator.say('You joined on another device');
    await t.pump();
    await t.pump(const Duration(milliseconds: 1200));
    expect(find.text('You joined on another device'), findsOneWidget);
    expect(find.text('meeting'), findsNothing);
    await t.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));
    expect(find.text('space'), findsOneWidget);
  });
}
