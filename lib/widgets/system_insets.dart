// Room a bottom sheet, bottom bar or text field must leave at the bottom of
// the screen. Android 15+ draws apps edge to edge (targetSdk 36), so the
// system navigation bar (3-button or gesture pill) sits on top of the app,
// and modal bottom sheets do not pad for it on their own.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// The keyboard height when it is up, else the navigation bar / home
/// indicator. The keyboard inset already covers the nav bar under it, so the
/// two are not added.
double bottomInsetOf(BuildContext context) =>
    math.max(MediaQuery.viewInsetsOf(context).bottom, MediaQuery.paddingOf(context).bottom);

/// Pads [child] by [bottomInsetOf] plus [extra].
class BottomInset extends StatelessWidget {
  final Widget child;
  final double extra;
  const BottomInset({super.key, required this.child, this.extra = 0});

  @override
  Widget build(BuildContext context) =>
      Padding(padding: EdgeInsets.only(bottom: bottomInsetOf(context) + extra), child: child);
}
