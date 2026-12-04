import 'dart:math' as math;

import 'package:fermata/src/features/viewer/pdfrx_page_renderer.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pins the pixel size a page raster is requested at.
///
/// Both halves of that size are load-bearing. Too few pixels is the blur the
/// viewer had when a zoomed page stretched its raster; too many hands PDFium a
/// bitmap larger than the GPU's maximum texture, which fails or is silently
/// downsampled by the driver.
void main() {
  group('PdfrxPageRenderer.rasterSizeFor', () {
    test('scales the page by the pixel ratio and the supersample factor', () {
      final size = PdfrxPageRenderer.rasterSizeFor(
        (width: 400, height: 100),
        2,
      );

      // 400 * 2 * 1.5 wide, 100 * 2 * 1.5 tall.
      expect(size.width, 1200);
      expect(size.height, 300);
    });

    test('keeps the page aspect ratio', () {
      final size = PdfrxPageRenderer.rasterSizeFor(
        (width: 612, height: 792),
        2.625,
      );

      expect(size.width / size.height, closeTo(612 / 792, 0.001));
    });

    test('asks for more pixels as the page is zoomed', () {
      final atRest = PdfrxPageRenderer.rasterSizeFor(
        (width: 400, height: 600),
        2.625,
      );
      final zoomed = PdfrxPageRenderer.rasterSizeFor(
        (width: 400, height: 600),
        2.625 * 2,
      );

      // At 2x zoom the raster has to be twice as wide to stay 1:1 with the
      // screen instead of being magnified.
      expect(zoomed.width, greaterThan(atRest.width));
      expect(zoomed.width / zoomed.height, closeTo(2 / 3, 0.001));
    });

    test('caps the long side at the texture limit', () {
      final size = PdfrxPageRenderer.rasterSizeFor(
        (width: 3000, height: 2000),
        4,
      );

      expect(
        math.max(size.width, size.height),
        PdfrxPageRenderer.kMaxRasterSide,
      );
      expect(size.width, PdfrxPageRenderer.kMaxRasterSide);
      // The short side shrinks by the same factor rather than being clamped
      // independently, which would distort the page.
      expect(size.height, closeTo(2731, 1));
    });

    test('never asks for a zero-pixel raster', () {
      // A page measured in fractions of a point (or a degenerate geometry)
      // would otherwise round down to 0 and fail at texture creation.
      final size = PdfrxPageRenderer.rasterSizeFor(
        (width: 0.01, height: 0.01),
        1,
      );

      expect(size.width, 1);
      expect(size.height, 1);
    });
  });
}
