// The phone meeting view, for guests and staff: video grid of the people you
// can hear (active speaker first), your own camera as a corner preview, and
// mute / camera / flip / audio output / chat / reactions / raise hand / leave.
// Everything here is the same NetPacket traffic web users see.
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/meeting/meeting_session.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/ui/map_view.dart';

const _emoji = {
  'wave': '👋',
  'thumbs': '👍',
  'heart': '❤️',
  'hand': '✋',
  'confetti': '🎉',
  'laugh': '😂',
  'clap': '👏',
};

class MeetingScreen extends StatefulWidget {
  const MeetingScreen({super.key});
  @override
  State<MeetingScreen> createState() => _MeetingScreenState();
}

class _Floating {
  final String emoji;
  final String name;
  final double x;
  final DateTime at = DateTime.now();
  _Floating(this.emoji, this.name, this.x);
}

class _MeetingScreenState extends State<MeetingScreen> {
  MeetingSession? get s => MeetingManager.instance.current.value;
  StreamSubscription<MeetingEvent>? _sub;
  final _floating = <_Floating>[];
  final _rand = math.Random();
  Timer? _sweep;
  Worker? _gone;
  List<String>? _stats;
  Timer? _statsTimer;

  @override
  void initState() {
    super.initState();
    _sub = s?.events.stream.listen(_onEvent);
    _sweep = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (_floating.isEmpty) return;
      final now = DateTime.now();
      setState(() => _floating.removeWhere((f) => now.difference(f.at).inMilliseconds > 2600));
    });
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (_stats == null) return;
      final lines = await s?.statsLines() ?? const <String>[];
      if (mounted && _stats != null) setState(() => _stats = lines);
    });
    _gone = ever(MeetingManager.instance.current, (v) {
      if (v == null && mounted) Get.back();
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _sweep?.cancel();
    _statsTimer?.cancel();
    _gone?.dispose();
    super.dispose();
  }

  void _onEvent(MeetingEvent e) {
    if (!mounted) return;
    switch (e) {
      case ReactionEvent(:final emote, :final name):
        setState(() => _floating.add(_Floating(_emoji[emote] ?? '✨', name, 0.15 + _rand.nextDouble() * 0.7)));
      case KnockEvent():
        _knockDialog(e);
      case InviteEvent():
        _inviteDialog(e);
      case BellEvent(:final name):
        _toast('$name rang the bell');
      case ChatEvent(:final dm, :final mine, :final name, :final text) when dm && !mine:
        _toast('$name: $text', action: 'Reply', onAction: () => _chatSheet(replyTo: e.from));
      case PeerJoinedEvent(:final name, :final guest):
        if (guest) _toast('$name (guest) joined');
      case NoticeEvent(:final text):
        _toast(text);
      default:
        break;
    }
  }

  void _toast(String text, {String? action, VoidCallback? onAction}) {
    final m = ScaffoldMessenger.maybeOf(context);
    m?.showSnackBar(SnackBar(
      content: Text(text),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 4),
      action: action == null ? null : SnackBarAction(label: action, onPressed: onAction ?? () {}),
    ));
  }

  Future<void> _knockDialog(KnockEvent k) async {
    final allow = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('${k.name} is knocking'),
        content: Text('Let them into ${k.zone.name}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Let in')),
        ],
      ),
    );
    if (allow != null) s?.answerKnock(k, allow);
  }

  Future<void> _inviteDialog(InviteEvent i) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('${i.name} invited you'),
        content: const Text('Join them where they are?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Stay')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Join')),
        ],
      ),
    );
    final session = s;
    if (go == true && session != null && i.mapId == session.map.id) session.moveNear(i.x, i.y);
  }

  Future<void> _leave() async {
    await MeetingManager.instance.leave();
  }

  // ---------------------------------------------------------------- sheets

  Future<void> _routeSheet() async {
    final st = await MeetingManager.instance.routeState();
    if (!mounted) return;
    final available = (st?['available'] as List?)?.map((e) => e.toString()).toList() ?? const ['earpiece', 'speaker'];
    final current = (st?['route'] ?? '').toString();
    final bt = st?['bluetooth_name']?.toString();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Audio output', style: TextStyle(fontWeight: FontWeight.w700))),
          if (Platform.isIOS)
            const ListTile(
              leading: SizedBox(width: 40, height: 40, child: _SystemRoutePicker()),
              title: Text('AirPods, Bluetooth, AirPlay'),
              subtitle: Text('Opens the iPhone audio picker'),
            ),
          for (final r in available)
            ListTile(
              leading: Icon(switch (r) {
                'speaker' => Icons.volume_up_rounded,
                'bluetooth' => Icons.bluetooth_audio_rounded,
                'wired' => Icons.headset_rounded,
                _ => Icons.phone_in_talk_rounded,
              }),
              title: Text(switch (r) {
                'speaker' => 'Speaker',
                'bluetooth' => bt ?? 'Bluetooth',
                'wired' => 'Headphones',
                _ => 'Phone',
              }),
              trailing: r == current ? const Icon(Icons.check_rounded) : null,
              onTap: () {
                Navigator.pop(ctx);
                unawaited(MeetingManager.instance.setRoute(r));
              },
            ),
        ]),
      ),
    );
  }

  Future<void> _reactSheet() async {
    final session = s;
    if (session == null) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
              for (final e in _emoji.entries.where((e) => e.key != 'hand'))
                InkWell(
                  borderRadius: BorderRadius.circular(28),
                  onTap: () {
                    Navigator.pop(ctx);
                    session.react(e.key);
                  },
                  child: Padding(padding: const EdgeInsets.all(10), child: Text(e.value, style: const TextStyle(fontSize: 34))),
                ),
            ]),
            const SizedBox(height: 8),
            Obx(() => SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      session.setHand(!session.handUp.value);
                    },
                    icon: const Text('✋', style: TextStyle(fontSize: 20)),
                    label: Text(session.handUp.value ? 'Lower hand' : 'Raise hand'),
                  ),
                )),
          ]),
        ),
      ),
    );
  }

  Future<void> _chatSheet({String? replyTo}) async {
    final session = s;
    if (session == null) return;
    session.dmUnread.value = 0;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _ChatSheet(session: session, replyTo: replyTo),
    );
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final session = s;
    if (session == null) {
      return const Scaffold(backgroundColor: Color(0xFF0B0F17), body: Center(child: CircularProgressIndicator()));
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0B0F17),
        body: SafeArea(
          child: Obx(() {
            final tiles = session.tiles.toList();
            final me = tiles.where((t) => t.isMe).firstOrNull;
            final others = tiles.where((t) => !t.isMe).toList();
            return Stack(children: [
              Column(children: [
                _TopBar(
                    session: session,
                    count: others.length + 1,
                    onMap: () => _mapSheet(session),
                    onStats: () => setState(() => _stats = _stats == null ? <String>[] : null)),
                if (session.held.value)
                  Container(
                    width: double.infinity,
                    color: Colors.amber.shade800,
                    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
                    child: const Text('On hold for a phone call. Everyone in the room sees you as on a call.',
                        style: TextStyle(color: Colors.white)),
                  ),
                if (session.status.value == MeetingStatus.reconnecting)
                  Container(
                    width: double.infinity,
                    color: Colors.blueGrey.shade700,
                    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
                    child: const Text('Reconnecting…', style: TextStyle(color: Colors.white)),
                  ),
                Expanded(child: _Grid(tiles: others, roomName: session.roomName.value)),
                _Controls(
                  session: session,
                  onRoute: _routeSheet,
                  onReact: _reactSheet,
                  onChat: () => _chatSheet(),
                  onLeave: _leave,
                ),
              ]),
              if (me != null)
                Positioned(
                  right: 12,
                  top: 64,
                  width: 96,
                  height: 128,
                  child: _TileView(tile: me, small: true),
                ),
              if (_stats != null)
                Positioned(
                  left: 8,
                  right: 112,
                  top: 64,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      color: Colors.black.withValues(alpha: 0.75),
                      child: Text(_stats!.isEmpty ? 'stats…' : _stats!.join('\n'),
                          style: const TextStyle(color: Colors.greenAccent, fontSize: 10, fontFamily: 'monospace')),
                    ),
                  ),
                ),
              for (final f in _floating)
                _FloatingReaction(key: ObjectKey(f), f: f),
              if (session.error.value != null)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 110,
                  child: Material(
                    color: Colors.red.shade700,
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text(session.error.value!, style: const TextStyle(color: Colors.white)),
                    ),
                  ),
                ),
            ]);
          }),
        ),
      ),
    );
  }

  Future<void> _mapSheet(MeetingSession session) async {
    final me = session.position;
    final dots = <MapDot>[
      for (final p in session.peers.values)
        if (p.placed && p.map == session.map.id) MapDot(initialsOf(p.name), p.x, p.y, guest: p.guest),
      MapDot(initialsOf(session.grant.name), me.x, me.y, me: true),
    ];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.75,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(session.isGuest ? session.map.name : 'Tap a room to move there',
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: SpaceMapView(
              map: session.map,
              library: session.library,
              dots: dots,
              highlightZone: session.seatedZone?.id ?? session.audioZone?.id,
              onZoneTap: session.isGuest
                  ? null
                  : (z) {
                      Navigator.pop(ctx);
                      session.moveToZone(z.id);
                    },
            ),
          ),
        ]),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  final MeetingSession session;
  final int count;
  final VoidCallback onMap;
  final VoidCallback onStats;
  const _TopBar({required this.session, required this.count, required this.onMap, required this.onStats});

  @override
  Widget build(BuildContext context) {
    final z = session.audioZone;
    final private = z != null && z.type == ZoneType.private;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 116, 4),
      child: Row(children: [
        IconButton(
          tooltip: 'Minimize',
          onPressed: () => Get.back(),
          icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white),
        ),
        Expanded(
          child: GestureDetector(
           onLongPress: onStats,
           child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(session.roomName.value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700)),
            Text('${session.spaceName} · $count here',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ]),
          ),
        ),
        if (private && !session.isGuest)
          IconButton(
            tooltip: session.roomLocked.value ? 'Unlock room' : 'Lock room',
            onPressed: () => session.setLocked(!session.roomLocked.value),
            icon: Icon(session.roomLocked.value ? Icons.lock_rounded : Icons.lock_open_rounded, color: Colors.white),
          ),
        IconButton(tooltip: 'Map', onPressed: onMap, icon: const Icon(Icons.map_outlined, color: Colors.white)),
      ]),
    );
  }
}

