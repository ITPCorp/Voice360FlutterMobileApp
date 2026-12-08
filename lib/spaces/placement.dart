// Where a phone user sits. Phones don't walk: joining a room puts the avatar
// on a free seat inside that zone (a chair or sofa from the art library, same
// seat math as the web's world.ts seatsOf), or on a free floor tile inside the
// zone when there is no seat. Web users then see the phone user sitting in the
// room, and the zone/position rules (private rooms, SFU permissions) hold.
import 'dart:math' as math;

import 'package:itp_voice/spaces/rules.dart';
import 'package:itp_voice/spaces/schema.dart';

class LibraryEntry {
  final String id;
  final String name;
  final String category;
  final double fw, fh;
  final bool collides;
  final List<({double x, double y, String d})> seats;
  final String? image0;
  const LibraryEntry({
    required this.id,
    required this.name,
    required this.category,
    this.fw = 1,
    this.fh = 1,
    this.collides = false,
    this.seats = const [],
    this.image0,
  });

  factory LibraryEntry.fromJson(Map<String, dynamic> j) {
    final fp = (j['footprint'] as Map?) ?? const {};
    final images = (j['images'] as Map?) ?? const {};
    return LibraryEntry(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      category: (j['category'] ?? '').toString(),
      fw: (fp['w'] as num?)?.toDouble() ?? 1,
      fh: (fp['h'] as num?)?.toDouble() ?? 1,
      collides: j['collides'] == true,
      seats: ((j['seats'] as List?) ?? const [])
          .whereType<Map>()
          .map((s) => (x: (s['x'] as num?)?.toDouble() ?? 0.5, y: (s['y'] as num?)?.toDouble() ?? 0.5, d: (s['d'] ?? 's').toString()))
          .toList(),
      image0: images['0']?.toString(),
    );
  }
}

/// public/spaces/library/manifest.json, reduced to what the phone uses.
class Library {
  final Map<String, LibraryEntry> entries;
  const Library(this.entries);
  static const empty = Library({});

  factory Library.fromJson(Map<String, dynamic> j) {
    final out = <String, LibraryEntry>{};
    for (final e in (j['entries'] as List? ?? const [])) {
      if (e is Map) {
        final le = LibraryEntry.fromJson(e.map((k, v) => MapEntry(k.toString(), v)));
        out[le.id] = le;
      }
    }
    return Library(out);
  }

  LibraryEntry? operator [](String kind) => entries[kind];
}

class Seat {
  final double x, y;
  final String d;
  final String objectId;
  const Seat(this.x, this.y, this.d, this.objectId);
}

const List<String> _rotDir = ['s', 'w', 'n', 'e']; // clockwise from south (world.ts ROT_DIR)

String rotateDir(String d, int rotation) {
  final i = _rotDir.indexOf(d);
  if (i < 0) return d;
  return _rotDir[(i + (rotation / 90).round()) % 4];
}

({double x, double y, double w, double h}) objectFootprint(MapObject o, LibraryEntry? e) {
  final fw = e?.fw ?? 1, fh = e?.fh ?? 1;
  final swap = o.rotation == 90 || o.rotation == 270;
  return (x: o.x, y: o.y, w: (swap ? fh : fw) * o.scale, h: (swap ? fw : fh) * o.scale);
}

/// Seat points of an object in world tile coords (world.ts seatsOf).
List<Seat> seatsOf(MapObject o, LibraryEntry? e) {
  if (e == null || e.seats.isEmpty) return const [];
  final w = e.fw, h = e.fh;
  return e.seats.map((s) {
    var x = s.x, y = s.y;
    if (o.flipX) x = w - x;
    var cw = w, ch = h;
    for (var r = 0; r < o.rotation; r += 90) {
      final nx = ch - y, ny = x;
      x = nx;
      y = ny;
      final t = cw;
      cw = ch;
      ch = t;
    }
    return Seat(o.x + x * o.scale, o.y + y * o.scale, rotateDir(s.d, o.rotation), o.id);
  }).toList();
}

/// Blocked tiles: void floor and colliding objects without seats (grid.ts buildGrid,
/// walls ignored: a spot inside a zone is never on a wall edge's far side).
List<bool> blockedTiles(SpaceMap map, Library lib) {
  final n = map.width * map.height;
  final blocked = List<bool>.generate(n, (i) => i >= map.floor.length || map.floor[i] == 0);
  for (final o in map.objects) {
    final e = lib[o.kind];
    final collides = o.collides ?? e?.collides ?? false;
    if (!collides || o.layer == 'below') continue;
    if (e != null && e.seats.isNotEmpty) continue;
    final fp = objectFootprint(o, e);
    for (var y = fp.y.floor(); y < (fp.y + fp.h).ceil(); y++) {
      for (var x = fp.x.floor(); x < (fp.x + fp.w).ceil(); x++) {
        if (x >= 0 && y >= 0 && x < map.width && y < map.height) blocked[y * map.width + x] = true;
      }
    }
  }
  return blocked;
}

/// A spot inside zone [zoneId] away from [others]: a free seat first (closest to
/// the zone's middle), else a free walkable tile centre, else the zone centre.
/// Returns null only when the zone does not exist on this map.
({double x, double y, String d})? spotInZone(
  SpaceMap map,
  String zoneId,
  Library lib, {
  List<({double x, double y})> others = const [],
}) {
  final idx = ZoneIndex(map);
  final zone = idx.byId[zoneId];
  if (zone == null) return null;
  final b = zoneBounds(zone, map.width);
  if (b == null) return null;
  final cx = b.x + b.w / 2, cy = b.y + b.h / 2;
  bool free(double x, double y, double min) =>
      others.every((o) => math.sqrt((o.x - x) * (o.x - x) + (o.y - y) * (o.y - y)) >= min);

  final seats = <Seat>[
    for (final o in map.objects) ...seatsOf(o, lib[o.kind]).where((s) => idx.inZone(zoneId, s.x, s.y)),
  ]..sort((a, b) => _dist(a.x, a.y, cx, cy).compareTo(_dist(b.x, b.y, cx, cy)));
  for (final s in seats) {
    if (free(s.x, s.y, 0.6)) return (x: s.x, y: s.y, d: s.d);
  }

  final blocked = blockedTiles(map, lib);
  final tiles = zoneTiles(zone, map.width, map.height).where((i) => !blocked[i]).toList()
    ..sort((a, b) => _dist(a % map.width + 0.5, a ~/ map.width + 0.5, cx, cy)
        .compareTo(_dist(b % map.width + 0.5, b ~/ map.width + 0.5, cx, cy)));
  for (final i in tiles) {
    final x = i % map.width + 0.5, y = i ~/ map.width + 0.5;
    if (free(x, y, 0.9)) return (x: x, y: y, d: 's');
  }
  if (tiles.isNotEmpty) {
    final i = tiles.first;
    return (x: i % map.width + 0.5, y: i ~/ map.width + 0.5, d: 's');
  }
  return (x: cx, y: cy, d: 's');
}

double _dist(double ax, double ay, double bx, double by) => math.sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by));
