import 'package:fermata/src/features/viewer/page_stack.dart';
import 'package:fermata_core/fermata_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_page_renderer.dart';

/// Pins that a zoomed page is re-rendered instead of stretched.
///
/// The widget tree is identical at every zoom — the page box is the same
/// logical size, and only the raster behind it gets denser — so the assertion
/// has to be on what the renderer was asked for.
void main() {
  const page = ScorePage(
    id: 'page-1',
    scoreId: 'score-1',
    index: 0,
    kind: PageSourceKind.pdf,
    sourcePath: 'score.pdf',
    pdfPageNumber: 1,
  );

  testWidgets('zooming re-renders the page at the new magnification', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final renderer = FakePageRenderer(
      // A wide page, like a full score: the case where the unzoomed raster is
      // too coarse to read.
      pageGeometry: const PageGeometry(widthPt: 1200, heightPt: 250),
    );
    final transform = TransformationController();
    addTearDown(transform.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pageRendererProvider.overrideWith((ref) async => renderer),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PageStack(
              pages: const [page],
              pageController: PageController(),
              transformationController: transform,
              drawingMode: false,
              onPageChanged: (_) {},
              onTapZone: (_) {},
              onStrokeCompleted: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(renderer.pixelRatios, isNotEmpty);
    final atRest = renderer.pixelRatios.last;
    // Device density, one raster pixel per device pixel.
    expect(atRest, 3);

    transform.value = Matrix4.identity()..scaleByDouble(2, 2, 2, 1);
    // The re-render waits for the pinch to settle before asking PDFium.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(
      renderer.pixelRatios.last,
      closeTo(atRest * 2, 0.001),
      reason: 'the second raster must have twice the density of the first',
    );
  });

  testWidgets('zooming out does not ask for a coarser raster than the screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final renderer = FakePageRenderer();
    final transform = TransformationController();
    addTearDown(transform.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pageRendererProvider.overrideWith((ref) async => renderer),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PageStack(
              pages: const [page],
              pageController: PageController(),
              transformationController: transform,
              drawingMode: false,
              onPageChanged: (_) {},
              onTapZone: (_) {},
              onStrokeCompleted: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    transform.value = Matrix4.identity()..scaleByDouble(0.5, 0.5, 0.5, 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    // Zoomed out, the page still needs full density to look sharp when it is
    // later brought back to 1x, and a 0.5x raster would be a pointless blur.
    expect(renderer.pixelRatios.last, 3);
  });

  testWidgets('a magnified page is panned, not turned, by a one-finger drag', (
    tester,
  ) async {
    final transform = TransformationController();
    addTearDown(transform.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pageRendererProvider.overrideWith((ref) async => FakePageRenderer()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PageStack(
              pages: const [page],
              pageController: PageController(),
              transformationController: transform,
              drawingMode: false,
              onPageChanged: (_) {},
              onTapZone: (_) {},
              onStrokeCompleted: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    PageView pageView() => tester.widget<PageView>(find.byType(PageView));

    // At fit scale the child owns horizontal drags: that is how a score turns.
    expect(pageView().physics, isNot(isA<NeverScrollableScrollPhysics>()));

    // Once zoomed the child must release them, otherwise InteractiveViewer
    // never sees the drag and a magnified page cannot be panned at all.
    transform.value = Matrix4.identity()..scaleByDouble(2, 2, 2, 1);
    await tester.pump();
    expect(pageView().physics, isA<NeverScrollableScrollPhysics>());

    // Turning the zoom back off restores swiping.
    transform.value = Matrix4.identity();
    await tester.pump();
    expect(pageView().physics, isNot(isA<NeverScrollableScrollPhysics>()));
  });

  testWidgets('panning is bounded so the page cannot be lost off-screen', (
    tester,
  ) async {
    final transform = TransformationController();
    addTearDown(transform.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pageRendererProvider.overrideWith((ref) async => FakePageRenderer()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PageStack(
              pages: const [page],
              pageController: PageController(),
              transformationController: transform,
              drawingMode: false,
              onPageChanged: (_) {},
              onTapZone: (_) {},
              onStrokeCompleted: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    expect(
      viewer.boundaryMargin.horizontal,
      lessThan(double.infinity),
      reason: 'an infinite margin lets a single fling lose the page',
    );
  });
}