class _Grid extends StatelessWidget {
  final List<MeetingTile> tiles;
  final String roomName;
  const _Grid({required this.tiles, required this.roomName});

  @override
  Widget build(BuildContext context) {
    if (tiles.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.chair_rounded, color: Colors.white38, size: 64),
            const SizedBox(height: 12),
            Text('You are in $roomName.', style: const TextStyle(color: Colors.white, fontSize: 16)),
            const SizedBox(height: 4),
            const Text('People who join this room show up here.', style: TextStyle(color: Colors.white60)),
          ]),
        ),
      );
    }
    // A shared screen takes the top half.
    final screen = tiles.where((t) => t.screen != null).firstOrNull;
    final cols = tiles.length <= 2 ? 1 : (tiles.length <= 4 ? 2 : 3);
    final grid = LayoutBuilder(builder: (context, box) {
      final rows = (tiles.length / cols).ceil();
      final w = (box.maxWidth - 8 * (cols + 1)) / cols;
      final h = math.max(90.0, (box.maxHeight - 8 * (rows + 1)) / rows);
      return SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final t in tiles) SizedBox(width: w, height: h, child: _TileView(tile: t)),
        ]),
      );
    });
    if (screen == null) return grid;
    return Column(children: [
      Expanded(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Container(
              color: Colors.black,
              child: lk.VideoTrackRenderer(screen.screen!, fit: lk.VideoViewFit.contain),
            ),
          ),
        ),
      ),
      Expanded(child: grid),
    ]);
  }
}

