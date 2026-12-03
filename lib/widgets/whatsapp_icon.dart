import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

class WhatsAppIcon extends StatelessWidget {
  final double size;
  const WhatsAppIcon({super.key, this.size = 24});
  @override
  Widget build(BuildContext context) =>
      SvgPicture.asset('assets/images/whatsapp.svg',
          width: size, height: size, excludeFromSemantics: true);
}
