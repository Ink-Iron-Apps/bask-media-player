import 'package:flutter/material.dart';

import '../theme/mono_tokens.dart';

/// One colour as a dot, over a checkerboard so translucency shows.
class ColorDot extends StatelessWidget {
  const ColorDot({super.key, required this.color, this.size = 28});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      foregroundDecoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: tokens(context).outline),
      ),
      child: ClipOval(child: CustomPaint(painter: _ColorDotPainter(color))),
    );
  }
}

class _ColorDotPainter extends CustomPainter {
  const _ColorDotPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (color.a < 1) {
      final cell = size.width / 4;
      canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
      final dark = Paint()..color = const Color(0xFFBDBDBD);
      for (var row = 0; row < 4; row++) {
        for (var column = row.isEven ? 0 : 1; column < 4; column += 2) {
          canvas.drawRect(Rect.fromLTWH(column * cell, row * cell, cell, cell), dark);
        }
      }
    }
    canvas.drawRect(Offset.zero & size, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ColorDotPainter oldDelegate) => oldDelegate.color != color;
}