class _TileView extends StatelessWidget {
  final MeetingTile tile;
  final bool small;
  const _TileView({required this.tile, this.small = false});

  @override
  Widget build(BuildContext context) {
    final ring = tile.speaking ? const Color(0xFF22C55E) : Colors.transparent;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      decoration: BoxDecoration(
        color: const Color(0xFF1F2937),
        borderRadius: BorderRadius.circular(small ? 12 : 16),
        border: Border.all(color: ring, width: 3),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(fit: StackFit.expand, children: [
        if (tile.camera != null)
          lk.VideoTrackRenderer(tile.camera!,
              fit: lk.VideoViewFit.cover,
              mirrorMode: tile.isMe ? lk.VideoViewMirrorMode.mirror : lk.VideoViewMirrorMode.off)
        else
          Center(
            child: CircleAvatar(
              radius: small ? 22 : 38,
              backgroundColor: tile.guest ? Colors.amber.shade700 : const Color(0xFF0284C7),
              child: Text(initialsOf(tile.name),
                  style: TextStyle(color: Colors.white, fontSize: small ? 16 : 26, fontWeight: FontWeight.w700)),
            ),
          ),
        Positioned(
          left: 6,
          right: 6,
          bottom: 6,
          child: Row(children: [
            if (!tile.micOn) const Icon(Icons.mic_off_rounded, color: Colors.redAccent, size: 16),
            if (tile.onCall) const Icon(Icons.phone_in_talk_rounded, color: Colors.orangeAccent, size: 16),
            const SizedBox(width: 2),
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
                child: Text(
                  tile.isMe ? 'You' : (tile.guest ? '${tile.name} · guest' : tile.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white, fontSize: small ? 10 : 12),
                ),
              ),
            ),
          ]),
        ),
        if (tile.handRaised)
          Positioned(top: 6, left: 6, child: Text('✋', style: TextStyle(fontSize: small ? 16 : 24))),
      ]),
    );
  }
}

