// Staff "Spaces" tab: the account's spaces, who is online in each (and in
// which room once voice-api reports zones), and a way into a room. Below them,
// "Shared with you": spaces other companies invited this user to, with
// Accept / Decline while pending and a visitor join once accepted.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';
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
          final shared = dir.shared.toList();
          if (list.isEmpty && shared.isEmpty) {
            return ListView(children: [
              const SizedBox(height: 120),
              Center(
                child: dir.loading.value
                    ? const CircularProgressIndicator()
                    : Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text(
                          dir.error.value ??
                              (dir.ownOn.value
                                  ? 'No spaces on this account yet. Create one in Voice360 UCX on the web.'
                                  : 'Nothing shared with you yet.'),
                          textAlign: TextAlign.center,
                          style: TextStyle(color: cs.onSurfaceVariant),
                        ),
                      ),
              ),
            ]);
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              for (final s in list) ...[
                _SpaceCard(space: s, people: dir.presence[s.pk] ?? const []),
                const SizedBox(height: 12),
              ],
              if (list.isEmpty && dir.ownOn.value)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text('No spaces on this account yet.', style: TextStyle(color: cs.onSurfaceVariant)),
                ),
              if (shared.isNotEmpty) ...[
                Padding(
                  padding: EdgeInsets.only(top: list.isEmpty ? 0 : 8, bottom: 8),
                  child: Text('Shared with you',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                ),
                for (final s in shared) ...[
                  _SharedRow(item: s),
                  const SizedBox(height: 8),
                ],
              ],
            ],
          );
        }),
      ),
    );
  }
}

/// One space another company shared with this user.
class _SharedRow extends StatefulWidget {
  final SharedSpace item;
  const _SharedRow({required this.item});
  @override
  State<_SharedRow> createState() => _SharedRowState();
}

class _SharedRowState extends State<_SharedRow> {
  bool _busy = false;

  Future<void> _answer(bool accept) async {
    final s = widget.item;
    if (!accept) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Decline invite?'),
          content: Text('${s.company.isEmpty ? 'They' : s.company} will see that you declined ${s.spaceName}.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Decline')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    try {
      if (accept) {
        await SpacesDirectory.instance.accept(s);
      } else {
        await SpacesDirectory.instance.decline(s);
      }
    } on SpacesApiError catch (e) {
      _snack(e.status == 404 ? 'This invite is no longer open.' : 'Could not ${accept ? 'accept' : 'decline'}: ${e.message}');
      if (e.status == 404) unawaited(SpacesDirectory.instance.load());
    } catch (_) {
      _snack('No connection. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.item;
    final cs = Theme.of(context).colorScheme;
    final accent = _accent(s.branding.accent) ?? cs.secondary;
    final sub = s.pending
        ? (s.company.isEmpty ? 'Invited you' : '${s.company} invited you')
        : [if (s.company.isNotEmpty) s.company, s.online == 0 ? 'Nobody in right now' : '${s.online} online'].join(' · ');
    return Material(
      color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: s.accepted && !_busy ? () => SpacesNavigator.openShared(s) : null,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              CircleAvatar(backgroundColor: accent, child: const Icon(Icons.handshake_rounded, color: Colors.white)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.spaceName, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(sub, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
                ]),
              ),
              if (s.accepted) const Icon(Icons.chevron_right_rounded),
            ]),
            if (s.pending) ...[
              const SizedBox(height: 12),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(onPressed: _busy ? null : () => _answer(false), child: const Text('Decline')),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy ? null : () => _answer(true),
                  child: _busy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Accept'),
                ),
              ]),
            ],
          ]),
        ),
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
