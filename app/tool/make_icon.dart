import 'dart:io';
import 'dart:math';

import 'package:image/image.dart' as img;

/// Draws the old app icon (the Vzor icon now lives in brand/): dark backdrop, orange disc, white play triangle.
void main() {
  const n = 2048;
  final im = img.Image(width: n, height: n);
  final c = n / 2;
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      // Background: soft radial light from the top.
      final d = sqrt(pow(x - c, 2) + pow(y - n * 0.25, 2)) / n;
      final bg = (34 - d * 26).clamp(12, 34).round();
      var r = bg, g = bg, b = bg + 4;
      // Orange disc with a warm gradient.
      final dd = sqrt(pow(x - c, 2) + pow(y - c, 2));
      const radius = n * 0.33;
      if (dd < radius) {
        final t = (y - (c - radius)) / (2 * radius);
        r = 255;
        g = (138 - t * 60).round();
        b = (60 - t * 40).round();
      }
      im.setPixelRgb(x, y, r, g, b);
    }
  }
  // Play triangle, nudged right so it looks centred.
  final tri = [img.Point(c - n * 0.11, c - n * 0.16), img.Point(c - n * 0.11, c + n * 0.16), img.Point(c + n * 0.17, c)];
  img.fillPolygon(im, vertices: tri, color: img.ColorRgb8(255, 255, 255));
  final out = img.copyResize(im, width: 1024, height: 1024, interpolation: img.Interpolation.average);
  File('assets/icon.png').writeAsBytesSync(img.encodePng(out));
  stdout.writeln('assets/icon.png written');
}
