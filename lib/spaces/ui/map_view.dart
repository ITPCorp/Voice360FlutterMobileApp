// Read-only map of a space floor, drawn with Flutter painting (no game
// engine): floors, walls, furniture footprints, zones with their names, and
// people as initials dots. Tapping a room zone returns it.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:itp_voice/spaces/placement.dart';
import 'package:itp_voice/spaces/recording.dart';
import 'package:itp_voice/spaces/rules.dart';
import 'package:itp_voice/spaces/schema.dart';

class MapDot {
  final String label;
  final double x, y;
  final bool guest;
  final bool me;
  const MapDot(this.label, this.x, this.y, {this.guest = false, this.me = false});
}

class SpaceMapView extends StatelessWidget {
  final SpaceMap map;
  final Library library;
  final List<MapDot> dots;
  final String? highlightZone;
  final void Function(Zone zone)? onZoneTap;

  /// REC signs (#54174): private zone id -> armed or live (recording.dart signsFor).
  final Map<String, RecState> recSigns;

  const SpaceMapView({
    super.key,
    required this.map,
    this.library = Library.empty,
    this.dots = const [],
    this.highlightZone,
    this.onZoneTap,
    this.recSigns = const {},
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return LayoutBuilder(builder: (context, box) {
      final scale = math.min(box.maxWidth / map.width, box.maxHeight / map.height);
      final size = Size(map.width * scale, map.height * scale);
      return InteractiveViewer(
        minScale: 1,
        maxScale: 5,
        boundaryMargin: const EdgeInsets.all(40),
        child: Center(
          child: GestureDetector(
            onTapUp: onZoneTap == null
                ? null
                : (d) {
                    final tx = d.localPosition.dx / scale, ty = d.localPosition.dy / scale;
                    final hits = ZoneIndex(map).at(tx, ty).where((z) => z.isRoom).toList();
                    if (hits.isNotEmpty) onZoneTap!(hits.first);
                  },
            child: CustomPaint(
              size: size,
              painter: _MapPainter(map, library, dots, highlightZone, scale, dark, recSigns),
            ),
          ),
        ),
      );
    });
  }
}

class _MapPainter extends CustomPainter {
  final SpaceMap map;
  final Library lib;
  final List<MapDot> dots;
  final String? highlight;
  final double s;
  final bool dark;
  final Map<String, RecState> rec;
  _MapPainter(this.map, this.lib, this.dots, this.highlight, this.s, this.dark, this.rec);

  static Color _floorColor(FloorTileRef? f, bool dark) {
    if (f == null) return Colors.transparent;
    if (f.tint != null) return _hex(f.tint!) ?? Colors.grey;
    final set = f.set.toLowerCase();
    Color c;
    if (set.contains('wood')) {
      c = const Color(0xFFC89B6D);
    } else if (set.contains('carpet')) {
      c = const Color(0xFF7A8CA8);
    } else if (set.contains('concrete') || set.contains('stone')) {
      c = const Color(0xFFB4B4B0);
    } else if (set.contains('grass')) {
      c = const Color(0xFF7DB26B);
    } else if (set.contains('tile') || set.contains('marble')) {
      c = const Color(0xFFDCD8D0);
    } else if (set.contains('deck') || set.contains('roof')) {
      c = const Color(0xFFA98462);
    } else if (set.contains('neon')) {
      c = const Color(0xFF3B2F6B);
    } else {
      c = Color(0xFF000000 | (set.hashCode & 0x7f7f7f) | 0x606060);
    }
    return dark ? Color.lerp(c, Colors.black, 0.35)! : c;
  }

  static Color? _hex(String h) {
    final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(h);
    return m == null ? null : Color(0xFF000000 | int.parse(m.group(1)!, radix: 16));
  }

  static Color _zoneColor(Zone z) {
    final c = z.color != null ? _hex(z.color!) : null;
    if (c != null) return c;
    return switch (z.type) {
      ZoneType.private => const Color(0xFF6366F1),
      ZoneType.stage => const Color(0xFFF59E0B),
      ZoneType.quiet => const Color(0xFF64748B),
      ZoneType.lobby => const Color(0xFF22C55E),
      ZoneType.dnd => const Color(0xFFEF4444),
      ZoneType.desk => const Color(0xFF0EA5E9),
      _ => const Color(0xFF94A3B8),
    };
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()..color = dark ? const Color(0xFF0E1117) : const Color(0xFFE8EAEE);
    canvas.drawRect(Offset.zero & size, bg);

    // Floor, one rect per tile (maps are at most a few thousand tiles).
    final p = Paint();
    for (var i = 0; i < map.floor.length && i < map.width * map.height; i++) {
      final idx = map.floor[i];
      if (idx <= 0 || idx >= map.floorPalette.length) continue;
      p.color = _floorColor(map.floorPalette[idx], dark);
      final x = (i % map.width) * s, y = (i ~/ map.width) * s;
      canvas.drawRect(Rect.fromLTWH(x, y, s + 0.5, s + 0.5), p);
    }

    // Furniture footprints.
    final obj = Paint();
    for (final o in map.objects) {
      final e = lib[o.kind];
      if (o.kind.startsWith('structure.door')) continue;
      final fp = objectFootprint(o, e);
      final cat = e?.category ?? o.kind.split('.').first;
      obj.color = (switch (cat) {
        'desks' || 'tables' => const Color(0xFF8B5E3C),
        'seating' => const Color(0xFF4B5563),
        'plants' || 'outdoor' => const Color(0xFF2F855A),
        'tech' || 'voice360' => const Color(0xFF1E3A8A),
        'kitchen' => const Color(0xFF9CA3AF),
        'lighting' => const Color(0xFFFBBF24),
        _ => const Color(0xFF6B7280),
      })
          .withValues(alpha: 0.85);
      final r = Rect.fromLTWH(fp.x * s + 1, fp.y * s + 1, math.max(2, fp.w * s - 2), math.max(2, fp.h * s - 2));
      canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(s * 0.15)), obj);
    }

