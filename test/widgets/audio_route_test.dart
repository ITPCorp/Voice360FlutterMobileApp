import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/widgets/audio_route_sheet.dart';
import 'package:itp_voice/widgets/system_insets.dart';

void main() {
  group('routeOptions', () {
    test('one row per Bluetooth device, active one marked', () {
      final opts = routeOptions({
        'route': 'bluetooth',
        'devices': [
          {'id': 'ep:1', 'kind': 'earpiece', 'name': 'Phone', 'active': false},
          {'id': 'ep:4', 'kind': 'bluetooth', 'name': "Caesar's AirPods", 'active': false},
          {'id': 'ep:5', 'kind': 'bluetooth', 'name': 'Toyota Camry', 'active': true},
          {'id': 'ep:2', 'kind': 'speaker', 'name': 'Speaker', 'active': false},
        ],
      });
      expect(opts.map((o) => o.label), ['Phone', "Caesar's AirPods", 'Toyota Camry', 'Speaker']);
      expect(opts.where((o) => o.active).single.id, 'ep:5');
    });

    test('older state without devices falls back to available + route', () {
      final opts = routeOptions({
        'route': 'speaker',
        'available': ['earpiece', 'speaker', 'bluetooth'],
        'bluetooth_name': 'Jabra',
      });
      expect(opts.map((o) => '${o.id}/${o.label}/${o.active}'),
          ['earpiece/Phone/false', 'speaker/Speaker/true', 'bluetooth/Jabra/false']);
    });

    test('nameless Bluetooth device reads Bluetooth', () {
      final o = routeOptions({
        'devices': [
          {'id': 'bt:A', 'kind': 'bluetooth', 'name': '', 'active': true}
        ]
      }).single;
      expect(o.label, 'Bluetooth');
    });

    test('null state is empty', () => expect(routeOptions(null), isEmpty));
  });

  group('bottomInsetOf', () {
    double inset(EdgeInsets viewInsets, EdgeInsets padding) {
      late double v;
      final mq = MediaQueryData(viewInsets: viewInsets, padding: padding, viewPadding: padding);
      runApp(MediaQuery(data: mq, child: Builder(builder: (c) {
        v = bottomInsetOf(c);
        return const SizedBox();
      })));
      return v;
    }

    testWidgets('nav bar when the keyboard is closed', (t) async {
      expect(inset(EdgeInsets.zero, const EdgeInsets.only(bottom: 48)), 48);
    });

    testWidgets('keyboard (which already covers the nav bar) when it is up', (t) async {
      expect(inset(const EdgeInsets.only(bottom: 300), const EdgeInsets.only(bottom: 48)), 300);
      expect(inset(const EdgeInsets.only(bottom: 300), EdgeInsets.zero), 300);
    });
  });
}
