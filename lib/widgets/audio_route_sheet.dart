// Call audio output picker, shared by the Voice360 call screen and Spaces
// meetings. One row per output: Phone, Headphones, each connected Bluetooth
// device by name (a car and a headset can be connected at once), Speaker.
// The rows follow devices connecting or dropping while the sheet is open.
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:itp_voice/widgets/system_insets.dart';

/// One output from the native route state (`devices[]`, see AudioRoutes.kt and
/// AppDelegate.audioRouteState). [id] goes back to native to pick exactly this one.
class AudioRouteOption {
  final String id;
  final String kind; // earpiece | speaker | wired | bluetooth
  final String name;
  final bool active;
  const AudioRouteOption({required this.id, required this.kind, required this.name, required this.active});

  String get label => switch (kind) {
        'bluetooth' => name.isEmpty ? 'Bluetooth' : name,
        'speaker' => 'Speaker',
        'wired' => 'Headphones',
        _ => 'Phone',
      };

  IconData get icon => routeIcon(kind);

  @override
  String toString() => '$kind:$id${active ? '*' : ''}';
}

IconData routeIcon(String kind) => switch (kind) {
      'speaker' => Icons.volume_up_rounded,
      'bluetooth' => Icons.bluetooth_audio_rounded,
      'wired' => Icons.headset_rounded,
      _ => Icons.phone_in_talk_rounded,
    };

/// Parse a native route state. Older states without `devices` (one Bluetooth
/// row) are turned into options from `available` + `route`.
List<AudioRouteOption> routeOptions(Map? state) {
  if (state == null) return const [];
  final route = (state['route'] ?? '').toString();
  final devices = state['devices'];
  if (devices is List && devices.isNotEmpty) {
    return [
      for (final d in devices.whereType<Map>())
        AudioRouteOption(
          id: (d['id'] ?? d['kind'] ?? '').toString(),
          kind: (d['kind'] ?? '').toString(),
          name: (d['name'] ?? '').toString(),
          active: d['active'] == true,
        ),
    ];
  }
  final available = (state['available'] as List?)?.map((e) => e.toString()).toList() ?? const ['earpiece', 'speaker'];
  final bt = state['bluetooth_name']?.toString() ?? '';
  return [
    for (final k in available) AudioRouteOption(id: k, kind: k, name: k == 'bluetooth' ? bt : '', active: k == route),
  ];
}

/// Native "the route or the device list changed" (Android pushes these from
/// Telecom and AudioManager; iOS from AVAudioSession). An open sheet reloads.
class AudioRouteEvents {
  static final _changes = StreamController<void>.broadcast();
  static Stream<void> get changes => _changes.stream;
  static void notify() => _changes.add(null);
}

/// Open the picker. [load] returns the current native route state; [onPick]
/// switches to an option. iOS adds the system picker (AVRoutePickerView) row.
Future<void> showAudioRouteSheet(
  BuildContext context, {
  required Future<Map?> Function() load,
  required Future<void> Function(AudioRouteOption option) onPick,
  Map? initial,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => AudioRouteSheet(load: load, onPick: onPick, initial: initial),
  );
}

class AudioRouteSheet extends StatefulWidget {
  final Future<Map?> Function() load;
  final Future<void> Function(AudioRouteOption option) onPick;
  final Map? initial;
  final bool systemPicker;
  AudioRouteSheet({super.key, required this.load, required this.onPick, this.initial, bool? systemPicker})
      : systemPicker = systemPicker ?? (!kIsWeb && Platform.isIOS);

  @override
  State<AudioRouteSheet> createState() => _AudioRouteSheetState();
}

class _AudioRouteSheetState extends State<AudioRouteSheet> {
  List<AudioRouteOption> _options = const [];
  Timer? _poll;
  StreamSubscription<void>? _sub;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _options = routeOptions(widget.initial);
    unawaited(_reload());
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _reload());
    _sub = AudioRouteEvents.changes.listen((_) => _reload());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    if (_loading) return;
    _loading = true;
    try {
      final st = await widget.load();
      if (st != null && mounted) setState(() => _options = routeOptions(st));
    } catch (_) {
    } finally {
      _loading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.sizeOf(context).height * 0.7;
    return BottomInset(
      extra: 8,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const ListTile(title: Text('Audio output', style: TextStyle(fontWeight: FontWeight.w700))),
            if (widget.systemPicker)
              const ListTile(
                leading: SizedBox(width: 40, height: 40, child: SystemRoutePicker()),
                title: Text('AirPods, Bluetooth, AirPlay'),
                subtitle: Text('Opens the iPhone audio picker'),
              ),
            for (final o in _options)
              ListTile(
                key: ValueKey(o.id),
                leading: Icon(o.icon),
                title: Text(o.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: o.kind == 'bluetooth' && o.label != 'Bluetooth' ? const Text('Bluetooth') : null,
                trailing: o.active ? const Icon(Icons.check_rounded) : null,
                selected: o.active,
                onTap: () {
                  Navigator.pop(context);
                  unawaited(widget.onPick(o));
                },
              ),
          ]),
        ),
      ),
    );
  }
}

/// iOS: AVRoutePickerView (the system picker AirPods/Bluetooth/AirPlay use),
/// registered natively as "voice360/route_picker" in AppDelegate.swift.
class SystemRoutePicker extends StatelessWidget {
  const SystemRoutePicker({super.key});
  @override
  Widget build(BuildContext context) {
    if (kIsWeb || !Platform.isIOS) return const Icon(Icons.speaker_group_rounded);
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
