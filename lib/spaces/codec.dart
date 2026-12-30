// NetPacket <-> bytes on the LiveKit data channel, topic "spaces"
// (voice360-ucx-frontend src/spaces/net/codec.ts). Incoming bytes come from
// other clients, so decode validates every field and drops anything odd.
import 'dart:convert';

import 'package:itp_voice/spaces/recording.dart';

const String kTopic = 'spaces';
const int kMaxPacketBytes = 2048;

/// voice-api (no participant) may send more: {t:"rec"} lists every switched-off and live unit of the space.
const int kServerMaxPacketBytes = 16384;
const int kSayMax = 280;
const int kDmMax = 1000;

const Set<String> kDirs = {'n', 's', 'e', 'w'};
const Set<String> kEmotes = {'wave', 'thumbs', 'heart', 'hand', 'confetti', 'laugh', 'clap'};

double q(double n) => (n * 100).roundToDouble() / 100;

sealed class NetPacket {
  const NetPacket();
  String get t;
  Map<String, Object?> toJson();

  /// Lossy only for movement; everything else must arrive.
  bool get reliable => t != 'mv';
}

class MovePacket extends NetPacket {
  final String m;
  final double x, y;
  final String d;
  final int w;
  final int s;
  const MovePacket(this.m, this.x, this.y, this.d, this.w, this.s);
  @override
  String get t => 'mv';
  @override
  Map<String, Object?> toJson() => {'t': t, 'm': m, 'x': q(x), 'y': q(y), 'd': d, 'w': w, 's': s & 0xffffffff};
}

class StatePacket extends NetPacket {
  final String m;
  final double x, y;
  final String d;
  const StatePacket(this.m, this.x, this.y, this.d);
  @override
  String get t => 'state';
  @override
  Map<String, Object?> toJson() => {'t': t, 'm': m, 'x': q(x), 'y': q(y), 'd': d};
}

class EmotePacket extends NetPacket {
  final String e;
  const EmotePacket(this.e);
  @override
  String get t => 'emote';
  @override
  Map<String, Object?> toJson() => {'t': t, 'e': e};
}

class SayPacket extends NetPacket {
  final String text;
  const SayPacket(this.text);
  @override
  String get t => 'say';
  @override
  Map<String, Object?> toJson() => {'t': t, 'text': _cut(text, kSayMax)};
}

class KnockPacket extends NetPacket {
  final String zone;
  const KnockPacket(this.zone);
  @override
  String get t => 'knock';
  @override
  Map<String, Object?> toJson() => {'t': t, 'zone': zone};
}

class KnockAnswerPacket extends NetPacket {
  final String zone;
  final String to;
  final bool allow;
  const KnockAnswerPacket(this.zone, this.to, this.allow);
  @override
  String get t => 'knock-answer';
  @override
  Map<String, Object?> toJson() => {'t': t, 'zone': zone, 'to': to, 'allow': allow};
}

class DoorPacket extends NetPacket {
  final String zone;
  final bool locked;
  const DoorPacket(this.zone, this.locked);
  @override
  String get t => 'door';
  @override
  Map<String, Object?> toJson() => {'t': t, 'zone': zone, 'locked': locked};
}

class FollowPacket extends NetPacket {
  final String? target;
  const FollowPacket(this.target);
  @override
  String get t => 'follow';
  @override
  Map<String, Object?> toJson() => {'t': t, 'target': target};
}

class InvitePacket extends NetPacket {
  final String to;
  final String mapId;
  final double x, y;
  const InvitePacket(this.to, this.mapId, this.x, this.y);
  @override
  String get t => 'invite';
  @override
  Map<String, Object?> toJson() => {'t': t, 'to': to, 'mapId': mapId, 'x': x, 'y': y};
}

class BellPacket extends NetPacket {
  final String objectId;
  const BellPacket(this.objectId);
  @override
  String get t => 'bell';
  @override
  Map<String, Object?> toJson() => {'t': t, 'objectId': objectId};
}

class DmPacket extends NetPacket {
  final String text;
  const DmPacket(this.text);
  @override
  String get t => 'dm';
  @override
  Map<String, Object?> toJson() => {'t': t, 'text': _cut(text, kDmMax)};
}

class MapPacket extends NetPacket {
  final String m;
  final num v;
  const MapPacket(this.m, this.v);
  @override
  String get t => 'map';
  @override
  Map<String, Object?> toJson() => {'t': t, 'm': m, 'v': v};
}

