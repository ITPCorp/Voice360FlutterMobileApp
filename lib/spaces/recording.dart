// Meeting recording, client side (#54174). Straight port of the web's
// voice360-ucx-frontend src/spaces/engine/recording.ts, docs/SPACES.md
// "Recording and transcripts". Pure: which unit someone stands in, whether it
// records, and what the REC badge and signs show. voice-api's recorder decides
// what is really captured, so the server's `live` list always wins over what we
// work out here. test/spaces/recording_test.dart repeats the web's vitest cases.
//
// Unit = one private zone of one map ("<mapId>:<zoneId>"), or that map's open
// floor ("<mapId>:"). Stage and quiet zones and no zone at all are the open
// floor. DND zones (phone booths) never record.
//
// No imports on purpose: schema.dart imports this file for JoinGrant.

/// "<mapId>:<zoneId>" for a private zone, "<mapId>:" (empty zone) for the map's open floor.
typedef RecUnitKey = String;

/// none = nothing here records. armed = this unit records once 2 people are in
/// it. live = recording right now.
enum RecState { none, armed, live }

/// What every client needs to draw REC signs and the badge (schema.ts RecordingPolicy).
class RecordingPolicy {
  /// "Always record" for the space. false = nothing records anywhere.
  final bool always;

  /// The open floor of each map records too.
  final bool openFloor;

  /// Units an admin switched off; the open floor of a map is "<mapId>:".
  final List<RecUnitKey> off;

  /// Units recording right now. JoinGrant only; the {t:"rec"} packet carries it next to the policy.
  final List<RecUnitKey>? live;

  const RecordingPolicy({required this.always, required this.openFloor, this.off = const [], this.live});

  Map<String, Object?> toJson() =>
      {'always': always, 'openFloor': openFloor, 'off': off, if (live != null) 'live': live};

  @override
  bool operator ==(Object other) =>
      other is RecordingPolicy &&
      other.always == always &&
      other.openFloor == openFloor &&
      _sameList(other.off, off) &&
      _sameList(other.live, live);

  @override
  int get hashCode => Object.hash(always, openFloor, Object.hashAll(off), live == null ? null : Object.hashAll(live!));

  @override
  String toString() => 'RecordingPolicy(${toJson()})';
}

bool _sameList(List<String>? a, List<String>? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

const String kOpenFloor = '';
RecUnitKey unitKey(String mapId, String zoneId) => '$mapId:$zoneId';

/// Split "<map>:<zone>"; the map id is everything before the first colon.
({String mapId, String zoneId})? parseUnit(RecUnitKey key) {
  final i = key.indexOf(':');
  if (i <= 0) return null;
  return (mapId: key.substring(0, i), zoneId: key.substring(i + 1));
}

/// The unit someone is in, from their map and audio zone (the zone the phone
/// publishes as its `zone` attribute, which the recorder reads). Private zone =
/// its own unit. DND zones never record. Anything else is the map's open floor.
RecUnitKey? unitOf(String mapId, String? zoneId, String? zoneType) {
  if (mapId.isEmpty) return null;
  if (zoneType == 'dnd') return null;
  if (zoneType == 'private' && zoneId != null) return unitKey(mapId, zoneId);
  return unitKey(mapId, kOpenFloor);
}

/// Does this unit record (with 2+ people in it) under the space's policy?
bool unitRecords(RecordingPolicy? policy, RecUnitKey? key) {
  if (policy == null || !policy.always || key == null) return false;
  if (policy.off.contains(key)) return false;
  if (key.endsWith(':')) return policy.openFloor;
  return true;
}

RecState recState(RecordingPolicy? policy, Iterable<RecUnitKey> live, RecUnitKey? key) {
  if (key == null) return RecState.none;
  // The recorder says it is capturing: show it even if our copy of the policy is behind.
  if (live.contains(key)) return RecState.live;
  return unitRecords(policy, key) ? RecState.armed : RecState.none;
}

/// What the REC badge shows for me, standing on [mapId] in audio zone [zoneId] of type [zoneType].
RecState badgeState(
        RecordingPolicy? policy, Iterable<RecUnitKey> live, String mapId, String? zoneId, String? zoneType) =>
    recState(policy, live, unitOf(mapId, zoneId, zoneType));

/// REC signs for one map: private zone id -> armed or live. Zones that don't record are left out.
Map<String, RecState> signsFor(
    RecordingPolicy? policy, Iterable<RecUnitKey> live, String mapId, Iterable<({String id, String type})> zones) {
  final out = <String, RecState>{};
  for (final z in zones) {
    if (z.type != 'private') continue;
    final s = recState(policy, live, unitKey(mapId, z.id));
    if (s != RecState.none) out[z.id] = s;
  }
  return out;
}

/// "<map>:<zone>", map id without a colon, zone id may be empty (open floor). No whitespace.
final RegExp _unitRe = RegExp(r'^[^:\s]{1,64}:\S{0,64}$');
const int kUnitsMax = 500;

/// A list of unit keys from the wire, or null when anything in it is off.
List<RecUnitKey>? checkUnits(Object? v) {
  if (v is! List || v.length > kUnitsMax) return null;
  final out = <RecUnitKey>[];
  for (final k in v) {
    if (k is! String || !_unitRe.hasMatch(k)) return null;
    out.add(k);
  }
  return out;
}

/// RecordingPolicy from the wire (JoinGrant or {t:"rec"}), or null when it is malformed. `live` is optional.
RecordingPolicy? checkPolicy(Object? v) {
  if (v is! Map) return null;
  final always = v['always'], openFloor = v['openFloor'];
  if (always is! bool || openFloor is! bool) return null;
  final off = checkUnits(v['off']);
  if (off == null) return null;
  List<RecUnitKey>? live;
  if (v.containsKey('live') && v['live'] != null) {
    live = checkUnits(v['live']);
    if (live == null) return null;
  }
  return RecordingPolicy(always: always, openFloor: openFloor, off: off, live: live);
}
