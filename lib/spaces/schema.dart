// Voice360 Spaces contract, Dart side. Mirrors voice360-ucx-frontend
// src/spaces/schema.ts (owned by the parent chat). Only the parts the phone
// needs: the map (zones, floor, objects for the read-only map), REST shapes,
// participant attributes. Parsing is lenient so a newer map still loads.
import 'package:itp_voice/spaces/recording.dart';

export 'package:itp_voice/spaces/recording.dart' show RecordingPolicy, RecUnitKey;

const int kTileSize = 32;

double _d(Object? v, [double or = 0]) => v is num ? v.toDouble() : or;
int _i(Object? v, [int or = 0]) => v is num ? v.toInt() : or;
String _s(Object? v, [String or = '']) => v is String ? v : or;
Map<String, dynamic> _m(Object? v) =>
    v is Map ? v.map((k, val) => MapEntry(k.toString(), val)) : <String, dynamic>{};
List<dynamic> _l(Object? v) => v is List ? v : const [];

/// Zone types from schema.ts ZoneType.
class ZoneType {
  static const private = 'private';
  static const stage = 'stage';
  static const quiet = 'quiet';
  static const portal = 'portal';
  static const desk = 'desk';
  static const spawn = 'spawn';
  static const embed = 'embed';
  static const wallboard = 'wallboard';
  static const ambient = 'ambient';
  static const lobby = 'lobby';
  static const dnd = 'dnd';
}

class ZoneRect {
  final double x, y, w, h;
  const ZoneRect(this.x, this.y, this.w, this.h);
  factory ZoneRect.fromJson(Map<String, dynamic> j) =>
      ZoneRect(_d(j['x']), _d(j['y']), _d(j['w']), _d(j['h']));
}

class Zone {
  final String id;
  final String type;
  final String name;
  final ZoneRect? rect;
  final List<int>? tiles;
  final String? color;
  final int? capacity;
  final bool locked;
  final List<int> allowUserPks;
  final String? enterMessage;

  const Zone({
    required this.id,
    required this.type,
    required this.name,
    this.rect,
    this.tiles,
    this.color,
    this.capacity,
    this.locked = false,
    this.allowUserPks = const [],
    this.enterMessage,
  });

  factory Zone.fromJson(Map<String, dynamic> j) => Zone(
        id: _s(j['id']),
        type: _s(j['type']),
        name: _s(j['name'], _s(j['id'])),
        rect: j['rect'] is Map ? ZoneRect.fromJson(_m(j['rect'])) : null,
        tiles: j['tiles'] is List ? _l(j['tiles']).whereType<num>().map((n) => n.toInt()).toList() : null,
        color: j['color'] as String?,
        capacity: j['capacity'] is num ? (j['capacity'] as num).toInt() : null,
        locked: j['locked'] == true,
        allowUserPks: _l(j['allowUserPks']).whereType<num>().map((n) => n.toInt()).toList(),
        enterMessage: j['enterMessage'] as String?,
      );

  /// Rooms a person can sit in: the zone types that make sense as "a room".
  bool get isRoom =>
      type == ZoneType.private || type == ZoneType.stage || type == ZoneType.lobby ||
      type == ZoneType.quiet || type == ZoneType.desk;
}

class MapSettings {
  final double proximityRadius;
  final double fullVolumeRadius;
  final bool spatialPan;
  const MapSettings({this.proximityRadius = 6, this.fullVolumeRadius = 3, this.spatialPan = true});
  factory MapSettings.fromJson(Map<String, dynamic> j) => MapSettings(
        proximityRadius: _d(j['proximityRadius'], 6),
        fullVolumeRadius: _d(j['fullVolumeRadius'], 3),
        spatialPan: j['spatialPan'] != false,
      );
}

class FloorTileRef {
  final String set;
  final int variant;
  final String? tint;
  const FloorTileRef(this.set, this.variant, this.tint);
  factory FloorTileRef.fromJson(Map<String, dynamic> j) =>
      FloorTileRef(_s(j['set']), _i(j['variant']), j['tint'] as String?);
}