class _Controls extends StatelessWidget {
  final MeetingSession session;
  final VoidCallback onRoute, onReact, onChat, onLeave;
  const _Controls(
      {required this.session, required this.onRoute, required this.onReact, required this.onChat, required this.onLeave});

  @override
  Widget build(BuildContext context) {
    final route = MeetingManager.instance.speakerRoute.value;
    final unread = session.dmUnread.value;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 12),
      color: const Color(0xFF111827),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        _Btn(
          icon: session.micOn.value ? Icons.mic_rounded : Icons.mic_off_rounded,
          label: session.micOn.value ? 'Mute' : 'Unmute',
          active: session.micOn.value,
          onTap: () => MeetingManager.instance.setMic(!session.micOn.value),
        ),
        _Btn(
          icon: session.camOn.value ? Icons.videocam_rounded : Icons.videocam_off_rounded,
          label: 'Camera',
          active: session.camOn.value,
          onTap: () => session.setCam(!session.camOn.value),
          onLongPress: session.camOn.value ? session.flipCamera : null,
        ),
        if (session.camOn.value)
          _Btn(icon: Icons.flip_camera_ios_rounded, label: 'Flip', active: true, onTap: session.flipCamera),
        _Btn(
          icon: switch (route) {
            'bluetooth' => Icons.bluetooth_audio_rounded,
            'wired' => Icons.headset_rounded,
            'earpiece' => Icons.phone_in_talk_rounded,
            _ => Icons.volume_up_rounded,
          },
          label: 'Audio',
          active: true,
          onTap: onRoute,
        ),
        _Btn(
          icon: session.handUp.value ? Icons.back_hand_rounded : Icons.emoji_emotions_outlined,
          label: 'React',
          active: true,
          onTap: onReact,
        ),
        Badge(
          isLabelVisible: unread > 0,
          label: Text('$unread'),
          child: _Btn(icon: Icons.chat_bubble_outline_rounded, label: 'Chat', active: true, onTap: onChat),
        ),
        _Btn(icon: Icons.call_end_rounded, label: 'Leave', active: false, danger: true, onTap: onLeave),
      ]),
    );
  }
}

