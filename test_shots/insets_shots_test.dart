// Screenshot harness for the edge-to-edge fix and the per-device audio
// picker: renders the real MeetingScreen and SIP CallScreen at Pixel 7 size
// (1080x2400, 2.625 dpr) with the insets Android reports for 3-button and
// gesture navigation, keyboard closed and open, and paints the system bar and
// keyboard over the app where Android would. Not part of `flutter test`
// (lives outside test/). Run:
//   flutter test --update-goldens test_shots/insets_shots_test.dart
// PNGs land in test_shots/out/. Compiles against 43fcebc too (before shots).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:itp_voice/controllers/call_screen_controller.dart';
import 'package:itp_voice/design/v360.dart';
import 'package:itp_voice/screens/call_screen.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/meeting/meeting_session.dart';
import 'package:itp_voice/spaces/placement.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/ui/meeting_screen.dart';

const _dpr = 2.625;
const _statusDp = 24.0;
const _kbDp = 280.0;

enum Nav { threeButton, gesture }

double _navDp(Nav n) => n == Nav.threeButton ? 48 : 24;

final _routeState = {
  'route': 'bluetooth',
  'available': ['earpiece', 'speaker', 'bluetooth'],
  'bluetooth_name': 'Toyota Camry',
  'via': 'telecom',
  'active_id': 'ep:5',
  'devices': [
    {'id': 'ep:1', 'kind': 'earpiece', 'name': 'Phone', 'active': false},
    {'id': 'ep:4', 'kind': 'bluetooth', 'name': "Caesar's AirPods", 'active': false},
    {'id': 'ep:5', 'kind': 'bluetooth', 'name': 'Toyota Camry', 'active': true},
    {'id': 'ep:2', 'kind': 'speaker', 'name': 'Speaker', 'active': false},
  ],
};

Future<void> _loadFonts() async {
  // <flutter>/bin/cache/artifacts/material_fonts, found from the tester binary.
  var d = File(Platform.resolvedExecutable).parent;
  while (!Directory('${d.path}/artifacts/material_fonts').existsSync() && d.parent.path != d.path) {
    d = d.parent;
  }
  final dir = Directory('${d.path}/artifacts/material_fonts');
  Future<void> family(String name, List<String> files) async {
    final l = FontLoader(name);
    for (final f in files) {
      final bytes = File('${dir.path}/$f').readAsBytesSync();
      l.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await l.load();
  }

  await family('Roboto', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']);
  // The app theme asks for 'Noto Sans' (an Android system font, not bundled).
  await family('Noto Sans', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']);
  await family('MaterialIcons', ['MaterialIcons-Regular.otf']);
}

/// Android's insets: padding.bottom = max(0, viewPadding - viewInsets) (dart:ui).
void _setView(WidgetTester t, Nav nav, bool keyboard) {
  final v = t.view;
  v.physicalSize = const Size(1080, 2400);
  v.devicePixelRatio = _dpr;
  final navPx = _navDp(nav) * _dpr;
  final kbPx = keyboard ? (_kbDp + _navDp(nav)) * _dpr : 0.0;
  v.viewPadding = FakeViewPadding(top: _statusDp * _dpr, bottom: navPx);
  v.padding = FakeViewPadding(top: _statusDp * _dpr, bottom: keyboard ? 0 : navPx);
  v.viewInsets = FakeViewPadding(bottom: kbPx);
}

class _SystemOverlay extends StatelessWidget {
  final Nav nav;
  final bool keyboard;
  const _SystemOverlay({required this.nav, required this.keyboard});

  @override
  Widget build(BuildContext context) {
    final navDp = _navDp(nav);
    return IgnorePointer(
      child: Stack(children: [
        if (keyboard)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: _kbDp + navDp,
            child: Container(
              color: const Color(0xFF2B2F36),
              padding: EdgeInsets.fromLTRB(6, 8, 6, navDp + 6),
              child: Column(children: [
                for (final row in ['qwertyuiop', 'asdfghjkl', 'zxcvbnm', ' '])
                  Expanded(
                    child: Row(children: [
                      for (final ch in row.split(''))
                        Expanded(
                          flex: ch == ' ' ? 6 : 1,
                          child: Container(
                            margin: const EdgeInsets.all(3),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: const Color(0xFF464B53), borderRadius: BorderRadius.circular(6)),
                            child: Text(ch, style: const TextStyle(color: Colors.white, fontSize: 18, fontFamily: 'Roboto')),
                          ),
                        ),
                    ]),
                  ),
              ]),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: navDp,
          child: nav == Nav.threeButton
              ? Container(
                  color: const Color(0xB3000000),
                  child: const Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                    Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 20),
                    Icon(Icons.circle_outlined, color: Colors.white, size: 22),
                    Icon(Icons.crop_square_rounded, color: Colors.white, size: 22),
                  ]),
                )
              : Center(
                  child: Container(
                    width: 108,
                    height: 4,
                    decoration: BoxDecoration(color: Colors.grey.shade400, borderRadius: BorderRadius.circular(2)),
                  ),
                ),
        ),
        // Status bar band, for orientation.
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: _statusDp,
          child: Container(
            color: const Color(0x33000000),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            alignment: Alignment.centerLeft,
            child: const Text('9:41', style: TextStyle(color: Colors.white, fontSize: 12, fontFamily: 'Roboto')),
          ),
        ),
      ]),
    );
  }
}

