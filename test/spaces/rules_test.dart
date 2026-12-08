// The web's vitest cases for the Spaces rules, repeated against the Dart port
// so a phone and a browser decide the same way:
//   voice360-ucx-frontend src/spaces/av/proximity.test.ts
//   voice360-ucx-frontend src/spaces/av/privacy.test.ts
//   voice360-ucx-frontend src/spaces/net/net.test.ts (codec part)
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/spaces/codec.dart';
import 'package:itp_voice/spaces/rules.dart';
import 'package:itp_voice/spaces/schema.dart';

Listener at(double x, [double y = 0, String? zone, String? zoneType, bool onCall = false, bool dnd = false, String map = 'main']) =>
    Listener(map: map, x: x, y: y, zone: zone, zoneType: zoneType, onCall: onCall, dnd: dnd);

void main() {
  group('falloff (proximity.test.ts)', () {
    test('is full inside the full-volume radius and silent at the edge', () {
      expect(falloff(0, 3, 6), 1);
      expect(falloff(3, 3, 6), 1);
      expect(falloff(6, 3, 6), 0);
      expect(falloff(4.5, 3, 6), closeTo(0.5, 1e-9));
    });
    test('only ever gets quieter with distance', () {
      var prev = 1.0;
      for (var d = 0.0; d <= 7; d += 0.1) {
        final g = falloff(d, 3, 6);
        expect(g, lessThanOrEqualTo(prev + 1e-12));
        prev = g;
      }
    });
  });

  group('hearing (proximity.test.ts)', () {
    test('near people are audible and panned toward their side', () {
      final h = hearing(at(0), at(2));
      expect(h.subscribe, isTrue);
      expect(h.gain, 1);
      expect(h.reason, 'near');
      expect(h.pan, greaterThan(0));
      expect(hearing(at(5), at(0)).pan, lessThan(0));
      expect(panFor(1000, 6).abs(), kMaxPan);
    });

    test('far people are silent and unsubscribed', () {
      final h = hearing(at(0), at(20));
      expect([h.subscribe, h.gain, h.reason], [false, 0, 'far']);
    });

    test('keeps a subscription a bit past the radius (hysteresis)', () {
      expect(hearing(at(0), at(7)).subscribe, isFalse);
      expect(hearing(at(0), at(7), const MapSettings(), true).subscribe, isTrue);
      expect(hearing(at(0), at(7)).gain, 0);
    });

    test('respects per-map radius', () {
      expect(hearing(at(0), at(9), const MapSettings(proximityRadius: 12, fullVolumeRadius: 3)).gain, greaterThan(0));
    });

    test('other maps are never heard', () {
      expect(hearing(at(0), at(0, 0, null, null, false, false, 'roof')).reason, 'other-map');
    });

    test('private zone: only the same zone, at full volume, regardless of distance', () {
      Listener inA(double x) => at(x, 0, 'A', ZoneType.private);
      final h = hearing(inA(0), inA(9));
      expect([h.subscribe, h.gain, h.reason], [true, 1, 'zone']);
      expect(hearing(inA(0), at(0.5)).reason, 'outside-zone');
      expect(hearing(at(0.5), inA(0)).reason, 'outside-zone');
      expect(hearing(inA(0), at(1, 0, 'B', ZoneType.private)).subscribe, isFalse);
    });

    test('stage speakers are heard map-wide, the audience only by proximity', () {
      final speaker = at(50, 50, 'S', ZoneType.stage);
      final h = hearing(at(0), speaker);
      expect([h.subscribe, h.gain, h.reason], [true, 1, 'stage']);
      expect(hearing(speaker, at(0)).subscribe, isFalse);
      expect(hearing(at(0, 0, 'A', ZoneType.private), speaker).subscribe, isFalse);
    });

    test('quiet zones switch off proximity but not the stage', () {
      final quiet = at(0, 0, 'Q', ZoneType.quiet);
      expect(hearing(quiet, at(1)).reason, 'quiet');
      expect(hearing(at(1), quiet).reason, 'quiet');
      expect(hearing(quiet, at(30, 0, 'S', ZoneType.stage)).reason, 'stage');
    });

    test('dnd and phone booths mute both ways', () {
      expect(hearing(at(0, 0, 'booth', ZoneType.dnd), at(1)).reason, 'dnd');
      expect(hearing(at(0), at(1, 0, null, null, false, true)).reason, 'dnd');
    });

    test('anyone on a phone call is muted both ways so the customer never hears the office', () {
      expect(hearing(at(0, 0, null, null, true), at(1)).reason, 'on-call');
      final h = hearing(at(0), at(1, 0, null, null, true));
      expect([h.subscribe, h.gain], [false, 0]);
    });
  });

  group('SFU subscription permissions per zone (privacy.test.ts)', () {
    // zone "harbor" covers x 0..4, y 0..4 on map "main"
    bool inZone(String id, double x, double y) => id == 'harbor' && x >= 0 && x < 5 && y >= 0 && y < 5;
    PolicyPerson p(String id, String zone, double x, double y, {bool placed = true, String map = 'main'}) =>
        PolicyPerson(id: id, zone: zone, map: map, x: x, y: y, placed: placed);
    final people = [
      p('u2', 'harbor', 2, 2), // in the room with me
      p('u3', '', 7, 2), // right outside the door
      p('u4', 'harbor', 8, 8), // claims harbor but stands outside: lying or stale
      p('u5', 'harbor', 1, 1, placed: false), // no position yet
      p('u6', 'harbor', 1, 1, map: 'roof'), // same zone id on another floor
      p('u7', 'booth', 3, 3),
    ];

    test('outside any zone, everyone may subscribe', () {
      expect(subscriptionPolicy((zone: '', zoneType: null, map: 'main'), people, inZone), const Policy.all());
    });
    test('in stage / quiet / desk zones, everyone may subscribe', () {
      for (final t in [ZoneType.stage, ZoneType.quiet, ZoneType.desk, ZoneType.embed]) {
        expect(subscriptionPolicy((zone: 'harbor', zoneType: t, map: 'main'), people, inZone).allowAll, isTrue);
      }
    });
    test('in a private room only people placed inside it with the same zone may subscribe', () {
      expect(subscriptionPolicy((zone: 'harbor', zoneType: ZoneType.private, map: 'main'), people, inZone).key, '[u2]');
    });
    test('a phone booth is sealed the same way', () {
      expect(subscriptionPolicy((zone: 'harbor', zoneType: ZoneType.dnd, map: 'main'), people, inZone).key, '[u2]');
    });
    test('alone in a private room means nobody may subscribe', () {
      final pol = subscriptionPolicy((zone: 'harbor', zoneType: ZoneType.private, map: 'main'), [people[1]], inZone);
      expect(pol.allowAll, isFalse);
      expect(pol.allow, isEmpty);
    });
    test('keys change only when the set changes', () {
      final a = subscriptionPolicy((zone: 'harbor', zoneType: ZoneType.private, map: 'main'),
          [p('b', 'harbor', 1, 1), p('a', 'harbor', 2, 2)], inZone);
      final b = subscriptionPolicy((zone: 'harbor', zoneType: ZoneType.private, map: 'main'),
          [p('a', 'harbor', 3, 3), p('b', 'harbor', 1, 2)], inZone);
      expect(a.key, b.key);
      expect(a.key, '[a,b]');
      expect(const Policy.all().key, '*');
    });
  });

  group('cleared attributes (privacy.test.ts)', () {
    test('LiveKit drops attributes set to empty; we report them as cleared', () {
      expect(peerAttrs({'name': 'Maya', 'map': 'main'}), {'name': 'Maya', 'map': 'main', 'zone': '', 'oncall': '', 'ext': ''});
      final b = peerAttrs({'zone': 'harbor', 'oncall': '1'});
      expect(b['zone'], 'harbor');
      expect(b['oncall'], '1');
    });
  });

  group('identities (security note S7)', () {
    test('member vs guest comes from the identity prefix', () {
      expect(identityInfo('u774'), (guest: false, userPk: 774));
      expect(identityInfo('g0123456789abcdef0123456789abcdef'), (guest: true, userPk: null));
      expect(identityInfo('u77x').guest, isFalse);
      expect(identityInfo('u77x').userPk, isNull);
    });
  });

  group('zones (engine/zones.ts)', () {
    final idx = ZoneIndex.of(10, 10, const [
      Zone(id: 'room', type: ZoneType.private, name: 'Room', rect: ZoneRect(0, 0, 4, 4)),
      Zone(id: 'stage', type: ZoneType.stage, name: 'Stage', rect: ZoneRect(2, 2, 4, 4)),
      Zone(id: 'lobby', type: ZoneType.lobby, name: 'Lobby', rect: ZoneRect(6, 6, 3, 3)),
      Zone(id: 'painted', type: ZoneType.quiet, name: 'Q', tiles: [99, 98, 500]),
    ]);
    test('private beats stage where they overlap', () {
      expect(idx.audioZone(3.5, 3.5)?.id, 'room');
      expect(idx.audioZone(4.5, 4.5)?.id, 'stage');
    });
    test('non-audio zones never govern audio', () {
      expect(idx.audioZone(7, 7), isNull);
      expect(idx.first(7, 7, ZoneType.lobby)?.id, 'lobby');
    });
    test('painted tiles outside the grid are dropped and off-map is empty', () {
      expect(idx.audioZone(9.5, 9.5)?.id, 'painted');
      expect(idx.at(-1, 3), isEmpty);
      expect(idx.at(10, 3), isEmpty);
    });
    test('bounds of a painted zone', () {
      final b = zoneBounds(const Zone(id: 'p', type: ZoneType.quiet, name: 'p', tiles: [11, 12, 23]), 10)!;
      expect([b.x, b.y, b.w, b.h], [1, 1, 3, 2]);
    });
  });

  group('packet codec (net.test.ts)', () {
    final all = <NetPacket>[
      const MovePacket('main', 12.345, 3.2, 'e', 1, 7),
      const StatePacket('main', 1, 2, 's'),
      const EmotePacket('confetti'),
      const SayPacket('hello'),
      const KnockPacket('z1'),
      const KnockAnswerPacket('z1', 'u5', true),
      const DoorPacket('z1', false),
      const FollowPacket(null),
      const FollowPacket('u9'),
      const InvitePacket('u2', 'main', 4, 5),
      const BellPacket('o1'),
    ];

    test('round-trips every packet type', () {
      for (final p in all) {
        final back = decode(encode(p))!;
        final want = p.toJson();
        if (p is MovePacket) want['x'] = 12.35;
        expect(back.toJson(), want, reason: p.t);
      }
    });
    test('keeps mv packets small', () {
      expect(encode(all.first).length, lessThan(64));
    });
    test('rejects malformed and hostile input', () {
      const bad = [
        'not json', 'null', '[]', '{"t":"mv"}', '{"t":"mv","m":"main","x":"1","y":2,"d":"s","w":1,"s":1}',
        '{"t":"mv","m":"main","x":1e9,"y":2,"d":"s","w":1,"s":1}', '{"t":"mv","m":"main","x":1,"y":2,"d":"up","w":1,"s":1}',
        '{"t":"emote","e":"<script>"}', '{"t":"say","text":"   "}', '{"t":"door","zone":"z","locked":"yes"}', '{"t":"nope"}',
      ];
      for (final s in bad) {
        expect(decode(utf8.encode(s)), isNull, reason: s);
      }
      expect(decode(List.filled(kMaxPacketBytes + 1, 32)), isNull);
    });
    test('caps chat bubbles at 280 chars', () {
      final p = decode(encode(SayPacket('x' * 400)));
      expect((p as SayPacket).text.length, 280);
    });
    test('only movement is lossy', () {
      expect(all.where((p) => !p.reliable).map((p) => p.t).toList(), ['mv']);
    });
    test('sequence comparison survives wrap-around', () {
      expect(seqNewer(2, 1), isTrue);
      expect(seqNewer(1, 2), isFalse);
      expect(seqNewer(0, 0xffffffff), isTrue);
      expect(seqNewer(5, 5), isFalse);
    });
    test('map and dm packets', () {
      expect(decode(encode(const MapPacket('main', 7)))!.toJson(), {'t': 'map', 'm': 'main', 'v': 7});
      expect((decode(encode(DmPacket('y' * 1200))) as DmPacket).text.length, kDmMax);
      expect(decode(utf8.encode('{"t":"map","m":"main","v":-1}')), isNull);
    });
  });
}