class _Btn extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final bool danger;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const _Btn(
      {required this.icon, required this.label, required this.active, this.danger = false, required this.onTap, this.onLongPress});

  @override
  Widget build(BuildContext context) {
    final bg = danger ? Colors.red.shade600 : (active ? Colors.white.withValues(alpha: 0.12) : Colors.white);
    final fg = danger ? Colors.white : (active ? Colors.white : Colors.black87);
    return Semantics(
      button: true,
      label: label,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Material(
          color: bg,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(padding: const EdgeInsets.all(12), child: Icon(icon, color: fg, size: 24)),
          ),
        ),
        const SizedBox(height: 4),
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 10)),
      ]),
    );
  }
}

class _FloatingReaction extends StatefulWidget {
  final _Floating f;
  const _FloatingReaction({super.key, required this.f});
  @override
  State<_FloatingReaction> createState() => _FloatingReactionState();
}

class _FloatingReactionState extends State<_FloatingReaction> with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))
    ..forward();
  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    return AnimatedBuilder(
      animation: c,
      builder: (_, __) => Positioned(
        left: widget.f.x * size.width,
        bottom: 110 + c.value * size.height * 0.45,
        child: Opacity(
          opacity: (1 - c.value).clamp(0, 1),
          child: Column(children: [
            Text(widget.f.emoji, style: const TextStyle(fontSize: 38)),
            Text(widget.f.name, style: const TextStyle(color: Colors.white70, fontSize: 11)),
          ]),
        ),
      ),
    );
  }
}

class _ChatSheet extends StatefulWidget {
  final MeetingSession session;
  final String? replyTo;
  const _ChatSheet({required this.session, this.replyTo});
  @override
  State<_ChatSheet> createState() => _ChatSheetState();
}

class _ChatSheetState extends State<_ChatSheet> {
  final _text = TextEditingController();
  late String? _to = widget.replyTo;

  void _send() {
    final t = _text.text;
    if (t.trim().isEmpty) return;
    final to = _to;
    if (to != null) {
      widget.session.dm(to, t);
    } else {
      widget.session.say(t);
    }
    _text.clear();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final inset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: Column(children: [
          Expanded(
            child: Obx(() {
              final msgs = widget.session.chat.reversed.toList();
              if (msgs.isEmpty) {
                return Center(
                    child: Text('Messages here show as chat bubbles over your avatar for people nearby.',
                        textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)));
              }
              return ListView.builder(
                reverse: true,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: msgs.length,
                itemBuilder: (_, i) {
                  final m = msgs[i];
                  final who = m.mine ? (m.dm ? 'You to ${m.name}' : 'You') : (m.dm ? '${m.name} (private)' : m.name);
                  return ListTile(
                    dense: true,
                    title: Text(who, style: TextStyle(fontWeight: FontWeight.w600, color: m.dm ? cs.tertiary : null)),
                    subtitle: Text(m.text),
                    onTap: m.mine || !m.dm ? null : () => setState(() => _to = m.from),
                  );
                },
              );
            }),
          ),
          if (_to != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                Expanded(child: Text('Private to ${widget.session.nameOf(_to!)}', style: TextStyle(color: cs.tertiary))),
                TextButton(onPressed: () => setState(() => _to = null), child: const Text('Send to room')),
              ]),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 8, 12),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _text,
                  maxLength: _to == null ? 280 : 1000,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  decoration: InputDecoration(
                    hintText: _to == null ? 'Say something to the room' : 'Private message',
                    counterText: '',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              IconButton(onPressed: _send, icon: const Icon(Icons.send_rounded)),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// iOS: AVRoutePickerView (the system picker AirPods/Bluetooth/AirPlay use),
/// registered natively as "voice360/route_picker" in AppDelegate.swift.
class _SystemRoutePicker extends StatelessWidget {
  const _SystemRoutePicker();
  @override
  Widget build(BuildContext context) {
    if (!Platform.isIOS) return const Icon(Icons.speaker_group_rounded);
    return UiKitView(
      viewType: 'voice360/route_picker',
      creationParamsCodec: const StandardMessageCodec(),
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer()),
      },
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
    );
  }
}
