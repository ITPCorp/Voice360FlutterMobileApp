// Who hears whom, which zone you are in, and who may subscribe to you.
// Straight ports of the web's pure rule files so a phone and a browser make the
// same decisions:
//   engine/zones.ts   -> ZoneIndex, zoneTiles, zoneBounds
//   av/proximity.ts   -> falloff, panFor, hearing
//   av/privacy.ts     -> subscriptionPolicy, policyKey
//   net/livekit.ts    -> peerAttrs
//   engine/SpaceEngine.ts identityInfo
// test/spaces/rules_test.dart repeats the web's vitest cases.
import 'dart:math' as math;

import 'package:itp_voice/spaces/schema.dart';

// ---------------------------------------------------------------- zones

/// Zone types that decide who hears whom. A tile belongs to at most one of these.
const Set<String> kAudioZones = {ZoneType.private, ZoneType.stage, ZoneType.quiet, ZoneType.dnd};
const Map<String, int> _rank = {ZoneType.private: 4, ZoneType.dnd: 3, ZoneType.stage: 2, ZoneType.quiet: 1};

List<int> zoneTiles(Zone z, int w, int h) {
  final t = z.tiles;
  if (t != null) return t.where((i) => i >= 0 && i < w * h).toList();
  final r = z.rect;
  if (r == null) return const [];
  final out = <int>[];
  final x0 = math.max(0, r.x.floor()), y0 = math.max(0, r.y.floor());
  final x1 = math.min(w, (r.x + r.w).ceil()), y1 = math.min(h, (r.y + r.h).ceil());
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      out.add(y * w + x);
    }
  }
  return out;
}

/// Bounding box of a zone in tiles.
ZoneRect? zoneBounds(Zone z, int w) {
  if (z.rect != null) return z.rect;
  final t = z.tiles;
  if (t == null || t.isEmpty) return null;
  var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
  for (final i in t) {
    final x = (i % w).toDouble(), y = (i ~/ w).toDouble();
    x0 = math.min(x0, x);
    y0 = math.min(y0, y);
    x1 = math.max(x1, x + 1);
    y1 = math.max(y1, y + 1);
  }
  return ZoneRect(x0, y0, x1 - x0, y1 - y0);
}

class ZoneIndex {
  final int w;
  final int h;
  final List<List<Zone>?> _cells;
  final Map<String, Zone> byId = {};

  ZoneIndex(SpaceMap map)
      : w = map.width,
        h = map.height,
        _cells = List<List<Zone>?>.filled(map.width * map.height, null) {
    for (final z in map.zones) {
      byId[z.id] = z;
      for (final i in zoneTiles(z, w, h)) {
        (_cells[i] ??= <Zone>[]).add(z);
      }
    }
  }

  /// For tests: build from bare dimensions + zones.
  ZoneIndex.of(int width, int height, List<Zone> zones)
      : this(SpaceMap(id: 'main', name: '', width: width, height: height, zones: zones));

  List<Zone> at(double x, double y) {
    final tx = x.floor(), ty = y.floor();
    if (tx < 0 || ty < 0 || tx >= w || ty >= h) return const [];
    return _cells[ty * w + tx] ?? const [];
  }

  /// The zone that governs audio at this point: private > dnd > stage > quiet.
  Zone? audioZone(double x, double y) {
    Zone? best;
    for (final z in at(x, y)) {
      if (!kAudioZones.contains(z.type)) continue;
      if (best == null || _rank[z.type]! > _rank[best.type]!) best = z;
    }
    return best;
  }

  Zone? first(double x, double y, String type) {
    for (final z in at(x, y)) {
      if (z.type == type) return z;
    }
    return null;
  }

  bool inZone(String id, double x, double y) => at(x, y).any((z) => z.id == id);
}

// ---------------------------------------------------------------- proximity

class Listener {
  final String map;
  final double x;
  final double y;
  final String? zone;
  final String? zoneType;
  final bool onCall;
  final bool dnd;
  const Listener({
    required this.map,
    required this.x,
    required this.y,
    this.zone,
    this.zoneType,
    this.onCall = false,
    this.dnd = false,
  });
}

class Hearing {
  final bool subscribe;
  final double gain;
  final double pan;

  /// far | near | zone | stage | other-map | on-call | dnd | quiet | outside-zone
  final String reason;
  const Hearing(this.subscribe, this.gain, this.pan, this.reason);
  @override
  String toString() => 'Hearing($subscribe, $gain, $pan, $reason)';
}

const double kSubscribeMargin = 1.5;
const double kMaxPan = 0.8;

/// Distance falloff: 1 inside `full`, smooth fade to 0 at `radius`.
double falloff(double d, double full, double radius) {
  if (d <= full) return 1;
  if (d >= radius) return 0;
  final t = (d - full) / math.max(1e-6, radius - full);
  return 1 - t * t * (3 - 2 * t);
}