final _shotKey = GlobalKey();

ThemeData _theme() {
  final t = V360Theme.light();
  return t;
}

/// The meeting buttons' circle (the label under it is not the tap target).
Finder _btn(String label) => find
    .descendant(
        of: find.ancestor(of: find.text(label), matching: find.byType(Column)).first,
        matching: find.byType(InkWell))
    .first;

Widget _app(Widget home, Nav nav, bool keyboard) => RepaintBoundary(
      key: _shotKey,
      child: GetMaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(),
        home: home,
        builder: (ctx, child) => Stack(children: [child!, _SystemOverlay(nav: nav, keyboard: keyboard)]),
      ),
    );

MeetingSession _session() {
  const map = SpaceMap(
    id: 'main',
    name: 'Our office',
    width: 16,
    height: 12,
    zones: [
      Zone(id: 'private-1', type: ZoneType.private, name: 'Harbor room', rect: ZoneRect(2, 2, 6, 5)),
      Zone(id: 'lobby', type: ZoneType.lobby, name: 'Lobby', rect: ZoneRect(9, 6, 6, 5)),
    ],
  );
  final s = MeetingSession(
    grant: const JoinGrant(livekitUrl: '', token: '', identity: 'u700', room: 'space-7', name: 'Caesar'),
    spacePk: 7,
    spaceName: 'Our office',
    map: map,
    library: Library.empty,
    targetZoneId: 'private-1',
  );
  s.roomName.value = 'Harbor room';
  s.status.value = MeetingStatus.connected;
  s.tiles.assignAll(const [MeetingTile(id: 'u781', name: 'Grace Kowalski', micOn: true, speaking: true)]);
  s.chat.addAll([
    ChatEvent('u781', 'Grace Kowalski', 'Can you hear me from the car?'),
    ChatEvent('u700', 'Caesar', 'Yes, loud and clear', mine: true),
  ]);
  return s;
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _shot(WidgetTester t, String name) async {
  final ro = t.renderObject<RenderRepaintBoundary>(find.byKey(_shotKey));
  await t.runAsync(() async {
    final img = await ro.toImage(pixelRatio: _dpr);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    File('test_shots/out/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(png!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(_loadFonts);

  for (final nav in Nav.values) {
    final tag = nav == Nav.threeButton ? '3btn' : 'gesture';

    testWidgets('meeting $tag', (t) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('voice360/app_wake'), (c) async => c.method == 'audioRoute' ? _routeState : null);
      MeetingManager.instance.current.value = _session();

      Future<void> open(bool keyboard, Future<void> Function() action, String name) async {
        _setView(t, nav, keyboard);
        await t.pumpWidget(_app(const MeetingScreen(), nav, keyboard));
        await _settle(t);
        await action();
        await _settle(t);
        await _shot(t, name);
        await t.pumpWidget(const SizedBox());
        await _settle(t);
      }

      await open(false, () async {}, 'meeting-$tag');
      await open(false, () => t.tap(_btn('Chat')), 'chat-$tag-kbclosed');
      await open(true, () => t.tap(_btn('Chat')), 'chat-$tag-kbopen');
      await open(false, () => t.tap(_btn('Audio')), 'audio-$tag');
      await open(false, () => t.tap(_btn('React')), 'react-$tag');
      await open(false, () => t.tap(find.byTooltip('Map')), 'map-$tag');
      t.view.reset();
    });

    testWidgets('sip call audio $tag', (t) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('voice360/app_wake'), (c) async => c.method == 'audioRoute' ? _routeState : null);
      final call = _CallController();
      Get.put<CallScreenController>(call);
      call.active.routes.assignAll(['earpiece', 'speaker', 'bluetooth']);
      call.active.route.value = 'bluetooth';
      call.active.bluetoothName.value = 'Toyota Camry';
      try {
        (call.active as dynamic).routeSnapshot = _routeState; // new code only
      } catch (_) {}
      _setView(t, nav, false);
      await t.pumpWidget(_app(CallScreen(), nav, false));
      await _settle(t);
      await _shot(t, 'sipcall-$tag');
      await t.tap(find.text('Toyota Camry').first);
      await _settle(t);
      await _shot(t, 'sipcall-audio-$tag');
      await t.pumpWidget(const SizedBox());
      await _settle(t);
      Get.reset();
      t.view.reset();
    });
  }
}

class _CallController extends CallScreenController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onReady() {}
}
