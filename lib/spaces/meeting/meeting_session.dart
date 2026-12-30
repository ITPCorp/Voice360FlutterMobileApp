// A phone in a Voice360 Space. The phone does not walk: it sits its avatar on
// a seat inside one zone (the room a staff member tapped, or the guest link's
// lobby) and then behaves exactly like a web client standing there:
//
//  * publishes a `state` packet on join, every 5 s and to each newcomer, plus
//    the same participant attributes as the web (name, look, map, zone,
//    status, oncall, ext/userPk for members);
//  * runs the web's hearing rules 5x a second (rules.dart hearing()) to decide
//    which tracks to subscribe to and how loud;
//  * tells the SFU who may subscribe to it while it sits in a private room or
//    phone booth (setTrackSubscriptionPermissions, rules.dart subscriptionPolicy);
//  * sends and receives the same NetPackets (emote, say, dm, knock, door,
//    invite, bell), and accepts `map` and `rec` only from the server;
//  * works out the REC badge (recording.dart) from the JoinGrant's recording
//    policy, every {t:"rec"} packet and the zone it sits in (#54174).
//
// The OS-level call (CallKit / Telecom) lives in meeting_call.dart; this class
// only reports what the OS asked for (hold, mute, leave).
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:get/get.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:itp_voice/spaces/codec.dart';
import 'package:itp_voice/spaces/landing.dart';
import 'package:itp_voice/spaces/placement.dart';
import 'package:itp_voice/spaces/recording.dart';
import 'package:itp_voice/spaces/rules.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';

void _log(String m) {
  // ignore: avoid_print
  print('[Spaces] $m');
}

const _tickMs = 200;
const _stateEvery = Duration(seconds: 5);
const _attrMinMs = 300;
const _maxVideos = 9;

class Peer {
  final String id;
  String name;
  final bool guest;
  final int? userPk;
  Map<String, dynamic> look = const {};
  String status = 'available';
  bool onCall = false;
  String map = '';
  String zone = '';
  String ext = '';
  double x = 0, y = 0;
  bool placed = false;
  Hearing? hear;
  double gain = 0;
  DateTime? handUntil;
  Peer(this.id, this.name, {required this.guest, this.userPk});
}

/// One video/audio tile in the meeting grid.
class MeetingTile {
  final String id;
  final String name;
  final bool guest;
  final lk.VideoTrack? camera;
  final lk.VideoTrack? screen;
  final bool micOn;
  final bool speaking;
  final bool handRaised;
  final bool onCall;
  final bool isMe;
  const MeetingTile({
    required this.id,
    required this.name,
    this.guest = false,
    this.camera,
    this.screen,
    this.micOn = false,
    this.speaking = false,
    this.handRaised = false,
    this.onCall = false,
    this.isMe = false,
  });
}

sealed class MeetingEvent {
  const MeetingEvent();
}

class ChatEvent extends MeetingEvent {
  final String from;
  final String name;
  final String text;
  final bool dm;
  final bool mine;
  final DateTime at;
  ChatEvent(this.from, this.name, this.text, {this.dm = false, this.mine = false}) : at = DateTime.now();
}

class ReactionEvent extends MeetingEvent {
  final String from;
  final String name;
  final String emote;
  const ReactionEvent(this.from, this.name, this.emote);
}

class KnockEvent extends MeetingEvent {
  final String from;
  final String name;
  final Zone zone;
  const KnockEvent(this.from, this.name, this.zone);
}

class InviteEvent extends MeetingEvent {
  final String from;
  final String name;
  final String mapId;
  final double x, y;
  const InviteEvent(this.from, this.name, this.mapId, this.x, this.y);
}

class BellEvent extends MeetingEvent {
  final String from;
  final String name;
  final String objectId;
  const BellEvent(this.from, this.name, this.objectId);
}

class PeerJoinedEvent extends MeetingEvent {
  final String id;
  final String name;
  final bool guest;
  const PeerJoinedEvent(this.id, this.name, this.guest);
}

class NoticeEvent extends MeetingEvent {
  final String text;
  const NoticeEvent(this.text);
}

enum MeetingStatus { connecting, connected, reconnecting, disconnected }

class MeetingSession {
  MeetingSession({
    required this.grant,
    required this.spacePk,
    required this.spaceName,
    required SpaceMap map,
    required this.library,
    this.targetZoneId,
    this.guestToken,
    this.knownNames = const {},
  })  : _map = map,
        _zones = ZoneIndex(map),
        _recPolicy = grant.recording,
        _recLive = {...?grant.recording?.live};

  final JoinGrant grant;
  final int spacePk;
  final String spaceName;
  final Library library;
  final String? targetZoneId;