double panFor(double dx, double radius) => (dx / math.max(1, radius)).clamp(-kMaxPan, kMaxPan).toDouble();

/// How `me` hears `other` (av/proximity.ts hearing()).
Hearing hearing(Listener me, Listener other, [MapSettings settings = const MapSettings(), bool wasSubscribed = false]) {
  final radius = settings.proximityRadius;
  final full = math.min(radius, settings.fullVolumeRadius);
  final spatial = settings.spatialPan;
  Hearing off(String reason) => Hearing(false, 0, 0, reason);

  if (me.map != other.map) return off('other-map');
  if (me.onCall || other.onCall) return off('on-call');
  if (me.dnd || other.dnd || me.zoneType == ZoneType.dnd || other.zoneType == ZoneType.dnd) return off('dnd');

  final dx = other.x - me.x;
  final d = math.sqrt(dx * dx + (other.y - me.y) * (other.y - me.y));
  final pan = spatial ? panFor(dx, radius) : 0.0;

  final myPrivate = me.zoneType == ZoneType.private ? me.zone : null;
  final theirPrivate = other.zoneType == ZoneType.private ? other.zone : null;
  if (myPrivate != null || theirPrivate != null) {
    if (myPrivate != null && myPrivate == theirPrivate) return Hearing(true, 1, spatial ? pan * 0.5 : 0, 'zone');
    return off('outside-zone');
  }

  if (other.zoneType == ZoneType.stage) {
    return Hearing(true, 1, me.zoneType == ZoneType.stage ? pan : 0, 'stage');
  }

  if (me.zoneType == ZoneType.quiet || other.zoneType == ZoneType.quiet) return off('quiet');

  final gain = falloff(d, full, radius);
  final subscribe = gain > 0 || d < radius + (wasSubscribed ? kSubscribeMargin : 0.5);
  return Hearing(subscribe, gain, pan, gain > 0 ? 'near' : 'far');
}

// ---------------------------------------------------------------- SFU permissions

class PolicyPerson {
  final String id;
  final String zone;
  final String map;
  final double x;
  final double y;
  final bool placed;
  const PolicyPerson({required this.id, required this.zone, required this.map, required this.x, required this.y, this.placed = true});
}

const Set<String> kSealedZones = {ZoneType.private, ZoneType.dnd};

/// null allow list = everyone may subscribe.
class Policy {
  final bool allowAll;
  final List<String> allow;
  const Policy.all()
      : allowAll = true,
        allow = const [];
  const Policy.only(this.allow) : allowAll = false;
  String get key => allowAll ? '*' : '[${allow.join(',')}]';
  @override
  bool operator ==(Object other) => other is Policy && other.key == key;
  @override
  int get hashCode => key.hashCode;
}

/// A publisher in a private room (or phone booth) lets only the people in the
/// same zone subscribe: same zone attribute AND last position inside the zone
/// on the same map (av/privacy.ts).
Policy subscriptionPolicy(
  ({String zone, String? zoneType, String map}) me,
  List<PolicyPerson> people,
  bool Function(String zoneId, double x, double y) inZone,
) {
  if (me.zone.isEmpty || me.zoneType == null || !kSealedZones.contains(me.zoneType)) return const Policy.all();
  final allow = people
      .where((p) => p.zone == me.zone && p.map == me.map && p.placed && inZone(me.zone, p.x, p.y))
      .map((p) => p.id)
      .toList()
    ..sort();
  return Policy.only(allow);
}

// ---------------------------------------------------------------- identities / attributes

/// Member vs guest comes from the identity prefix, never from attributes (S7).
({bool guest, int? userPk}) identityInfo(String id) {
  final m = RegExp(r'^u(\d+)$').firstMatch(id);
  if (m != null) return (guest: false, userPk: int.parse(m.group(1)!));
  return (guest: id.startsWith('g'), userPk: null);
}

/// LiveKit deletes attributes set to "", so a cleared zone/oncall/ext simply
/// disappears. Report those keys as "" so a clear is applied.
Map<String, String> peerAttrs(Map<String, String> raw) {
  final a = Map<String, String>.of(raw);
  for (final k in const [AttrKeys.zone, AttrKeys.oncall, AttrKeys.ext]) {
    a.putIfAbsent(k, () => '');
  }
  return a;
}

/// What to tell someone whose meeting the server ended. [reason] is LiveKit's DisconnectReason name.
({String title, String text}) droppedMessage(String? reason) => switch (reason) {
      'duplicateIdentity' => (title: 'You joined on another device', text: 'The meeting moved there, so it ended on this phone.'),
      'participantRemoved' => (title: 'You were removed from the space', text: 'Ask the host if you need to come back in.'),
      'roomDeleted' => (title: 'This space was closed', text: 'The meeting has ended.'),
      _ => (title: 'The meeting was disconnected', text: 'Check your connection and join again.'),
    };
