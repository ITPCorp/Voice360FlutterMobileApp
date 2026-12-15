// People from other companies (docs/SPACES.md "People from other companies"):
// the Spaces tab gate, the "Shared with you" list, ExternalJoin parsing, the
// signed-in guest-link errors, the spaces_invite frame, and the landing rule
// (same cases as the web's src/spaces/ui/guestLanding.test.ts).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:itp_voice/spaces/gate.dart';
import 'package:itp_voice/spaces/landing.dart';
import 'package:itp_voice/spaces/meeting/meeting_session.dart';
import 'package:itp_voice/spaces/placement.dart';
import 'package:itp_voice/spaces/rules.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';
import 'package:itp_voice/spaces/spaces_presence.dart' show parseInviteFrame;
import 'package:itp_voice/storage_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _externalJoin({String? lobby, Map<String, dynamic>? inviter = const {'identity': 'u42', 'userPk': 42}}) => {
      'livekitUrl': 'wss://lk.example',
      'token': 'lk-token',
      'identity': 'ext:186:774',
      'room': 'space_7',
      'me': {
        'userPk': null,
        'name': 'Jacob Smith · T&S Roofing',
        'extension': null,
        'look': {'style': 'chip'},
        'guest': true,
        'external': true,
        'company': 'T&S Roofing',
      },
      'space': {
        'pk': 7,
        'name': 'Our office',
        'homeMapId': 'main',
        'maps': [
          {'id': 'main', 'name': 'Main'}
        ],
        'branding': {'accent': '#0ea5e9'},
      },
      'lobbyZone': lobby,
      'inviter': inviter,
      'host': {'company': 'ITP360'},
      'settings': {'games': true},
    };