  /// Guests read maps with their own bearer.
  final String? guestToken;

  /// Names as voice-api issued them at join (presence route), trusted over
  /// later attribute edits (security note S7).
  final Map<String, String> knownNames;

  SpaceMap _map;
  ZoneIndex _zones;
  SpaceMap get map => _map;

  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _listener;
  final Map<String, Peer> peers = {};

  // Me
  double _x = 0, _y = 0;
  String _dir = 's';
  Zone? _audioZone;
  Zone? _room0; // the zone we sat down in (any type), for the title
  final Map<String, bool> _locked = {};

  // UI state
  final status = MeetingStatus.connecting.obs;
  final tiles = <MeetingTile>[].obs;
  final micOn = true.obs;
  final camOn = false.obs;
  final frontCamera = true.obs;
  final held = false.obs; // on hold for a phone call
  final handUp = false.obs;
  final roomName = ''.obs;
  final roomLocked = false.obs;
  final error = RxnString();

  /// The REC badge for where I sit (#54174). Consent UI: the app shows it
  /// whenever this is not none, with no way to hide it (rec_badge.dart).
  final recBadge = RecState.none.obs;

  /// Bumped on every recording update, for screens that draw REC signs.
  final recTick = 0.obs;
  final events = StreamController<MeetingEvent>.broadcast();

  /// The server ended this session while we were in it (joined on another device,
  /// removed, space deleted, network gone for good). MeetingManager hangs up.
  void Function(lk.DisconnectReason? reason)? onDropped;
  final chat = <ChatEvent>[].obs;
  final dmUnread = 0.obs;

  bool _wantMic = true;
  bool _wantCam = false;
  bool _background = false;
  bool _onCall = false;
  Timer? _tick;
  Timer? _stateTimer;
  Timer? _attrTimer;
  DateTime _attrLast = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<String, String> _attrs = {};
  String _policyApplied = '*';
  bool _closed = false;

  String get myId => grant.identity;
  bool get isGuest => grant.guest;
  Zone? get audioZone => _audioZone;
  Zone? get seatedZone => _room0;
  lk.Room? get room => _room;
  ({double x, double y}) get position => (x: _x, y: _y);

  // ---------------------------------------------------------------- lifecycle

  Future<void> connect({required bool mic, required bool cam, bool frontCam = true}) async {
    _wantMic = mic;
    _wantCam = cam;
    micOn.value = mic;
    camOn.value = cam;
    frontCamera.value = frontCam;
    _placeIn(targetZoneId);

    final room = lk.Room(
      roomOptions: lk.RoomOptions(
        adaptiveStream: true,
        dynacast: true,
        defaultCameraCaptureOptions: lk.CameraCaptureOptions(
          cameraPosition: frontCam ? lk.CameraPosition.front : lk.CameraPosition.back,
          params: lk.VideoParametersPresets.h360_169,
        ),
        defaultAudioCaptureOptions: const lk.AudioCaptureOptions(
          echoCancellation: true,
          noiseSuppression: true,
          autoGainControl: true,
        ),
      ),
    );
    _room = room;
    final l = room.createListener();
    _listener = l;
    l
      ..on<lk.DataReceivedEvent>(_onData)
      ..on<lk.ParticipantConnectedEvent>((e) => _onPeer(e.participant))
      ..on<lk.ParticipantDisconnectedEvent>((e) => _dropPeer(e.participant.identity))
      ..on<lk.ParticipantAttributesChanged>((e) {
        final p = e.participant;
        if (p is lk.RemoteParticipant) _onPeer(p);
      })
      ..on<lk.TrackSubscribedEvent>((_) => _tickSoon())
      ..on<lk.TrackUnsubscribedEvent>((_) => _tickSoon())
      ..on<lk.TrackMutedEvent>((_) => _tickSoon())
      ..on<lk.TrackUnmutedEvent>((_) => _tickSoon())
      ..on<lk.LocalTrackPublishedEvent>((_) => _tickSoon())
      ..on<lk.ActiveSpeakersChangedEvent>((_) => _tickSoon())
      ..on<lk.RoomReconnectingEvent>((_) => status.value = MeetingStatus.reconnecting)
      ..on<lk.RoomReconnectedEvent>((_) {
        status.value = MeetingStatus.connected;
        _policyApplied = '';
        _publishAttrs(force: true);
        _sendState();
      })
      ..on<lk.RoomDisconnectedEvent>((e) {
        if (_closed) return;
        _log('disconnected: ${e.reason}');
        // while still joining, connect() throws and join() cleans up
        final wasIn = status.value == MeetingStatus.connected || status.value == MeetingStatus.reconnecting;
        status.value = MeetingStatus.disconnected;
        if (wasIn) onDropped?.call(e.reason);
      });

    status.value = MeetingStatus.connecting;
    await room.connect(grant.livekitUrl, grant.token,
        connectOptions: const lk.ConnectOptions(autoSubscribe: false));
    status.value = MeetingStatus.connected;
    for (final p in room.remoteParticipants.values) {
      _onPeer(p);
    }
    _publishAttrs(force: true);
    _sendState();
    await _applyMic();
    if (cam) await setCam(true);
    _tick = Timer.periodic(const Duration(milliseconds: _tickMs), (_) => _doTick());
    _stateTimer = Timer.periodic(_stateEvery, (_) => _sendState());
    _doTick();
    // The seat was picked before anyone's position arrived: once the state
    // packets are in, move if somebody already sits there.
    Timer(const Duration(milliseconds: 1500), _resettle);
    final inviter = grant.inviterIdentity;
    if (shouldLandNearInviter(guest: isGuest, lobbyZone: targetZoneId, inviter: inviter, myId: myId)) {
      unawaited(_landNearInviter(inviter!));
    }
  }

