// Where a phone user sits, and guest link parsing.
import 'package:flutter_test/flutter_test.dart';
import 'package:itp_voice/spaces/placement.dart';
import 'package:itp_voice/spaces/rules.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';

void main() {
  const lib = Library({
    'chair.office': LibraryEntry(
        id: 'chair.office', name: 'Chair', category: 'seating', seats: [(x: 0.5, y: 0.55, d: 's')]),
    'table.round': LibraryEntry(id: 'table.round', name: 'Table', category: 'tables', fw: 2, fh: 2, collides: true),
  });

  SpaceMap room({List<MapObject> objects = const []}) => SpaceMap(
        id: 'main',
        name: 'Main',
        width: 12,
        height: 10,
        floor: List.filled(120, 1),
        floorPalette: const [FloorTileRef('', 0, null), FloorTileRef('wood', 0, null)],
        objects: objects,
        zones: const [Zone(id: 'harbor', type: ZoneType.private, name: 'Harbor', rect: ZoneRect(2, 2, 5, 4))],
        spawn: (x: 10, y: 8),
      );

  test('sits on the free seat nearest the middle of the room', () {
    final m = room(objects: const [
      MapObject(id: 'c1', kind: 'chair.office', x: 2, y: 2),
      MapObject(id: 'c2', kind: 'chair.office', x: 4, y: 3),
      MapObject(id: 'c3', kind: 'chair.office', x: 9, y: 3), // outside the room
    ]);
    final s = spotInZone(m, 'harbor', lib)!;
    expect([s.x, s.y], [4.5, 3.55]);
    // c2 taken: next seat
    final s2 = spotInZone(m, 'harbor', lib, others: [(x: 4.5, y: 3.55)])!;
    expect([s2.x, s2.y], [2.5, 2.55]);
    expect(ZoneIndex(m).audioZone(s2.x, s2.y)?.id, 'harbor');
  });

  test('without seats takes a free floor tile inside the room, never under a table', () {
    final m = room(objects: const [MapObject(id: 't', kind: 'table.round', x: 4, y: 3)]);
    final s = spotInZone(m, 'harbor', lib)!;
    final idx = ZoneIndex(m);
    expect(idx.inZone('harbor', s.x, s.y), isTrue);
    final blocked = blockedTiles(m, lib);
    expect(blocked[s.y.floor() * m.width + s.x.floor()], isFalse);
    // Nobody stacked on top of another person.
    final s2 = spotInZone(m, 'harbor', lib, others: [(x: s.x, y: s.y)])!;
    expect((s2.x - s.x).abs() + (s2.y - s.y).abs(), greaterThan(0.8));
  });

  test('rotated seats follow world.ts seatsOf', () {
    const o = MapObject(id: 'c', kind: 'chair.office', x: 5, y: 5, rotation: 90);
    final seats = seatsOf(o, lib['chair.office']);
    // footprint 1x1: (x, y) -> (h - y, x) = (0.45, 0.5); facing s -> w
    expect(seats.single.x, closeTo(5.45, 1e-9));
    expect(seats.single.y, closeTo(5.5, 1e-9));
    expect(seats.single.d, 'w');
  });

  test('unknown zone gives null', () {
    expect(spotInZone(room(), 'nope', lib), isNull);
  });

  group('guest links', () {
    const code = 'AbCdEfGhIjKlMnOpQrStUvWxYz012345';
    test('universal link, prod host and custom scheme', () {
      expect(guestCodeFromUri(Uri.parse('https://ucx.dev.voice360.app/spaces/guest/$code')), code);
      expect(guestCodeFromUri(Uri.parse('https://ucx.voice360.app/spaces/guest/$code/')), code);
      expect(guestCodeFromUri(Uri.parse('voice360://spaces/guest/$code')), code);
    });
    test('anything else is ignored', () {
      expect(guestCodeFromUri(Uri.parse('https://evil.example/spaces/guest/$code')), isNull);
      expect(guestCodeFromUri(Uri.parse('https://ucx.dev.voice360.app/spaces/5')), isNull);
      expect(guestCodeFromUri(Uri.parse('https://ucx.dev.voice360.app/spaces/guest/a b')), isNull);
      expect(guestCodeFromUri(Uri.parse('itpvoice://login')), isNull);
    });
  });
}
