// Pre-join: who you are (guests type a name), camera preview, mic/camera
// switches, Join. Guests arrive here from a link
// (https://ucx.dev.voice360.app/spaces/guest/<code> or voice360://spaces/guest/<code>)
// with no Voice360 account; staff arrive from a room in the Spaces tab.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:itp_voice/repo/shares_preference_repo.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';
import 'package:permission_handler/permission_handler.dart';

class PrejoinScreen extends StatefulWidget {
  const PrejoinScreen({super.key});
  @override
  State<PrejoinScreen> createState() => _PrejoinScreenState();
}

class _PrejoinScreenState extends State<PrejoinScreen> {
  static const _nameKey = 'spaces_guest_name';
  late final PrejoinArgs args = Get.arguments as PrejoinArgs;
  final _name = TextEditingController(text: SharedPreferencesMethod.storage.getString(_nameKey) ?? '');

  GuestLinkInfo? _info;
  String? _error;
  bool _loading = true;
  bool _joining = false;
  bool _mic = true;
  bool _cam = true;
  bool _front = true;
  lk.LocalVideoTrack? _preview;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_stopPreview());
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (args.isGuest) {
      try {
        final info = await SpacesApi.instance.guestInfo(args.guestCode!);
        if (!mounted) return;
        setState(() => _info = info);
      } on SpacesApiError catch (e) {
        if (!mounted) return;
        setState(() => _error = e.busy
            ? 'Too many tries from this network. Wait a few minutes and open the link again.'
            : 'This invite link has expired or was turned off. Ask the person who invited you for a new one.');
      } catch (_) {
        if (!mounted) return;
        setState(() => _error = 'No connection. Check your internet and open the link again.');
      }
    }
    if (mounted) setState(() => _loading = false);
    if (_error == null) await _startPreview();
  }

  Future<void> _startPreview() async {
    if (!_cam) return;
    final st = await Permission.camera.request();
    if (!st.isGranted) {
      if (mounted) setState(() => _cam = false);
      return;
    }
    try {
      final t = await lk.LocalVideoTrack.createCameraTrack(lk.CameraCaptureOptions(
        cameraPosition: _front ? lk.CameraPosition.front : lk.CameraPosition.back,
        params: lk.VideoParametersPresets.h360_169,
      ));
      if (!mounted) {
        await t.stop();
        return;
      }
      setState(() => _preview = t);
    } catch (e) {
      if (mounted) setState(() => _cam = false);
    }
  }

  Future<void> _stopPreview() async {
    final t = _preview;
    _preview = null;
    if (t == null) return;
    try {
      await t.stop();
      await t.dispose();
    } catch (_) {}
  }

  Future<void> _toggleCam() async {
    setState(() => _cam = !_cam);
    if (_cam) {
      await _startPreview();
    } else {
      await _stopPreview();
      if (mounted) setState(() {});
    }
  }

  Future<void> _flip() async {
    setState(() => _front = !_front);
    final t = _preview;
    if (t != null) {
      try {
        await t.setCameraPosition(_front ? lk.CameraPosition.front : lk.CameraPosition.back);
      } catch (_) {}
    }
  }

  Future<void> _join() async {
    if (_joining) return;
    final guestName = _name.text.trim();
    if (args.isGuest && guestName.isEmpty) {
      setState(() => _error = 'Type your name so people know who joined.');
      return;
    }
    setState(() {
      _joining = true;
      _error = null;
    });
    final perm = await MeetingManager.instance.ensurePermissions(camera: _cam);
    if (perm != null && perm != 'camera') {
      setState(() {
        _joining = false;
        _error = perm;
      });
      return;
    }
    if (perm == 'camera') _cam = false;
    // The meeting opens its own camera track.
    await _stopPreview();
    try {
      final MeetingPlan plan;
      if (args.isGuest) {
        await SharedPreferencesMethod.storage.setString(_nameKey, guestName);
        final g = await SpacesApi.instance.guestJoin(args.guestCode!, guestName);
        final space = g.space!;
        final m = await SpacesApi.instance.guestMap(g.token, space.homeMapId);
        plan = MeetingPlan(
          grant: g,
          spacePk: space.pk,
          spaceName: space.name,
          map: m.map,
          zoneId: g.lobbyZone,
          guestToken: g.token,
        );
      } else {
        final space = args.space!;
        final grant = await SpacesApi.instance.join(space.pk);
        final names = <String, String>{};
        try {
          for (final p in await SpacesApi.instance.presence(space.pk)) {
            names[p.identity] = p.name;
          }
        } catch (_) {}
        plan = MeetingPlan(
          grant: grant,
          spacePk: space.pk,
          spaceName: space.name,
          map: args.map!,
          zoneId: args.zoneId,
          knownNames: names,
        );
      }
      await MeetingManager.instance.join(plan, mic: _mic, cam: _cam, frontCam: _front);
      Get.offNamed(SpacesNavigator.meetingRoute);
    } on SpacesApiError catch (e) {
      setState(() {
        _joining = false;
        _error = e.gone && args.isGuest
            ? 'This invite link has expired or was turned off. Ask the person who invited you for a new one.'
            : e.busy
                ? 'Too many tries. Wait a few minutes.'
                : 'Could not join: ${e.message}';
      });
      if (_cam) await _startPreview();
    } catch (e) {
      setState(() {
        _joining = false;
        _error = 'Could not connect to the meeting. Check your connection and try again.';
      });
      if (_cam) await _startPreview();
    }
  }

  String get _title {
    if (args.isGuest) return _info?.spaceName ?? 'Voice360 meeting';
    final z = args.map?.zones.where((z) => z.id == args.zoneId).firstOrNull;
    return z?.name ?? args.space?.name ?? 'Spaces';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(args.isGuest ? 'Join meeting' : 'Join room')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: ListView(padding: const EdgeInsets.all(20), children: [
                Text(_title, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                if (!args.isGuest && args.space != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(args.space!.name, style: TextStyle(color: cs.onSurfaceVariant)),
                  ),
                if (args.isGuest && _info?.branding.loadingText != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(_info!.branding.loadingText!, style: TextStyle(color: cs.onSurfaceVariant)),
                  ),
                const SizedBox(height: 16),
                AspectRatio(
                  aspectRatio: 3 / 4,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      color: const Color(0xFF111827),
                      child: Stack(fit: StackFit.expand, children: [
                        if (_preview != null)
                          lk.VideoTrackRenderer(_preview!, fit: lk.VideoViewFit.cover)
                        else
                          Center(
                            child: Icon(Icons.videocam_off_rounded, size: 56, color: Colors.white.withValues(alpha: 0.5)),
                          ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 16,
                          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                            _RoundToggle(
                              icon: _mic ? Icons.mic_rounded : Icons.mic_off_rounded,
                              on: _mic,
                              label: _mic ? 'Mute' : 'Unmute',
                              onTap: () => setState(() => _mic = !_mic),
                            ),
                            const SizedBox(width: 20),
                            _RoundToggle(
                              icon: _cam ? Icons.videocam_rounded : Icons.videocam_off_rounded,
                              on: _cam,
                              label: _cam ? 'Camera off' : 'Camera on',
                              onTap: _toggleCam,
                            ),
                            if (_cam) ...[
                              const SizedBox(width: 20),
                              _RoundToggle(icon: Icons.flip_camera_ios_rounded, on: true, label: 'Flip', onTap: _flip),
                            ],
                          ]),
                        ),
                      ]),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                if (args.isGuest) ...[
                  TextField(
                    controller: _name,
                    maxLength: 60,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _join(),
                    decoration: const InputDecoration(labelText: 'Your name', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 4),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(_error!, style: TextStyle(color: cs.error)),
                  ),
                SizedBox(
                  height: 52,
                  child: FilledButton(
                    onPressed: _joining || (_error != null && _info == null && args.isGuest) ? null : _join,
                    child: _joining
                        ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                        : const Text('Join', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Audio keeps going with the screen locked. Switch to AirPods or the speaker from the meeting.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
                ),
              ]),
            ),
    );
  }
}

class _RoundToggle extends StatelessWidget {
  final IconData icon;
  final bool on;
  final String label;
  final VoidCallback onTap;
  const _RoundToggle({required this.icon, required this.on, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: on ? Colors.white.withValues(alpha: 0.22) : Colors.redAccent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(padding: const EdgeInsets.all(14), child: Icon(icon, color: Colors.white, size: 26)),
        ),
      ),
    );
  }
}