  /// What the landing rule did (null = stayed at the spawn). For the debug panel and tests.
  Landing? landing;
  ({double x, double y})? _anchor; // where we stood after landing in the open

  /// A guest link or shared space with no lobby zone: wait up to 5 s for the
  /// inviter's first position, then sit in their room or stand next to them
  /// (landing.dart, same rule as the web's guestLanding.ts).
  Future<void> _landNearInviter(String inviter) async {
    final t0 = DateTime.now();
    while (!_closed && DateTime.now().difference(t0) < kLandingWait) {
      final p = peers[inviter];
      if (p != null && p.placed) {
        final l = landingFor((map: p.map, x: p.x, y: p.y, zone: p.zone), _map.id, (id) => _zones.byId[id]?.type);
        _log('landing near $inviter: $l');
        landing = l;
        switch (l) {
          case LandInZone(:final zone):
            moveToZone(zone);
          case LandNear(:final x, :final y):
            _standNear(x, y);
          case null:
            break;
        }
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    _log('inviter $inviter not here, staying at the spawn');
  }

  @visibleForTesting
  Future<void> landNearInviterNow() => _landNearInviter(grant.inviterIdentity!);

  void _standNear(double x, double y) {
    final others = [for (final p in peers.values) if (p.placed && p.map == _map.id) (x: p.x, y: p.y)];
    final spot = _spotNear(x.floor(), y.floor(), others);
    _anchor = (x: x, y: y);
    _x = spot.x;
    _y = spot.y;
    _dir = 'n';
    _room0 = null;
    _policyApplied = '';
    _updateZone();
    _doTick();
  }

  void _resettle() {
    if (_closed) return;
    final taken = peers.values.any((p) =>
        p.placed && p.map == _map.id && math.sqrt((p.x - _x) * (p.x - _x) + (p.y - _y) * (p.y - _y)) < 0.6);
    if (!taken) return;
    _log('seat taken, moving');
    final a = _anchor;
    if (_room0 == null && a != null) {
      _standNear(a.x, a.y);
      return;
    }
    _placeIn(_room0?.id ?? targetZoneId);
    _policyApplied = '';
    _publishAttrs();
    _sendState();
    _doTick();
  }

  Future<void> leave() async {
    if (_closed) return;
    _closed = true;
    _tick?.cancel();
    _stateTimer?.cancel();
    _attrTimer?.cancel();
    _tickTimer?.cancel();
    try {
      await _listener?.dispose();
    } catch (_) {}
    try {
      await _room?.disconnect();
    } catch (_) {}
    try {
      await _room?.dispose();
    } catch (_) {}
    status.value = MeetingStatus.disconnected;
    await events.close();
  }

  // ---------------------------------------------------------------- placement

  /// Sit down inside zone [zoneId] (or near the spawn point) away from others.
  void _placeIn(String? zoneId) {
    final others = [for (final p in peers.values) if (p.placed && p.map == _map.id) (x: p.x, y: p.y)];
    ({double x, double y, String d})? spot;
    if (zoneId != null && zoneId.isNotEmpty) spot = spotInZone(_map, zoneId, library, others: others);
    spot ??= _spotNear(_map.spawn.x.floor(), _map.spawn.y.floor(), others);
    _x = spot.x;
    _y = spot.y;
    _dir = spot.d;
    _room0 = zoneId == null ? null : _zones.byId[zoneId];
    _updateZone(publish: false);
  }

  /// The nearest free floor tile to (sx, sy), away from others.
  ({double x, double y, String d}) _spotNear(int sx, int sy, List<({double x, double y})> others) {
    final blocked = blockedTiles(_map, library);
    for (var r = 0; r < 12; r++) {
      for (var dy = -r; dy <= r; dy++) {
        for (var dx = -r; dx <= r; dx++) {
          if (math.max(dx.abs(), dy.abs()) != r) continue;
          final x = sx + dx, y = sy + dy;
          if (x < 0 || y < 0 || x >= _map.width || y >= _map.height) continue;
          if (blocked[y * _map.width + x]) continue;
          final cx = x + 0.5, cy = y + 0.5;
          if (others.every((o) => (o.x - cx).abs() + (o.y - cy).abs() > 0.9)) return (x: cx, y: cy, d: 's');
        }
      }
    }
    return (x: sx + 0.5, y: sy + 0.5, d: 's');
  }

  void _updateZone({bool publish = true}) {
    _audioZone = _zones.audioZone(_x, _y);
    final named = _room0 ?? _audioZone ?? _zones.first(_x, _y, ZoneType.lobby);
    roomName.value = named?.name ?? _map.name;
    _refreshLock();
    _refreshRec();
    if (publish) {
      _publishAttrs();
      _sendState();
    }
  }

  // ---------------------------------------------------------------- recording (#54174)

  RecordingPolicy? _recPolicy;
  Set<RecUnitKey> _recLive;

  RecordingPolicy? get recordingPolicy => _recPolicy;
  Set<RecUnitKey> get recordingLive => Set.unmodifiable(_recLive);

  /// The unit I am in ("<map>:<zone>", "<map>:" = open floor, null = a phone booth).
  RecUnitKey? get recUnit => unitOf(_map.id, _audioZone?.id, _audioZone?.type);

  /// Policy from voice-api: the JoinGrant on join, then every {t:"rec"} packet.
  /// [live] replaces the units recording right now; absent keeps the policy's.
  void setRecording(RecordingPolicy? policy, [List<RecUnitKey>? live]) {
    _recPolicy = policy == null ? null : RecordingPolicy(always: policy.always, openFloor: policy.openFloor, off: [...policy.off]);
    _recLive = policy == null ? <RecUnitKey>{} : {...?(live ?? policy.live)};
    recTick.value++;
    _refreshRec();
  }

  void _refreshRec() {
    final z = _audioZone;
    recBadge.value = badgeState(_recPolicy, _recLive, _map.id, z?.id, z?.type);
  }

  /// REC signs for this map's private rooms (zone id -> armed or live), for the map view.
  Map<String, RecState> recSigns() =>
      signsFor(_recPolicy, _recLive, _map.id, [for (final z in _map.zones) (id: z.id, type: z.type)]);

  void _refreshLock() {
    final z = _audioZone;
    roomLocked.value = z != null && z.type == ZoneType.private && (_locked[z.id] ?? z.locked);
  }

  /// Move to another room on the same map (staff "switch room", invite).
  void moveToZone(String zoneId) {
    _anchor = null;
    _placeIn(zoneId);
    _policyApplied = '';
    _publishAttrs();
    _sendState();
    _doTick();
  }

  void moveNear(double x, double y) {
    final z = _zones.at(x, y).where((z) => z.isRoom).firstOrNull;
    if (z != null) {
      moveToZone(z.id);
      return;
    }
    _x = x + 1;
    _y = y;
    _room0 = null;
    _updateZone();
    _doTick();
  }

  // ---------------------------------------------------------------- local media

  Future<void> _applyMic() async {
    final lp = _room?.localParticipant;
    if (lp == null) return;
    final on = _wantMic && !_onCall && !held.value;
    try {
      if (lp.isMicrophoneEnabled() != on) await lp.setMicrophoneEnabled(on);
      micOn.value = _wantMic;
      error.value = null;
    } catch (e) {
      _wantMic = false;
      micOn.value = false;
      error.value = 'Could not start the microphone. Check that Voice360 may use it in Settings.';
      _log('mic: $e');
    }
  }

  Future<void> setMic(bool on) async {
    _wantMic = on;
    await _applyMic();
  }

  Future<void> setCam(bool on) async {
    _wantCam = on;
    final lp = _room?.localParticipant;
    if (lp == null) return;
    final run = on && !_background && !held.value;
    try {
      await lp.setCameraEnabled(run,
          cameraCaptureOptions: lk.CameraCaptureOptions(
            cameraPosition: frontCamera.value ? lk.CameraPosition.front : lk.CameraPosition.back,
            params: lk.VideoParametersPresets.h360_169,
          ));
      camOn.value = on;
    } catch (e) {
      _wantCam = false;
      camOn.value = false;
      error.value = 'Could not start the camera. Check that Voice360 may use it in Settings.';
      _log('cam: $e');
    }
    _tickSoon();
  }

  Future<void> flipCamera() async {
    frontCamera.value = !frontCamera.value;
    final pub = _room?.localParticipant?.getTrackPublicationBySource(lk.TrackSource.camera);
    final t = pub?.track;
    if (t is lk.LocalVideoTrack) {
      try {
        await t.setCameraPosition(frontCamera.value ? lk.CameraPosition.front : lk.CameraPosition.back);
      } catch (e) {
        _log('flip: $e');
      }
    }
  }

  /// App went to the background / came back. iOS cannot capture the camera
  /// in the background, so the camera pauses and comes back on return. Audio
  /// keeps running (the meeting is an OS call).
  Future<void> setBackground(bool bg) async {
    if (_background == bg) return;
    _background = bg;
    if (_wantCam) await setCam(true);
  }

  /// The OS held the meeting (a phone call) or a Voice360 call is up. Web
  /// users see the on-call badge and the hearing rules mute both ways.
  Future<void> setHeld(bool on) async {
    if (held.value == on) return;
    held.value = on;
    _onCall = on;
    _log(on ? 'on hold' : 'resumed');
    _publishAttrs();
    await _applyMic();
    if (_wantCam) await setCam(true);
    _doTick();
  }

  // ---------------------------------------------------------------- sending

  void _send(NetPacket p, [List<String>? to]) {
    final lp = _room?.localParticipant;
    if (lp == null || status.value != MeetingStatus.connected) return;
    if (to != null && to.isEmpty) return;
    unawaited(lp
        .publishData(encode(p), reliable: p.reliable, topic: kTopic, destinationIdentities: to)
        .catchError((Object e) => _log('send ${p.t}: $e')));
  }

  void _sendState([List<String>? to]) => _send(StatePacket(_map.id, _x, _y, _dir), to);

  void _publishAttrs({bool force = false}) {
    final a = <String, String>{
      AttrKeys.name: grant.name,
      AttrKeys.look: jsonEncode(grant.look),
      AttrKeys.map: _map.id,
      AttrKeys.zone: _audioZone != null && _audioZone!.type != ZoneType.quiet ? _audioZone!.id : '',
      AttrKeys.status: 'available',
      AttrKeys.oncall: _onCall ? '1' : '',
    };
    if (!isGuest) {
      if ((grant.extension ?? '').isNotEmpty) a[AttrKeys.ext] = grant.extension!;
      if (grant.userPk != null) a[AttrKeys.userPk] = '${grant.userPk}';
    }
    var changed = force;
    a.forEach((k, v) {
      if (_attrs[k] != v) {
        _attrs[k] = v;
        changed = true;
      }
    });
    if (!changed || _attrTimer != null) return;
    final wait = _attrMinMs - DateTime.now().difference(_attrLast).inMilliseconds;
    _attrTimer = Timer(Duration(milliseconds: wait < 0 ? 0 : wait), () {
      _attrTimer = null;
      _attrLast = DateTime.now();
      final lp = _room?.localParticipant;
      if (lp != null && status.value == MeetingStatus.connected) {
        unawaited(lp.setAttributes(Map.of(_attrs)).catchError((Object e) => _log('attrs: $e')));
      }
    });
  }

  void react(String emote) {
    if (!kEmotes.contains(emote)) return;
    _send(EmotePacket(emote));
    events.add(ReactionEvent(myId, 'You', emote));
  }

  /// Raise hand = the web's "hand" emote. Re-sent every 15 s while up so
  /// people who look later still see it.
  Timer? _handTimer;
  void setHand(bool up) {
    handUp.value = up;
    _handTimer?.cancel();
    if (up) {
      react('hand');
      _handTimer = Timer.periodic(const Duration(seconds: 15), (_) => _send(const EmotePacket('hand')));
    }
    _tickSoon();
  }

  void say(String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    _send(SayPacket(t));
    chat.add(ChatEvent(myId, 'You', t.length > kSayMax ? t.substring(0, kSayMax) : t, mine: true));
  }

  bool dm(String to, String text) {
    final t = text.trim();
    if (t.isEmpty || !peers.containsKey(to)) return false;
    _send(DmPacket(t), [to]);
    chat.add(ChatEvent(to, peers[to]!.name, t, dm: true, mine: true));
    return true;
  }

  void answerKnock(KnockEvent k, bool allow) => _send(KnockAnswerPacket(k.zone.id, k.from, allow), [k.from]);

  /// Lock or unlock the private room we sit in (only occupants may).
  void setLocked(bool locked) {
    final z = _audioZone;
    if (z == null || z.type != ZoneType.private) return;
    _locked[z.id] = locked;
    _refreshLock();
    _send(DoorPacket(z.id, locked));
  }

  // ---------------------------------------------------------------- receiving

  String nameOf(String id) => peers[id]?.name ?? knownNames[id] ?? id;

  void _onPeer(lk.RemoteParticipant rp) {
    final id = rp.identity;
    if (id == myId) return;
    final attrs = peerAttrs(Map<String, String>.of(rp.attributes));
    var p = peers[id];
    if (p == null) {
      final who = identityInfo(id);
      // The first name we see is the one voice-api put in the token.
      final name = knownNames[id] ?? (rp.name.isNotEmpty ? rp.name : (attrs[AttrKeys.name] ?? id));
      p = Peer(id, name, guest: who.guest, userPk: who.userPk);
      peers[id] = p;
      _sendState([id]);
      // Tell the newcomer about doors we changed while inside.
      final z = _audioZone;
      if (z != null && z.type == ZoneType.private && _locked.containsKey(z.id) && _locked[z.id] != z.locked) {
        _send(DoorPacket(z.id, _locked[z.id]!), [id]);
      }
      events.add(PeerJoinedEvent(id, name, who.guest));
    }
    final look = attrs[AttrKeys.look];
    if (look != null && look.isNotEmpty) {
      try {
        final v = jsonDecode(look);
        if (v is Map) p.look = v.cast<String, dynamic>();
      } catch (_) {}
    }
    if ((attrs[AttrKeys.status] ?? '').isNotEmpty) p.status = attrs[AttrKeys.status]!;
    p.onCall = attrs[AttrKeys.oncall] == '1';
    if (attrs.containsKey(AttrKeys.map) && attrs[AttrKeys.map]!.isNotEmpty) p.map = attrs[AttrKeys.map]!;
    p.zone = attrs[AttrKeys.zone] ?? '';
    if (!p.guest) p.ext = attrs[AttrKeys.ext] ?? '';
    _policySoon();
    _tickSoon();
  }

  void _dropPeer(String id) {
    peers.remove(id);
    _policySoon();
    _tickSoon();
  }

  void _onData(lk.DataReceivedEvent e) {
    if (e.topic != kTopic) return;
    final from = e.participant?.identity;
    final pkt = decode(e.data, server: from == null);
    if (pkt == null) return;
    // Only voice-api (the server, no participant) may announce a map or the recording state.
    if (from == null) {
      onServerPacket(pkt);
      return;
    }
    if (pkt is MapPacket || pkt is RecPacket) return;
    final p = peers[from];
    switch (pkt) {
      case MovePacket(:final m, :final x, :final y):
      case StatePacket(:final m, :final x, :final y):
        if (p == null) return;
        p
          ..map = m
          ..x = x
          ..y = y
          ..placed = true;
        _policySoon();
      case EmotePacket(:final e):
        if (p == null) return;
        if (e == 'hand') p.handUntil = DateTime.now().add(const Duration(seconds: 20));
        if (_inRange(p)) events.add(ReactionEvent(from, p.name, e));
        _tickSoon();
      case SayPacket(:final text):
        if (p != null && _inRange(p)) chat.add(ChatEvent(from, p.name, text));
      case DmPacket(:final text):
        if (p == null) return;
        chat.add(ChatEvent(from, p.name, text, dm: true));
        dmUnread.value++;
      case KnockPacket(:final zone):
        final z = _zones.byId[zone];
        if (z != null && _audioZone?.id == zone) events.add(KnockEvent(from, p?.name ?? nameOf(from), z));
      case KnockAnswerPacket(:final zone, :final to, :final allow):
        final z = _zones.byId[zone];
        if (z == null || to != myId) return;
        events.add(NoticeEvent(allow ? '${nameOf(from)} let you into ${z.name}' : '${z.name}: not right now'));
        if (allow) moveToZone(zone);
      case DoorPacket(:final zone, :final locked):
        // Only someone standing in the room may lock it.
        if (p != null && p.zone == zone) {
          _locked[zone] = locked;
          _refreshLock();
        }
      case InvitePacket(:final to, :final mapId, :final x, :final y):
        if (to == myId) events.add(InviteEvent(from, p?.name ?? nameOf(from), mapId, x, y));
      case BellPacket(:final objectId):
        events.add(BellEvent(from, p?.name ?? nameOf(from), objectId));
      case FollowPacket():
        break;
      case MapPacket():
      case RecPacket():
        break;
    }
  }

  /// A packet from voice-api itself (no participant). Public for tests.
  @visibleForTesting
  void onServerPacket(NetPacket pkt) {
    switch (pkt) {
      case MapPacket(:final m):
        unawaited(_reloadMap(m));
      case RecPacket(:final s, :final live):
        setRecording(s, live);
      default:
        break;
    }
  }

  bool _inRange(Peer p) => p.hear?.subscribe ?? false;

  Future<void> _reloadMap(String mapId) async {
    if (mapId != _map.id) return;
    try {
      final r = guestToken != null
          ? await SpacesApi.instance.guestMap(guestToken!, mapId)
          : await SpacesApi.instance.map(spacePk, mapId);
      _map = r.map;
      _zones = ZoneIndex(r.map);
      final stillIn = _room0 != null && _zones.byId.containsKey(_room0!.id) && _zones.inZone(_room0!.id, _x, _y);
      if (!stillIn) {
        _placeIn(_room0?.id);
      } else {
        _room0 = _zones.byId[_room0!.id];
      }
      _updateZone();
      events.add(const NoticeEvent('Map updated'));
    } catch (e) {
      _log('map reload: $e');
    }
  }

  // ---------------------------------------------------------------- the loop

  Timer? _tickTimer;
  void _tickSoon() {
    if (_tickTimer != null || _closed) return;
    _tickTimer = Timer(const Duration(milliseconds: 50), () {
      _tickTimer = null;
      _doTick();
    });
  }

  Timer? _policyTimer;
  void _policySoon() {
    if (_policyTimer != null || _closed) return;
    _policyTimer = Timer(const Duration(milliseconds: 30), () {
      _policyTimer = null;
      _applyPolicy();
    });
  }

  /// Who may subscribe to us: everyone, or only the people in our sealed room.
  Policy currentPolicy() {
    final z = _audioZone;
    return subscriptionPolicy(
      (zone: z?.id ?? '', zoneType: z?.type, map: _map.id),
      [
        for (final p in peers.values)
          PolicyPerson(id: p.id, zone: p.zone, map: p.map, x: p.x, y: p.y, placed: p.placed),
      ],
      _zones.inZone,
    );
  }

  void _applyPolicy() {
    final lp = _room?.localParticipant;
    if (lp == null || status.value != MeetingStatus.connected) return;
    final p = currentPolicy();
    if (p.key == _policyApplied) return;
    _policyApplied = p.key;
    lp.setTrackSubscriptionPermissions(
      allParticipantsAllowed: p.allowAll,
      trackPermissions: p.allowAll ? const [] : [for (final id in p.allow) lk.ParticipantTrackPermission(id, true, null)],
    );
  }

  void _doTick() {
    final room = _room;
    if (room == null || _closed) return;
    _applyPolicy();
    final z = _audioZone;
    final me = Listener(map: _map.id, x: _x, y: _y, zone: z?.id, zoneType: z?.type, onCall: _onCall);
    final settings = _map.settings;
    final inRange = <({lk.RemoteParticipant rp, Peer p, double d})>[];

    for (final rp in room.remoteParticipants.values) {
      final p = peers[rp.identity];
      Hearing h;
      if (p == null) {
        h = const Hearing(false, 0, 0, 'far');
      } else {
        final other = Listener(
          map: p.map,
          x: p.x,
          y: p.y,
          zone: p.zone,
          zoneType: p.zone.isEmpty ? null : _zones.byId[p.zone]?.type,
          onCall: p.onCall,
          dnd: p.status == 'dnd',
        );
        h = hearing(me, other, settings, p.hear?.subscribe ?? false);
        p.hear = h;
        if (h.subscribe) inRange.add((rp: rp, p: p, d: math.sqrt((p.x - _x) * (p.x - _x) + (p.y - _y) * (p.y - _y))));
      }
      for (final pub in rp.trackPublications.values) {
        final want = h.subscribe &&
            (pub.source == lk.TrackSource.microphone ||
                pub.source == lk.TrackSource.camera ||
                pub.source == lk.TrackSource.screenShareVideo ||
                pub.source == lk.TrackSource.screenShareAudio);
        if (want && !pub.subscribed && pub.subscriptionAllowed) {
          unawaited(pub.subscribe().catchError((Object _) {}));
        } else if (!want && pub.subscribed) {
          unawaited(pub.unsubscribe().catchError((Object _) {}));
        }
        final t = pub.track;
        if (t is lk.RemoteAudioTrack && p != null && (p.gain - h.gain).abs() > 0.01) {
          p.gain = h.gain;
          unawaited(rtc.Helper.setVolume(h.gain, t.mediaStreamTrack).catchError((Object _) {}));
        }
      }
    }

    // The nearest few in range get camera subscriptions; active speakers first in the grid.
    inRange.sort((a, b) => a.d.compareTo(b.d));
    for (var i = _maxVideos; i < inRange.length; i++) {
      final cam = inRange[i].rp.getTrackPublicationBySource(lk.TrackSource.camera);
      if (cam != null && cam.subscribed) unawaited(cam.unsubscribe().catchError((Object _) {}));
    }
    final now = DateTime.now();
    final list = <MeetingTile>[];
    for (var i = 0; i < inRange.length; i++) {
      final e = inRange[i];
      final cam = e.rp.getTrackPublicationBySource(lk.TrackSource.camera);
      final scr = e.rp.getTrackPublicationBySource(lk.TrackSource.screenShareVideo);
      final mic = e.rp.getTrackPublicationBySource(lk.TrackSource.microphone);
      list.add(MeetingTile(
        id: e.p.id,
        name: e.p.name,
        guest: e.p.guest,
        camera: i < _maxVideos && cam?.track is lk.VideoTrack && !(cam?.muted ?? true) ? cam!.track as lk.VideoTrack : null,
        screen: scr?.track is lk.VideoTrack && !(scr?.muted ?? true) ? scr!.track as lk.VideoTrack : null,
        micOn: mic != null && !mic.muted,
        speaking: e.rp.isSpeaking && e.p.gain > 0,
        handRaised: e.p.handUntil != null && e.p.handUntil!.isAfter(now),
        onCall: e.p.onCall,
      ));
    }
    // Active speaker first, then screens, then raised hands, then distance.
    list.sort((a, b) {
      int score(MeetingTile t) => (t.speaking ? 4 : 0) + (t.screen != null ? 2 : 0) + (t.handRaised ? 1 : 0);
      return score(b).compareTo(score(a));
    });
    final lp = room.localParticipant;
    final myCam = lp?.getTrackPublicationBySource(lk.TrackSource.camera);
    list.add(MeetingTile(
      id: myId,
      name: grant.name,
      guest: isGuest,
      camera: myCam?.track is lk.VideoTrack && !(myCam?.muted ?? true) ? myCam!.track as lk.VideoTrack : null,
      micOn: micOn.value && !held.value,
      speaking: lp?.isSpeaking ?? false,
      handRaised: handUp.value,
      onCall: _onCall,
      isMe: true,
    ));
    tiles.assignAll(list);
  }

  /// Media counters for the meeting's debug panel (long-press the room name):
  /// proves audio both ways without ears on the device.
  Future<List<String>> statsLines() async {
    final out = <String>[];
    final room = _room;
    if (room == null) return out;
    final mic = room.localParticipant?.getTrackPublicationBySource(lk.TrackSource.microphone)?.track;
    if (mic is lk.LocalAudioTrack) {
      final st = await mic.getSenderStats().catchError((Object _) => null);
      out.add('mic out: ${st?.packetsSent ?? 0} pkts, ${((st?.bytesSent ?? 0) / 1024).toStringAsFixed(1)} KB');
    } else {
      out.add('mic out: not published');
    }
    for (final rp in room.remoteParticipants.values) {
      final pub = rp.getTrackPublicationBySource(lk.TrackSource.microphone);
      final t = pub?.track;
      final h = peers[rp.identity]?.hear;
      if (t is lk.RemoteAudioTrack) {
        final st = await t.getReceiverStats().catchError((Object _) => null);
        out.add('${nameOf(rp.identity)} in: ${st?.packetsReceived ?? 0} pkts, '
            '${((st?.bytesReceived ?? 0) / 1024).toStringAsFixed(1)} KB, energy ${(st?.totalAudioEnergy ?? 0).toStringAsFixed(3)}, '
            'gain ${(peers[rp.identity]?.gain ?? 0).toStringAsFixed(2)} (${h?.reason ?? '-'})');
      } else {
        out.add('${nameOf(rp.identity)}: ${pub == null ? 'no mic' : (pub.subscriptionAllowed ? 'not subscribed' : 'not allowed')} (${h?.reason ?? '-'})');
      }
    }
    out.add('landing: ${landing ?? (grant.inviterIdentity == null ? '-' : 'spawn/lobby')}');
    out.add('me: ${_map.id} (${_x.toStringAsFixed(2)}, ${_y.toStringAsFixed(2)}) zone ${_audioZone?.id ?? '-'} policy ${currentPolicy().key}');
    return out;
  }

  /// Debug/test hook: what we decided for each peer.
  Map<String, Hearing?> hearingSnapshot() => {for (final p in peers.values) p.id: p.hear};
}
