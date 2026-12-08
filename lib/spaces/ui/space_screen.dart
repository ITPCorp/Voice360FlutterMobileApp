// One space: its rooms (zones people sit in), who is where, and a read-only
// map. Tapping a room opens the pre-join screen for that room.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/placement.dart';
import 'package:itp_voice/spaces/rules.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';
import 'package:itp_voice/spaces/spaces_presence.dart';
import 'package:itp_voice/spaces/ui/map_view.dart';
import 'package:itp_voice/widgets/system_insets.dart';

class SpaceScreen extends StatefulWidget {
  final SpaceSummary space;
  const SpaceScreen({super.key, required this.space});
  @override
  State<SpaceScreen> createState() => _SpaceScreenState();
}

class _SpaceScreenState extends State<SpaceScreen> {
  SpaceMap? _map;
  Library _lib = Library.empty;
  String? _error;
  late String _mapId = widget.space.homeMapId;
  bool _showMap = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final r = await SpacesApi.instance.map(widget.space.pk, _mapId);
      final lib = await SpacesApi.instance.library();
      unawaited(SpacesDirectory.instance.loadPresence(widget.space.pk));
      if (!mounted) return;
      setState(() {
        _map = r.map;
        _lib = lib;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e is SpacesApiError ? e.message : 'Could not load this space.');
    }
  }

  void _open(Zone z) {
    final map = _map;
    if (map == null) return;
    Get.toNamed(SpacesNavigator.prejoinRoute, arguments: PrejoinArgs.member(widget.space, map, z.id));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final map = _map;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.space.name),
        actions: [
          if (widget.space.maps.length > 1)
            PopupMenuButton<String>(
              icon: const Icon(Icons.layers_rounded),
              onSelected: (id) {
                _mapId = id;
                unawaited(_load());
              },
              itemBuilder: (_) => [for (final m in widget.space.maps) PopupMenuItem(value: m.id, child: Text(m.name))],
            ),
          IconButton(
            tooltip: _showMap ? 'Rooms' : 'Map',
            icon: Icon(_showMap ? Icons.list_rounded : Icons.map_rounded),
            onPressed: () => setState(() => _showMap = !_showMap),
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Text(_error!, style: TextStyle(color: cs.error)))
          : map == null
              ? const Center(child: CircularProgressIndicator())
              : Obx(() {
                  final people = SpacesDirectory.instance.presence[widget.space.pk] ?? const <Presence>[];
                  final rooms = map.zones.where((z) => z.isRoom).toList()
                    ..sort((a, b) => _order(a).compareTo(_order(b)));
                  final byZone = <String, List<Presence>>{};
                  final elsewhere = <Presence>[];
                  for (final p in people) {
                    if (p.zone != null && p.zone!.isNotEmpty && (p.map == null || p.map == map.id)) {
                      (byZone[p.zone!] ??= []).add(p);
                    } else {
                      elsewhere.add(p);
                    }
                  }
                  if (_showMap) {
                    return Padding(
                      padding: EdgeInsets.fromLTRB(8, 8, 8, 8 + bottomInsetOf(context)),
                      child: SpaceMapView(
                        map: map,
                        library: _lib,
                        dots: _dots(map, byZone),
                        onZoneTap: _open,
                      ),
                    );
                  }
                  return RefreshIndicator(
                    onRefresh: () => SpacesDirectory.instance.loadPresence(widget.space.pk),
                    child: ListView(padding: EdgeInsets.only(top: 8, bottom: 8 + bottomInsetOf(context)), children: [
                      if (elsewhere.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                          child: Text(
                            'Online: ${elsewhere.map((p) => p.guest ? '${p.name} (guest)' : p.name).join(', ')}',
                            style: TextStyle(color: cs.onSurfaceVariant),
                          ),
                        ),
                      for (final z in rooms) _RoomTile(zone: z, people: byZone[z.id] ?? const [], onTap: () => _open(z)),
                      if (rooms.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(32),
                          child: Text('This floor has no rooms yet. Add a meeting room zone in the editor on the web.'),
                        ),
                    ]),
                  );
                }),
    );
  }

  static int _order(Zone z) => switch (z.type) {
        ZoneType.private => 0,
        ZoneType.stage => 1,
        ZoneType.lobby => 2,
        ZoneType.quiet => 3,
        _ => 4,
      };

  List<MapDot> _dots(SpaceMap map, Map<String, List<Presence>> byZone) {
    final out = <MapDot>[];
    final idx = ZoneIndex(map);
    byZone.forEach((zid, ps) {
      final z = idx.byId[zid];
      final b = z == null ? null : zoneBounds(z, map.width);
      if (b == null) return;
      for (var i = 0; i < ps.length; i++) {
        final col = i % 4, row = i ~/ 4;
        out.add(MapDot(initialsOf(ps[i].name), b.x + 0.8 + col * 1.1, b.y + 1.2 + row * 1.1, guest: ps[i].guest));
      }
    });
    return out;
  }
}

class _RoomTile extends StatelessWidget {
  final Zone zone;
  final List<Presence> people;
  final VoidCallback onTap;
  const _RoomTile({required this.zone, required this.people, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (icon, kind) = switch (zone.type) {
      ZoneType.private => (Icons.meeting_room_rounded, 'Meeting room'),
      ZoneType.stage => (Icons.campaign_rounded, 'Stage, everyone on the floor hears it'),
      ZoneType.lobby => (Icons.door_front_door_rounded, 'Lobby'),
      ZoneType.quiet => (Icons.volume_off_rounded, 'Quiet area'),
      ZoneType.desk => (Icons.desk_rounded, 'Desk'),
      _ => (Icons.place_rounded, zone.type),
    };
    return ListTile(
      leading: CircleAvatar(backgroundColor: cs.primaryContainer, child: Icon(icon, color: cs.onPrimaryContainer)),
      title: Text(zone.name, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(people.isEmpty
          ? (zone.locked ? '$kind · locked' : kind)
          : people.map((p) => p.guest ? '${p.name} (guest)' : p.name).join(', ')),
      trailing: FilledButton.tonal(onPressed: onTap, child: const Text('Join')),
      onTap: onTap,
    );
  }
}
