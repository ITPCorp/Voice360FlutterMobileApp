// Where a guest or someone from another company lands when the link or invite
// has no lobby zone: next to the person who made it (inside their room when
// they are in one), once that person's first position arrives; the spawn point
// when they are not in the space. Mirrors the web's src/spaces/ui/guestLanding.ts.
import 'package:itp_voice/spaces/schema.dart';

sealed class Landing {
  const Landing();
}

/// Sit inside the inviter's room. [private] = a private room: the phone gets
/// in the way a lobby link to that room would (the web grants a 4 h pass).
class LandInZone extends Landing {
  final String zone;
  final bool private;
  const LandInZone(this.zone, {this.private = false});
  @override
  bool operator ==(Object other) => other is LandInZone && other.zone == zone && other.private == private;
  @override
  int get hashCode => Object.hash(zone, private);
  @override
  String toString() => 'LandInZone($zone, private: $private)';
}

/// Stand next to the inviter in the open (one tile below them, like the web).
class LandNear extends Landing {
  final double x, y;
  const LandNear(this.x, this.y);
  @override
  bool operator ==(Object other) => other is LandNear && other.x == x && other.y == y;
  @override
  int get hashCode => Object.hash(x, y);
  @override
  String toString() => 'LandNear($x, $y)';
}

/// Zone types people meet in. Game rooms, ambient areas, the spawn and
/// portals are just places: stand next to the inviter instead.
const Set<String> _notMeetingRooms = {'game', ZoneType.ambient, ZoneType.spawn, ZoneType.portal};

/// Pure part: what to do given the inviter as the session sees them now.
/// Null = stay where we are (inviter not placed yet, or on another floor).
Landing? landingFor(
  ({String map, double x, double y, String zone})? inviter,
  String myMap,
  String? Function(String zoneId) zoneType,
) {
  if (inviter == null || inviter.map != myMap) return null;
  final t = inviter.zone.isEmpty ? null : zoneType(inviter.zone);
  if (t != null && !_notMeetingRooms.contains(t)) {
    return LandInZone(inviter.zone, private: t == ZoneType.private);
  }
  return LandNear(inviter.x, inviter.y + 1);
}

/// Land next to the inviter only when the join has no lobby zone, came from a
/// guest link or shared space, and names somebody other than us.
bool shouldLandNearInviter({required bool guest, String? lobbyZone, String? inviter, required String myId}) =>
    guest && (lobbyZone == null || lobbyZone.isEmpty) && inviter != null && inviter.isNotEmpty && inviter != myId;

/// How long to wait for the inviter's first position packet.
const Duration kLandingWait = Duration(seconds: 5);