    // Walls.
    final wall = Paint()
      ..color = dark ? const Color(0xFFCBD5E1) : const Color(0xFF334155)
      ..strokeWidth = math.max(2, s * 0.18)
      ..strokeCap = StrokeCap.square;
    final glass = Paint()
      ..color = const Color(0xFF7DD3FC)
      ..strokeWidth = math.max(2, s * 0.14);
    for (final w in map.walls) {
      canvas.drawLine(Offset(w.x1 * s, w.y1 * s), Offset(w.x2 * s, w.y2 * s),
          w.window || w.style == 'glass' ? glass : wall);
    }

    // Zones and their names.
    for (final z in map.zones) {
      if (!z.isRoom && z.type != ZoneType.dnd) continue;
      final b = zoneBounds(z, map.width);
      if (b == null) continue;
      final c = _zoneColor(z);
      final r = Rect.fromLTWH(b.x * s, b.y * s, b.w * s, b.h * s);
      final hl = z.id == highlight;
      canvas.drawRect(r, Paint()..color = c.withValues(alpha: hl ? 0.35 : 0.16));
      canvas.drawRect(
          r,
          Paint()
            ..color = c.withValues(alpha: hl ? 1 : 0.7)
            ..style = PaintingStyle.stroke
            ..strokeWidth = hl ? 3 : 1.5);
      final tp = TextPainter(
        text: TextSpan(
          text: z.name,
          style: TextStyle(
            color: Colors.white,
            fontSize: math.max(9, math.min(14, s * 0.55)),
            fontWeight: FontWeight.w600,
            shadows: const [Shadow(blurRadius: 3, color: Colors.black87)],
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: math.max(10, r.width - 4));
      tp.paint(canvas, Offset(r.left + 3, r.top + 2));
      final sign = rec[z.id];
      if (sign != null && sign != RecState.none) _recSign(canvas, r, sign == RecState.live);
    }

    // People.
    for (final d in dots) {
      final c = Offset(d.x * s, d.y * s);
      final rad = math.max(7.0, s * 0.42);
      canvas.drawCircle(c, rad + 2, Paint()..color = d.me ? const Color(0xFF22C55E) : Colors.white);
      canvas.drawCircle(c, rad, Paint()..color = d.guest ? const Color(0xFFF59E0B) : const Color(0xFF0284C7));
      final tp = TextPainter(
        text: TextSpan(text: d.label, style: TextStyle(color: Colors.white, fontSize: rad * 0.85, fontWeight: FontWeight.w700)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
    }
  }

  /// Red "REC" tag in the room's top-right corner: filled while live, outlined while armed.
  void _recSign(Canvas canvas, Rect r, bool live) {
    const red = Color(0xFFDC2626);
    final tp = TextPainter(
      text: TextSpan(
        text: 'REC',
        style: TextStyle(color: live ? Colors.white : red, fontSize: math.max(8, math.min(11, s * 0.45)), fontWeight: FontWeight.w800),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final w = tp.width + 6, h = tp.height + 2;
    if (w > r.width - 2 || h > r.height - 2) return;
    final tag = RRect.fromRectAndRadius(Rect.fromLTWH(r.right - w - 2, r.top + 2, w, h), const Radius.circular(3));
    canvas.drawRRect(tag, Paint()..color = live ? red : Colors.white.withValues(alpha: 0.9));
    canvas.drawRRect(
        tag,
        Paint()
          ..color = red
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
    tp.paint(canvas, Offset(tag.left + 3, tag.top + 1));
  }

  @override
  bool shouldRepaint(_MapPainter old) =>
      old.map != map ||
      old.dots != dots ||
      old.highlight != highlight ||
      old.s != s ||
      old.dark != dark ||
      !_sameSigns(old.rec, rec);

  static bool _sameSigns(Map<String, RecState> a, Map<String, RecState> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

String initialsOf(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
  return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
}