class WallSegment {
  final double x1, y1, x2, y2;
  final String style;
  final String? color;
  final bool window;
  const WallSegment(this.x1, this.y1, this.x2, this.y2, this.style, this.color, this.window);
  factory WallSegment.fromJson(Map<String, dynamic> j) => WallSegment(
      _d(j['x1']), _d(j['y1']), _d(j['x2']), _d(j['y2']), _s(j['style']), j['color'] as String?, j['window'] == true);
}

class MapObject {
  final String id;
  final String kind;
  final double x, y;
  final int rotation;
  final double scale;
  final bool flipX;
  final String? layer;
  final String? label;
  final bool? collides;
  final Map<String, dynamic> props;
  const MapObject({
    required this.id,
    required this.kind,
    required this.x,
    required this.y,
    this.rotation = 0,
    this.scale = 1,
    this.flipX = false,
    this.layer,
    this.label,
    this.collides,
    this.props = const {},
  });
  factory MapObject.fromJson(Map<String, dynamic> j) => MapObject(
        id: _s(j['id']),
        kind: _s(j['kind']),
        x: _d(j['x']),
        y: _d(j['y']),
        rotation: _i(j['rotation']),
        scale: _d(j['scale'], 1),
        flipX: j['flipX'] == true,
        layer: j['layer'] as String?,
        label: j['label'] as String?,
        collides: j['collides'] is bool ? j['collides'] as bool : null,
        props: _m(j['props']),
      );
}

class SpaceMap {
  final String id;
  final String name;
  final int width;
  final int height;
  final List<int> floor;
  final List<FloorTileRef> floorPalette;
  final List<WallSegment> walls;
  final List<MapObject> objects;
  final List<Zone> zones;
  final ({double x, double y}) spawn;
  final MapSettings settings;

  const SpaceMap({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    this.floor = const [],
    this.floorPalette = const [],
    this.walls = const [],
    this.objects = const [],
    this.zones = const [],
    this.spawn = (x: 0, y: 0),
    this.settings = const MapSettings(),
  });

  factory SpaceMap.fromJson(Map<String, dynamic> j) {
    final sp = _m(j['spawn']);
    return SpaceMap(
      id: _s(j['id'], 'main'),
      name: _s(j['name']),
      width: _i(j['width'], 1),
      height: _i(j['height'], 1),
      floor: _l(j['floor']).map((e) => e is num ? e.toInt() : 0).toList(),
      floorPalette: _l(j['floorPalette']).map((e) => FloorTileRef.fromJson(_m(e))).toList(),
      walls: _l(j['walls']).map((e) => WallSegment.fromJson(_m(e))).toList(),
      objects: _l(j['objects']).map((e) => MapObject.fromJson(_m(e))).toList(),
      zones: _l(j['zones']).map((e) => Zone.fromJson(_m(e))).toList(),
      spawn: (x: _d(sp['x']), y: _d(sp['y'])),
      settings: MapSettings.fromJson(_m(j['settings'])),
    );
  }
}

// ---------------------------------------------------------------- REST

class SpaceBranding {
  final String? logoAssetId;
  final String? accent;
  final String? loadingText;
  const SpaceBranding({this.logoAssetId, this.accent, this.loadingText});
  factory SpaceBranding.fromJson(Map<String, dynamic> j) => SpaceBranding(
      logoAssetId: j['logoAssetId'] as String?, accent: j['accent'] as String?, loadingText: j['loadingText'] as String?);
}

class SpaceSummary {
  final int pk;
  final String name;
  final String homeMapId;
  final List<({String id, String name})> maps;
  final SpaceBranding branding;
  final bool canEdit;
  final int online;

  const SpaceSummary({
    required this.pk,
    required this.name,
    required this.homeMapId,
    this.maps = const [],
    this.branding = const SpaceBranding(),
    this.canEdit = false,
    this.online = 0,
  });

