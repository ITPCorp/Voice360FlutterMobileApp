// Meeting recording REC badge (#54174). The web's vitest cases
// (voice360-ucx-frontend src/spaces/engine/recording.test.ts) repeated against
// the Dart port, plus the {t:"rec"} codec, JoinGrant.settings.recording and the
// badge a MeetingSession works out as it moves between rooms.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/spaces/codec.dart';
import 'package:itp_voice/spaces/meeting/meeting_session.dart';
import 'package:itp_voice/spaces/placement.dart';
import 'package:itp_voice/spaces/recording.dart';
import 'package:itp_voice/spaces/schema.dart';

const on = RecordingPolicy(always: true, openFloor: true, off: []);
RecordingPolicy pol({bool always = true, bool openFloor = true, List<String> off = const []}) =>
    RecordingPolicy(always: always, openFloor: openFloor, off: off);

List<int> bytes(Object o) => utf8.encode(jsonEncode(o));

void main() {
  group('recording units (recording.test.ts)', () {
    test('names the unit from the map and the audio zone', () {
      expect(unitOf('main', 'boardroom', 'private'), 'main:boardroom');
      expect(unitOf('main', null, null), 'main:');
      // stage speakers and quiet zones are the open floor; phone booths never record
      expect(unitOf('main', 'stage-1', 'stage'), 'main:');
      expect(unitOf('main', 'q', 'quiet'), 'main:');
      expect(unitOf('main', 'booth', 'dnd'), isNull);
      expect(unitOf('', null, null), isNull);
    });

    test('parses keys back', () {
      expect(parseUnit('main:z1'), (mapId: 'main', zoneId: 'z1'));
      expect(parseUnit('floor2:'), (mapId: 'floor2', zoneId: ''));
      expect(parseUnit(':z'), isNull);
    });

    test('follows always, openFloor and off', () {
      expect(unitRecords(null, 'main:z1'), isFalse);
      expect(unitRecords(pol(always: false), 'main:z1'), isFalse);
      expect(unitRecords(on, 'main:z1'), isTrue);
      expect(unitRecords(pol(off: ['main:z1']), 'main:z1'), isFalse);
      expect(unitRecords(pol(openFloor: false), 'main:'), isFalse);
      expect(unitRecords(pol(off: ['main:']), 'main:'), isFalse);
      expect(unitRecords(pol(off: ['main:']), 'other:'), isTrue);
      expect(unitRecords(on, null), isFalse);
    });
  });

  group('REC badge (recording.test.ts)', () {
    test('is none when recording is off or the voice-api has none', () {
      expect(badgeState(null, const [], 'main', 'z1', 'private'), RecState.none);
      expect(badgeState(pol(always: false), const [], 'main', 'z1', 'private'), RecState.none);
    });

    test('is armed in a recording unit with fewer than 2 people, live when the server says so', () {
      expect(badgeState(on, const [], 'main', 'z1', 'private'), RecState.armed);
      expect(badgeState(on, const ['main:z1'], 'main', 'z1', 'private'), RecState.live);
      expect(badgeState(on, {'main:z1'}, 'main', 'z1', 'private'), RecState.live);
      // someone else's room being live does not light mine
      expect(badgeState(on, const ['main:z2'], 'main', 'z1', 'private'), RecState.armed);
    });

    test('covers the open floor only when openFloor is on', () {
      expect(badgeState(on, const [], 'main', null, null), RecState.armed);
      expect(badgeState(on, const ['main:'], 'main', null, null), RecState.live);
      expect(badgeState(pol(openFloor: false), const [], 'main', null, null), RecState.none);
      // a stage counts as the open floor
      expect(badgeState(on, const ['main:'], 'main', 'stage-1', 'stage'), RecState.live);
    });

    test('never shows in a phone booth, even if the list says the floor is live', () {
      expect(badgeState(on, const ['main:', 'main:booth'], 'main', 'booth', 'dnd'), RecState.none);
    });

    test('is none in a room switched off', () {
      expect(badgeState(pol(off: ['main:z1']), const [], 'main', 'z1', 'private'), RecState.none);
    });

    test("trusts the server's live list over a stale policy", () {
      expect(recState(pol(always: false), const ['main:z1'], 'main:z1'), RecState.live);
    });
  });

  group('REC signs (recording.test.ts)', () {
    test('marks the private zones that record', () {
      final zones = [
        (id: 'a', type: 'private'),
        (id: 'b', type: 'private'),
        (id: 'c', type: 'private'),
        (id: 'booth', type: 'dnd'),
        (id: 's', type: 'stage'),
      ];
      final signs = signsFor(pol(off: ['main:c']), const ['main:b'], 'main', zones);
      expect(signs, {'a': RecState.armed, 'b': RecState.live});
      expect(signsFor(null, const [], 'main', zones), isEmpty);
      expect(signsFor(pol(always: false), const [], 'main', zones), isEmpty);
    });
  });

  group('policy validation (recording.test.ts)', () {
    test('accepts a good policy, with or without live', () {
      expect(
          checkPolicy({
            'always': true,
            'openFloor': false,
            'off': ['main:z1', 'main:']
          }),
          pol(openFloor: false, off: ['main:z1', 'main:']));
      expect(
          checkPolicy({
            'always': true,
            'openFloor': true,
            'off': [],
            'live': ['main:']
          })?.live,
          ['main:']);
      expect(checkUnits(['7a1c-uuid:3f-uuid']), ['7a1c-uuid:3f-uuid']);
    });

    test('rejects anything off', () {
      for (final bad in <Object?>[
        null,
        1,
        'x',
        <Object?>[],
        {'always': 'yes', 'openFloor': true, 'off': []},
        {'always': true, 'openFloor': true},
        {'always': true, 'openFloor': true, 'off': 'main:'},
        {
          'always': true,
          'openFloor': true,
          'off': [1]
        },
        {
          'always': true,
          'openFloor': true,
          'off': ['nocolon']
        },
        {
          'always': true,
          'openFloor': true,
          'off': [':z']
        },
        {
          'always': true,
          'openFloor': true,
          'off': ['a b:c']
        },
        {
          'always': true,
          'openFloor': true,
          'off': [],
          'live': [false]
        },
      ]) {
        expect(checkPolicy(bad), isNull, reason: '$bad');
      }
      expect(checkUnits(List.filled(501, 'm:')), isNull);
    });
  });

  group('{t:"rec"} codec', () {
    final good = {
      't': 'rec',
      's': {
        'always': true,
        'openFloor': false,
        'off': ['main:booth']
      },
      'live': ['main:office'],
    };

    test('decodes from the server', () {
      final p = decode(bytes(good), server: true);
      expect(p, isA<RecPacket>());
      final r = p as RecPacket;
      expect(r.s, pol(openFloor: false, off: ['main:booth']));
      expect(r.live, ['main:office']);
      expect(r.reliable, isTrue);
    });

    test('is dropped from anyone but the server', () {
      expect(decode(bytes(good)), isNull);
    });

    test('drops the policy copy of live, the packet carries its own', () {
      final p = decode(
          bytes({
            ...good,
            's': {
              'always': true,
              'openFloor': true,
              'off': [],
              'live': ['x:']
            }
          }),
          server: true);
      expect((p as RecPacket).s.live, isNull);
      expect(p.live, ['main:office']);
    });

    test('ignores malformed packets', () {
      for (final bad in <Map<String, Object?>>[
        {'t': 'rec'},
        {'t': 'rec', 's': good['s']},
        {'t': 'rec', 's': good['s'], 'live': 'main:'},
        {
          't': 'rec',
          's': good['s'],
          'live': [1]
        },
        {
          't': 'rec',
          's': {'always': 1, 'openFloor': true, 'off': []},
          'live': []
        },
        {'t': 'rec', 's': null, 'live': []},
        {
          't': 'rec',
          's': {
            'always': true,
            'openFloor': true,
            'off': ['no space:x y']
          },
          'live': []
        },
      ]) {
        expect(decode(bytes(bad), server: true), isNull, reason: '$bad');
      }
    });

    test('takes a big server packet, not a big peer one', () {
      final many = {
        't': 'rec',
        's': {
          'always': true,
          'openFloor': true,
          'off': [for (var i = 0; i < 300; i++) 'main:zone-$i']
        },
        'live': <String>[],
      };
      final b = bytes(many);
      expect(b.length, greaterThan(kMaxPacketBytes));
      expect(b.length, lessThan(kServerMaxPacketBytes));
      expect(decode(b, server: true), isA<RecPacket>());
      expect(decode(b), isNull);
    });

    test('round-trips', () {
      final p = RecPacket(pol(off: ['main:']), const ['main:a']);
      final back = decode(encode(p), server: true) as RecPacket;
      expect(back.s, p.s);
      expect(back.live, p.live);
    });
  });

  group('JoinGrant.settings.recording', () {
    Map<String, dynamic> grant([Object? settings]) => {
          'livekitUrl': 'wss://lk',
          'token': 't',
          'identity': 'u5',
          'room': 'space-7',
          'me': {'userPk': 5, 'name': 'Ana'},
          if (settings != null) 'settings': settings,
        };

    test('parses always, openFloor, off and live', () {
      final g = JoinGrant.fromJson(grant({
        'games': true,
        'recording': {
          'always': true,
          'openFloor': true,
          'off': ['main:booth'],
          'live': ['main:']
        },
      }));
      expect(g.recording, const RecordingPolicy(always: true, openFloor: true, off: ['main:booth'], live: ['main:']));
    });

    test('an older voice-api without recording (or a broken one) means no recording', () {
      expect(JoinGrant.fromJson(grant()).recording, isNull);
      expect(JoinGrant.fromJson(grant({'games': true})).recording, isNull);
      expect(
          JoinGrant.fromJson(grant({
            'recording': {'always': 'yes'}
          })).recording,
          isNull);
      expect(JoinGrant.fromJson(grant('nope')).recording, isNull);
    });
  });

  group('MeetingSession REC badge', () {
    SpaceMap map() => SpaceMap(
          id: 'main',
          name: 'Main',
          width: 30,
          height: 20,
          floor: List.filled(600, 1),
          floorPalette: const [FloorTileRef('', 0, null), FloorTileRef('wood', 0, null)],
          zones: const [
            Zone(id: 'office', type: ZoneType.private, name: 'Office', rect: ZoneRect(2, 2, 5, 4)),
            Zone(id: 'booth', type: ZoneType.dnd, name: 'Booth', rect: ZoneRect(10, 2, 3, 3)),
            Zone(id: 'stage', type: ZoneType.stage, name: 'Stage', rect: ZoneRect(16, 2, 6, 4)),
            Zone(id: 'quiet-room', type: ZoneType.private, name: 'Quiet room', rect: ZoneRect(2, 10, 5, 4)),
          ],
          spawn: (x: 25, y: 15),
        );

    MeetingSession session(Map<String, dynamic>? recording) => MeetingSession(
          grant: JoinGrant.fromJson({
            'livekitUrl': 'wss://lk',
            'token': 't',
            'identity': 'u5',
            'room': 'space-7',
            'me': {'userPk': 5, 'name': 'Ana'},
            'settings': {if (recording != null) 'recording': recording},
          }),
          spacePk: 7,
          spaceName: 'Our office',
          map: map(),
          library: Library.empty,
        );

    test('follows the room I sit in and the server packets', () async {
      final s = session({
        'always': true,
        'openFloor': true,
        'off': ['main:quiet-room'],
        'live': []
      });
      s.moveToZone('office');
      expect(s.audioZone?.id, 'office');
      expect(s.recUnit, 'main:office');
      expect(s.recBadge.value, RecState.armed);

      // a packet replaces the whole policy, so it carries the off list again
      s.onServerPacket(RecPacket(pol(off: ['main:quiet-room']), const ['main:office']));
      expect(s.recBadge.value, RecState.live);

      // switched-off room, phone booth: nothing
      s.moveToZone('quiet-room');
      expect(s.recBadge.value, RecState.none);
      s.moveToZone('booth');
      expect(s.recUnit, isNull);
      expect(s.recBadge.value, RecState.none);

      // a stage is the open floor
      s.moveToZone('stage');
      expect(s.recUnit, 'main:');
      expect(s.recBadge.value, RecState.armed);
      s.onServerPacket(const RecPacket(on, ['main:']));
      expect(s.recBadge.value, RecState.live);

      // an admin turns recording off
      s.onServerPacket(RecPacket(pol(always: false), const []));
      expect(s.recBadge.value, RecState.none);
      expect(s.recSigns(), isEmpty);
      await s.leave();
    });

    test('live from the JoinGrant lights the badge right away', () async {
      final s = session({
        'always': true,
        'openFloor': false,
        'off': [],
        'live': ['main:office']
      });
      s.moveToZone('office');
      expect(s.recBadge.value, RecState.live);
      expect(s.recSigns(), {'office': RecState.live, 'quiet-room': RecState.armed});
      await s.leave();
    });

    test('no recording in the grant: no badge anywhere', () async {
      final s = session(null);
      for (final z in ['office', 'stage', 'booth']) {
        s.moveToZone(z);
        expect(s.recBadge.value, RecState.none, reason: z);
      }
      await s.leave();
    });
  });
}