void main() {
  group('Spaces tab gate (same rule as UCX web availability.ts)', () {
    Probe p(int? status, [int count = 0]) => (status: status, count: count);

    test('own GET /spaces answers 200: shown, even with no space yet', () {
      expect(spacesTabVisible(own: p(200, 0), shared: p(404), previous: false), isTrue);
      expect(spacesTabVisible(own: p(200, 3), shared: p(200, 0), previous: false), isTrue);
    });

    test('own 404 but someone shared a space: shown', () {
      expect(spacesTabVisible(own: p(404), shared: p(200, 1), previous: false), isTrue);
    });

    test('404 on both, or own 404 and an empty shared list: hidden', () {
      expect(spacesTabVisible(own: p(404), shared: p(404), previous: true), isFalse);
      expect(spacesTabVisible(own: p(404), shared: p(200, 0), previous: true), isFalse);
    });

    test('network errors and 5xx keep the last answer', () {
      expect(spacesTabVisible(own: p(null), shared: p(null), previous: true), isTrue);
      expect(spacesTabVisible(own: p(null), shared: p(null), previous: false), isFalse);
      expect(spacesTabVisible(own: p(503), shared: p(200, 0), previous: true), isTrue);
      expect(spacesTabVisible(own: p(404), shared: p(null), previous: true), isTrue);
      // ...but a shared space still shows it when the own probe failed.
      expect(spacesTabVisible(own: p(null), shared: p(200, 2), previous: false), isTrue);
    });
  });

  group('Shared with you list', () {
    test('parses SharedSpace rows, pending first, then by company and name', () {
      final list = SharedSpace.parseList([
        {
          'id': 'm2',
          'status': 'accepted',
          'invitedAt': '2026-12-14T10:00:00Z',
          'acceptedAt': '2026-12-14T11:00:00Z',
          'company': 'ITP360',
          'space': {'pk': 7, 'name': 'Our office', 'branding': {'accent': '#112233'}, 'online': 3},
        },
        {
          'id': 'm1',
          'status': 'pending',
          'invitedAt': '2026-12-15T10:00:00Z',
          'acceptedAt': null,
          'company': 'Knack',
          'space': {'pk': 9, 'name': 'HQ'},
        },
        {'id': 'm3', 'status': 'accepted', 'company': 'Acme', 'space': {'pk': 3, 'name': 'Floor 2'}},
      ]);
      expect(list.map((s) => s.id), ['m1', 'm3', 'm2']);
      final first = list.first;
      expect(first.pending, isTrue);
      expect(first.company, 'Knack');
      expect(first.spaceName, 'HQ');
      expect(first.spacePk, 9);
      expect(first.online, 0);
      final itp = list.last;
      expect(itp.accepted, isTrue);
      expect(itp.acceptedAt, '2026-12-14T11:00:00Z');
      expect(itp.online, 3);
      expect(itp.branding.accent, '#112233');
    });

    test('drops rows without an id or with a closed status; tolerates junk', () {
      final list = SharedSpace.parseList([
        {'status': 'pending', 'company': 'X', 'space': {'pk': 1, 'name': 'A'}},
        {'id': 'r', 'status': 'revoked', 'company': 'X', 'space': {'pk': 1, 'name': 'A'}},
        {'id': 'd', 'status': 'declined', 'company': 'X', 'space': {'pk': 1, 'name': 'A'}},
        'junk',
        {'id': 'ok', 'status': 'pending', 'company': 'X', 'space': {'pk': 1, 'name': 'A'}},
      ]);
      expect(list.map((s) => s.id), ['ok']);
      expect(SharedSpace.parseList(null), isEmpty);
      expect(SharedSpace.parseList({'not': 'a list'}), isEmpty);
    });

    test('accepting keeps the row and flips the status', () {
      final s = SharedSpace.parseList([
        {'id': 'm1', 'status': 'pending', 'company': 'ITP360', 'space': {'pk': 7, 'name': 'Our office'}},
      ]).single;
      final a = s.copyWith(status: 'accepted');
      expect(a.accepted, isTrue);
      expect([a.id, a.company, a.spaceName, a.spacePk], ['m1', 'ITP360', 'Our office', 7]);
    });
  });

  group('ExternalJoin and guest grants', () {
    test('a shared-space join is a visitor session named "Name · Company"', () {
      final g = JoinGrant.fromJson(_externalJoin());
      expect(g.guest, isTrue, reason: 'read-only like a guest');
      expect(g.external, isTrue);
      expect(g.name, 'Jacob Smith · T&S Roofing');
      expect(g.personName, 'Jacob Smith');
      expect(g.company, 'T&S Roofing');
      expect(g.hostCompany, 'ITP360');
      expect(g.userPk, isNull);
      expect(g.extension, isNull);
      expect(g.identity, 'ext:186:774');
      expect(g.space!.pk, 7);
      expect(g.space!.homeMapId, 'main');
      expect(g.lobbyZone, isNull);
      expect(g.inviterIdentity, 'u42');
    });

    test('a signed-in guest-link join (g identity, company, no external flag) is external too', () {
      final j = _externalJoin(lobby: 'private-1', inviter: null);
      j['identity'] = 'g0123abcd';
      (j['me'] as Map).remove('external');
      j.remove('host');
      final g = JoinGrant.fromJson(j);
      expect(g.guest, isTrue);
      expect(g.external, isTrue);
      expect(g.lobbyZone, 'private-1');
      expect(g.inviterIdentity, isNull);
      expect(g.hostCompany, isNull);
    });

    test('an anonymous guest grant is not external but still names the inviter', () {
      final g = JoinGrant.fromJson({
        'livekitUrl': 'wss://lk',
        'token': 't',
        'identity': 'gabc',
        'room': 'space_7',
        'me': {'userPk': null, 'name': 'Riley Phone', 'look': {'style': 'chip'}, 'guest': true},
        'space': {'pk': 7, 'name': 'Our office', 'homeMapId': 'main', 'maps': []},
        'lobbyZone': null,
        'inviter': {'identity': 'u781', 'userPk': 781},
      });
      expect(g.guest, isTrue);
      expect(g.external, isFalse);
      expect(g.personName, 'Riley Phone');
      expect(g.inviterIdentity, 'u781');
    });

    test('member grants stay members', () {
      final g = JoinGrant.fromJson({
        'livekitUrl': 'wss://lk',
        'token': 't',
        'identity': 'u774',
        'room': 'space_7',
        'me': {'userPk': 774, 'name': 'Ana', 'extension': '101', 'look': {}},
      });
      expect(g.guest, isFalse);
      expect(g.external, isFalse);
      expect(g.inviterIdentity, isNull);
    });
  });

  group('spaces_invite itp-ws frame', () {
    test('parses id, space name, company and status', () {
      final f = parseInviteFrame({'id': 'm1', 'spaceName': 'Our office', 'company': 'ITP360', 'status': 'pending', 'accountId': '186'});
      expect(f, isNotNull);
      expect([f!.id, f.spaceName, f.company, f.status], ['m1', 'Our office', 'ITP360', 'pending']);
    });
    test('no id = ignored; missing fields get defaults', () {
      expect(parseInviteFrame({'spaceName': 'x'}), isNull);
      final f = parseInviteFrame({'id': 'm2'})!;
      expect([f.spaceName, f.company, f.status], ['a space', '', 'pending']);
    });
  });

  group('SpacesApi cross-account routes', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({StorageKeys.API_ID: 'acct186', StorageKeys.REFRESH_TOKEN: 'jwt-1'});
      Get.put<SharedPreferences>(await SharedPreferences.getInstance());
    });

    http.Response env(int status, Object? result, {String? code, String? message}) => http.Response(
        jsonEncode({
          'result': result,
          'errors': status >= 400 ? true : null,
          'error': code == null ? null : {'code': code, 'error_message': message ?? ''},
          'message': message ?? 'ok',
        }),
        status,
        headers: {'content-type': 'application/json'});

    test('GET /shared under the user\'s own account with the portal JWT', () async {
      late http.Request seen;
      final api = SpacesApi(client: MockClient((r) async {
        seen = r;
        return env(200, [
          {'id': 'm1', 'status': 'pending', 'company': 'ITP360', 'space': {'pk': 7, 'name': 'Our office'}}
        ]);
      }));
      final list = await api.shared();
      expect(seen.method, 'GET');
      expect(seen.url.path, endsWith('/acct186/my-extension/spaces/shared'));
      expect(seen.headers['Authorization'], 'Bearer jwt-1');
      expect(list.single.company, 'ITP360');
    });

    test('accept, decline and join hit /shared/<id>/...', () async {
      final paths = <String>[];
      final api = SpacesApi(client: MockClient((r) async {
        paths.add('${r.method} ${r.url.path.split('/my-extension/spaces').last}');
        if (r.url.path.endsWith('/join')) return env(200, _externalJoin());
        if (r.url.path.endsWith('/accept')) {
          return env(200, {'id': 'm1', 'status': 'accepted', 'company': 'ITP360', 'space': {'pk': 7, 'name': 'Our office'}});
        }
        return env(200, null);
      }));
      final a = await api.acceptShared('m1');
      expect(a!.accepted, isTrue);
      await api.declineShared('m2');
      final g = await api.joinShared('m1');
      expect(g.external, isTrue);
      expect(paths, ['POST /shared/m1/accept', 'POST /shared/m2/decline', 'POST /shared/m1/join']);
    });

    test('guest-join sends the code; 409 SPACES_OWN_ACCOUNT and 404 are told apart', () async {
      var mode = 0;
      String? body;
      final api = SpacesApi(client: MockClient((r) async {
        body = r.body;
        expect(r.url.path, endsWith('/acct186/my-extension/spaces/guest-join'));
        return switch (mode) {
          0 => env(200, _externalJoin(lobby: null)),
          1 => env(409, null, code: 'SPACES_OWN_ACCOUNT', message: 'This space is on your own account. Open it from Spaces.'),
          _ => http.Response('{"result":null,"errors":null,"error":null,"message":"Not found"}', 404),
        };
      }));
      final g = await api.signedInGuestJoin('abcdEFGH1234');
      expect(jsonDecode(body!), {'code': 'abcdEFGH1234'});
      expect(g.personName, 'Jacob Smith');
      mode = 1;
      await expectLater(
          api.signedInGuestJoin('abcdEFGH1234'),
          throwsA(isA<SpacesApiError>()
              .having((e) => e.ownAccount, 'ownAccount', isTrue)
              .having((e) => e.message, 'message', contains('own account'))));
      mode = 2;
      await expectLater(
          api.signedInGuestJoin('abcdEFGH1234'),
          throwsA(isA<SpacesApiError>().having((e) => e.status, 'status', 404).having((e) => e.ownAccount, 'own', isFalse)));
    });
  });

  group('landing next to the inviter (web guestLanding.test.ts cases)', () {
    const types = {'private-8': ZoneType.private, 'lobby': ZoneType.lobby, 'arena': 'game', 'desk-3': ZoneType.desk};
    String? zt(String id) => types[id];

    test("lands in the inviter's private room", () {
      expect(landingFor((map: 'main', x: 5, y: 6, zone: 'private-8'), 'main', zt), const LandInZone('private-8', private: true));
    });
    test('lands in a lobby zone without a pass', () {
      expect(landingFor((map: 'main', x: 5, y: 6, zone: 'lobby'), 'main', zt), const LandInZone('lobby'));
    });
    test('stands next to them in the open or in a game room', () {
      expect(landingFor((map: 'main', x: 5, y: 6, zone: ''), 'main', zt), const LandNear(5, 7));
      expect(landingFor((map: 'main', x: 5, y: 6, zone: 'arena'), 'main', zt), const LandNear(5, 7));
    });
    test('stays at the spawn point when the inviter is away or on another floor', () {
      expect(landingFor(null, 'main', zt), isNull);
      expect(landingFor((map: 'roof', x: 5, y: 6, zone: 'private-8'), 'main', zt), isNull);
    });
    test('only for visitor joins with no lobby zone and a known inviter', () {
      expect(shouldLandNearInviter(guest: true, lobbyZone: null, inviter: 'u42', myId: 'ext:1:2'), isTrue);
      expect(shouldLandNearInviter(guest: true, lobbyZone: '', inviter: 'u42', myId: 'g1'), isTrue);
      expect(shouldLandNearInviter(guest: true, lobbyZone: 'private-1', inviter: 'u42', myId: 'g1'), isFalse);
      expect(shouldLandNearInviter(guest: true, lobbyZone: null, inviter: null, myId: 'g1'), isFalse);
      expect(shouldLandNearInviter(guest: false, lobbyZone: null, inviter: 'u42', myId: 'u7'), isFalse);
      expect(shouldLandNearInviter(guest: true, lobbyZone: null, inviter: 'g1', myId: 'g1'), isFalse);
    });
  });

  group('MeetingSession applies the landing', () {
    const lib = Library({
      'chair.office': LibraryEntry(id: 'chair.office', name: 'Chair', category: 'seating', seats: [(x: 0.5, y: 0.55, d: 's')]),
    });
    SpaceMap map() => SpaceMap(
          id: 'main',
          name: 'Main',
          width: 20,
          height: 14,
          floor: List.filled(280, 1),
          floorPalette: const [FloorTileRef('', 0, null), FloorTileRef('wood', 0, null)],
          objects: const [MapObject(id: 'c1', kind: 'chair.office', x: 4, y: 3)],
          zones: const [Zone(id: 'office', type: ZoneType.private, name: "Caesar's office", rect: ZoneRect(2, 2, 5, 4))],
          spawn: (x: 16, y: 11),
        );

    MeetingSession session() => MeetingSession(
          grant: JoinGrant.fromJson(_externalJoin()),
          spacePk: 7,
          spaceName: 'Our office',
          map: map(),
          library: lib,
          guestToken: 'lk-token',
        );

    test('inviter in a private room: sits inside that room', () async {
      final s = session();
      s.peers['u42'] = Peer('u42', 'Caesar', guest: false, userPk: 42)
        ..map = 'main'
        ..x = 3.5
        ..y = 3.5
        ..zone = 'office'
        ..placed = true;
      await s.landNearInviterNow();
      expect(s.landing, const LandInZone('office', private: true));
      expect(ZoneIndex(s.map).inZone('office', s.position.x, s.position.y), isTrue);
      expect(s.audioZone?.id, 'office');
      await s.leave();
    });

    test('inviter in the open: stands next to them, out of any room', () async {
      final s = session();
      s.peers['u42'] = Peer('u42', 'Caesar', guest: false, userPk: 42)
        ..map = 'main'
        ..x = 12.5
        ..y = 8.5
        ..zone = ''
        ..placed = true;
      await s.landNearInviterNow();
      expect(s.landing, const LandNear(12.5, 9.5));
      final d = (s.position.x - 12.5).abs() + (s.position.y - 9.5).abs();
      expect(d, lessThan(1.6));
      expect(s.audioZone, isNull);
      await s.leave();
    });

    test('inviter not in the space: gives up after 5 s and stays put', () async {
      final s = session();
      final before = s.position;
      final t0 = DateTime.now();
      await s.landNearInviterNow();
      expect(DateTime.now().difference(t0).inMilliseconds, greaterThanOrEqualTo(4900));
      expect(s.landing, isNull);
      expect(s.position, before);
      await s.leave();
    }, timeout: const Timeout(Duration(seconds: 20)));
  });
}