  factory SpaceSummary.fromJson(Map<String, dynamic> j) => SpaceSummary(
        pk: _i(j['pk']),
        name: _s(j['name']),
        homeMapId: _s(j['homeMapId'], 'main'),
        maps: _l(j['maps']).map((e) {
          final m = _m(e);
          return (id: _s(m['id']), name: _s(m['name']));
        }).toList(),
        branding: SpaceBranding.fromJson(_m(j['branding'])),
        canEdit: j['canEdit'] == true,
        online: _i(j['online']),
      );

  SpaceSummary withOnline(int n) =>
      SpaceSummary(pk: pk, name: name, homeMapId: homeMapId, maps: maps, branding: branding, canEdit: canEdit, online: n);
}

class Presence {
  final String identity;
  final String name;
  final int? userPk;
  final bool guest;
  final int joinedAt;

  /// Requested from the backend (contract-requests.md): the map and zone the
  /// person sits in. Null until voice-api sends them.
  final String? map;
  final String? zone;
  const Presence(
      {required this.identity, required this.name, this.userPk, this.guest = false, this.joinedAt = 0, this.map, this.zone});
  factory Presence.fromJson(Map<String, dynamic> j) => Presence(
        identity: _s(j['identity']),
        name: _s(j['name'], _s(j['identity'])),
        userPk: j['userPk'] is num ? (j['userPk'] as num).toInt() : null,
        guest: j['guest'] == true,
        joinedAt: _i(j['joinedAt']),
        map: j['map'] as String?,
        zone: j['zone'] as String?,
      );
}

class JoinGrant {
  final String livekitUrl;
  final String token;
  final String identity;
  final String room;
  final int? userPk;
  final String name;
  final String? extension;
  final Map<String, dynamic> look;
  final bool guest;

  // Guest joins only (GuestJoin / ExternalJoin): the space and the lobby zone.
  final SpaceSummary? space;
  final String? lobbyZone;

  /// Who made the guest link or sent the invite (`inviter.identity`, e.g. u42).
  /// A join with no lobby zone lands next to them (landing.dart).
  final String? inviterIdentity;

  /// Someone from another company (shared space or a signed-in guest-link join).
  /// [company] is their own company; [hostCompany] the space's.
  final bool external;
  final String? company;
  final String? hostCompany;

  /// settings.recording (#54174): the space's recording policy plus the units
  /// recording right now. null = this voice-api has no recording (older build)
  /// or sent something malformed: no badge, no signs.
  final RecordingPolicy? recording;

  const JoinGrant({
    required this.livekitUrl,
    required this.token,
    required this.identity,
    required this.room,
    required this.name,
    this.userPk,
    this.extension,
    this.look = const {'style': 'chip'},
    this.guest = false,
    this.space,
    this.lobbyZone,
    this.inviterIdentity,
    this.external = false,
    this.company,
    this.hostCompany,
    this.recording,
  });

  /// "Name" out of "Name · Company" (voice-api names externals that way).
  String get personName {
    final c = company;
    if (c != null && c.isNotEmpty && name.endsWith(' · $c')) return name.substring(0, name.length - c.length - 3);
    return name;
  }

  factory JoinGrant.fromJson(Map<String, dynamic> j) {
    final me = _m(j['me']);
    final look = _m(me['look']);
    return JoinGrant(
      livekitUrl: _s(j['livekitUrl']),
      token: _s(j['token']),
      identity: _s(j['identity']),
      room: _s(j['room']),
      userPk: me['userPk'] is num ? (me['userPk'] as num).toInt() : null,
      name: _s(me['name'], _s(j['identity'])),
      extension: me['extension'] as String?,
      look: look.isEmpty ? const {'style': 'chip'} : look,
      guest: me['guest'] == true || _s(j['identity']).startsWith('g') || _s(j['identity']).startsWith('ext:'),
      space: j['space'] is Map ? SpaceSummary.fromJson(_m(j['space'])) : null,
      lobbyZone: j['lobbyZone'] as String?,
      inviterIdentity: _sn(_m(j['inviter'])['identity']),
      external: me['external'] == true || _s(j['identity']).startsWith('ext:') || _sn(me['company']) != null,
      company: _sn(me['company']),
      hostCompany: _sn(_m(j['host'])['company']),
      recording: checkPolicy(_m(j['settings'])['recording']),
    );
  }
}

