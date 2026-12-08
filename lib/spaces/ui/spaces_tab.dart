// Staff "Spaces" tab: the account's spaces, who is online in each (and in
// which room once voice-api reports zones), and a way into a room.
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_presence.dart';
import 'package:itp_voice/spaces/ui/map_view.dart';
import 'package:itp_voice/spaces/ui/space_screen.dart';

class SpacesTab extends StatefulWidget {
  const SpacesTab({super.key});
  @override
  State<SpacesTab> createState() => _SpacesTabState();
}

class _SpacesTabState extends State<SpacesTab> {
  final dir = SpacesDirectory.instance;

  @override
  void initState() {
    super.initState();
    dir.start();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Spaces'),
        centerTitle: false,
        actions: [
          Obx(() => MeetingManager.instance.inMeeting
              ? TextButton.icon(
                  onPressed: SpacesNavigator.openMeeting,
                  icon: const Icon(Icons.graphic_eq_rounded),
                  label: const Text('Back to meeting'),
                )
              : const SizedBox.shrink()),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: dir.load,
        child: Obx(() {
          final list = dir.spaces.toList();
          if (list.isEmpty) {
            return ListView(children: [
              const SizedBox(height: 120),
              Center(
                child: dir.loading.value
                    ? const CircularProgressIndicator()
                    : Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text(
                          dir.error.value ?? 'No spaces on this account yet. Create one in Voice360 UCX on the web.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: cs.onSurfaceVariant),
                        ),
                      ),
              ),
            ]);
          }
          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: list.length,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (_, i) => _SpaceCard(space: list[i], people: dir.presence[list[i].pk] ?? const []),
          );
        }),
      ),
    );
  }
}

class _SpaceCard extends StatelessWidget {
  final SpaceSummary space;
  final List<Presence> people;
  const _SpaceCard({required this.space, required this.people});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = _accent(space.branding.accent) ?? cs.primary;
    final online = people.isNotEmpty ? people.length : space.online;
    return Material(
      color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Get.to(() => SpaceScreen(space: space)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              CircleAvatar(
                backgroundColor: accent,
                child: const Icon(Icons.apartment_rounded, color: Colors.white),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(space.name, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Row(children: [
                    Icon(Icons.circle, size: 9, color: online > 0 ? Colors.green : cs.outline),
                    const SizedBox(width: 6),
                    Text(online == 0 ? 'Nobody in right now' : '$online online',
                        style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
                  ]),
                ]),
              ),
              const Icon(Icons.chevron_right_rounded),
            ]),
            if (people.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final p in people.take(12))
                  Chip(
                    avatar: CircleAvatar(
                      backgroundColor: p.guest ? Colors.amber.shade700 : accent,
                      child: Text(initialsOf(p.name), style: const TextStyle(fontSize: 10, color: Colors.white)),
                    ),
                    label: Text(p.guest ? '${p.name} (guest)' : p.name, style: const TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                  ),
                if (people.length > 12) Chip(label: Text('+${people.length - 12}')),
              ]),
            ],
          ]),
        ),
      ),
    );
  }
}

Color? _accent(String? hex) {
  if (hex == null) return null;
  final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(hex);
  return m == null ? null : Color(0xFF000000 | int.parse(m.group(1)!, radix: 16));
}