/// Server-sent (#54174): the space's recording policy and the units recording
/// right now. On every settings change, every change of `live`, and every 30 s.
/// Only voice-api sends it; decode drops it from anyone else.
class RecPacket extends NetPacket {
  final RecordingPolicy s;
  final List<RecUnitKey> live;
  const RecPacket(this.s, this.live);
  @override
  String get t => 'rec';
  @override
  Map<String, Object?> toJson() =>
      {'t': t, 's': {'always': s.always, 'openFloor': s.openFloor, 'off': s.off}, 'live': live};
}

String _cut(String s, int max) => s.length <= max ? s : s.substring(0, max);

List<int> encode(NetPacket p) => utf8.encode(jsonEncode(p.toJson()));

bool _isNum(Object? v) => v is num && v.isFinite;
bool _isStr(Object? v, [int max = 128]) => v is String && v.length <= max;
bool _isCoord(Object? v) => _isNum(v) && (v as num) > -1 && v < 10000;

/// [server] = the packet came from voice-api (no participant): it may be
/// larger and may carry the server-only kinds (`rec`).
NetPacket? decode(List<int> bytes, {bool server = false}) {
  if (bytes.length > (server ? kServerMaxPacketBytes : kMaxPacketBytes)) return null;
  Map<String, dynamic> o;
  try {
    final v = jsonDecode(utf8.decode(bytes));
    if (v is! Map) return null;
    o = v.map((k, val) => MapEntry(k.toString(), val));
  } catch (_) {
    return null;
  }
  switch (o['t']) {
    case 'mv':
      if (!_isStr(o['m'], 64) || !_isCoord(o['x']) || !_isCoord(o['y']) || !kDirs.contains(o['d']) ||
          (o['w'] != 0 && o['w'] != 1) || !_isNum(o['s'])) {
        return null;
      }
      return MovePacket(o['m'] as String, (o['x'] as num).toDouble(), (o['y'] as num).toDouble(), o['d'] as String,
          o['w'] as int, (o['s'] as num).toInt());
    case 'state':
      if (!_isStr(o['m'], 64) || !_isCoord(o['x']) || !_isCoord(o['y']) || !kDirs.contains(o['d'])) return null;
      return StatePacket(o['m'] as String, (o['x'] as num).toDouble(), (o['y'] as num).toDouble(), o['d'] as String);
    case 'emote':
      return kEmotes.contains(o['e']) ? EmotePacket(o['e'] as String) : null;
    case 'say':
      final text = o['text'];
      return text is String && text.trim().isNotEmpty ? SayPacket(_cut(text, kSayMax)) : null;
    case 'knock':
      return _isStr(o['zone']) ? KnockPacket(o['zone'] as String) : null;
    case 'knock-answer':
      return _isStr(o['zone']) && _isStr(o['to']) && o['allow'] is bool
          ? KnockAnswerPacket(o['zone'] as String, o['to'] as String, o['allow'] as bool)
          : null;
    case 'door':
      return _isStr(o['zone']) && o['locked'] is bool ? DoorPacket(o['zone'] as String, o['locked'] as bool) : null;
    case 'follow':
      return o['target'] == null || _isStr(o['target']) ? FollowPacket(o['target'] as String?) : null;
    case 'invite':
      return _isStr(o['to']) && _isStr(o['mapId'], 64) && _isCoord(o['x']) && _isCoord(o['y'])
          ? InvitePacket(o['to'] as String, o['mapId'] as String, (o['x'] as num).toDouble(), (o['y'] as num).toDouble())
          : null;
    case 'bell':
      return _isStr(o['objectId']) ? BellPacket(o['objectId'] as String) : null;
    case 'dm':
      final text = o['text'];
      return text is String && text.trim().isNotEmpty ? DmPacket(_cut(text, kDmMax)) : null;
    case 'map':
      return _isStr(o['m'], 64) && _isNum(o['v']) && (o['v'] as num) >= 0 ? MapPacket(o['m'] as String, o['v'] as num) : null;
    case 'rec':
      if (!server) return null;
      // policy without its own live list (the packet carries live next to it)
      final pol = checkPolicy(o['s']), live = checkUnits(o['live']);
      if (pol == null || live == null) return null;
      return RecPacket(RecordingPolicy(always: pol.always, openFloor: pol.openFloor, off: pol.off), live);
    default:
      return null;
  }
}

/// Sequence comparison that survives wrap-around at 2^32.
bool seqNewer(int a, int b) => ((a - b) & 0xffffffff) < 0x80000000 && a != b;