String? _sn(Object? v) => v is String && v.isNotEmpty ? v : null;

/// A space another company shared with this user (GET /spaces/shared).
class SharedSpace {
  final String id; // membership id
  final String status; // pending | accepted
  final String invitedAt;
  final String? acceptedAt;
  final String company; // host company
  final int spacePk;
  final String spaceName;
  final SpaceBranding branding;
  final int online;

  const SharedSpace({
    required this.id,
    required this.status,
    required this.company,
    required this.spacePk,
    required this.spaceName,
    this.invitedAt = '',
    this.acceptedAt,
    this.branding = const SpaceBranding(),
    this.online = 0,
  });

  bool get pending => status == 'pending';
  bool get accepted => status == 'accepted';

  factory SharedSpace.fromJson(Map<String, dynamic> j) {
    final sp = _m(j['space']);
    return SharedSpace(
      id: _s(j['id']),
      status: _s(j['status'], 'pending'),
      invitedAt: _s(j['invitedAt']),
      acceptedAt: _sn(j['acceptedAt']),
      company: _s(j['company']),
      spacePk: _i(sp['pk']),
      spaceName: _s(sp['name'], 'Space'),
      branding: SpaceBranding.fromJson(_m(sp['branding'])),
      online: _i(sp['online']),
    );
  }

  /// The list as voice-api sends it. Drops rows without an id and anything
  /// that is not pending or accepted (declined/revoked never reach the
  /// invitee, but a newer server might send them). Pending first.
  static List<SharedSpace> parseList(Object? r) {
    final out = <SharedSpace>[
      for (final e in _l(r))
        if (e is Map) SharedSpace.fromJson(_m(e)),
    ].where((s) => s.id.isNotEmpty && (s.pending || s.accepted)).toList();
    out.sort((a, b) {
      if (a.pending != b.pending) return a.pending ? -1 : 1;
      final c = a.company.toLowerCase().compareTo(b.company.toLowerCase());
      return c != 0 ? c : a.spaceName.toLowerCase().compareTo(b.spaceName.toLowerCase());
    });
    return out;
  }

  SharedSpace copyWith({String? status, int? online}) => SharedSpace(
        id: id,
        status: status ?? this.status,
        invitedAt: invitedAt,
        acceptedAt: acceptedAt,
        company: company,
        spacePk: spacePk,
        spaceName: spaceName,
        branding: branding,
        online: online ?? this.online,
      );
}

class GuestLinkInfo {
  final String spaceName;
  final SpaceBranding branding;
  final String? lobbyZone;
  final String? expiresAt;
  const GuestLinkInfo({required this.spaceName, this.branding = const SpaceBranding(), this.lobbyZone, this.expiresAt});
  factory GuestLinkInfo.fromJson(Map<String, dynamic> j) {
    final sp = _m(j['space']);
    return GuestLinkInfo(
      spaceName: _s(sp['name'], 'Voice360 Spaces'),
      branding: SpaceBranding.fromJson(_m(sp['branding'])),
      lobbyZone: j['lobbyZone'] as String?,
      expiresAt: j['expiresAt'] as String?,
    );
  }
}

/// LiveKit participant attributes (ParticipantAttrs in schema.ts).
class AttrKeys {
  static const name = 'name';
  static const look = 'look';
  static const map = 'map';
  static const zone = 'zone';
  static const status = 'status';
  static const oncall = 'oncall';
  static const ext = 'ext';
  static const userPk = 'userPk';
  static const guest = 'guest';
}
