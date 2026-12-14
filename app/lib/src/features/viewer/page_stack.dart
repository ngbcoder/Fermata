import 'dart:async';
import 'dart:ui' as ui;

import 'package:fermata_core/fermata_core.dart';
import 'package:fermata_data/fermata_data.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/library_providers.dart';
import 'annotation_painter.dart';
import 'brush_selection.dart';
import 'brush_toolbar.dart';
import 'page_renderer.dart';
import 'pdfrx_page_renderer.dart';

/// The pen or highlighter currently selected.
final brushProvider = NotifierProvider<BrushNotifier, BrushSelection>(
  BrushNotifier.new,
);

class BrushNotifier extends Notifier<BrushSelection> {
  @override
  BrushSelection build() =>
      const BrushSelection(color: 0xFFD32F2F, width: 0.006);

  void select(BrushSelection selection) => state = selection;
}

/// The stroke currently under the user's finger.
///
/// Held outside the database so drawing stays responsive: the painter shows
/// this immediately and a single row is written when the finger lifts.
final liveStrokeProvider =
    NotifierProvider<LiveStrokeNotifier, List<StrokePoint>>(
      LiveStrokeNotifier.new,
    );

class LiveStrokeNotifier extends Notifier<List<StrokePoint>> {
  @override
  List<StrokePoint> build() => const [];

  void begin(NormalizedPoint point) =>
      state = [StrokePoint(position: point)];

  void extend(NormalizedPoint point) =>
      state = [...state, StrokePoint(position: point)];

  void clear() => state = const [];
}

/// The layer new ink lands on.
///
/// v1 has no layer picker yet, so this is the score's first visible layer.
/// Resolving it here rather than in the widget means multi-layer support drops
/// in without restructuring the page.
final activeLayerProvider = FutureProvider.autoDispose
    .family<AnnotationLayer?, String>((ref, scoreId) async {
      final repository = await ref.watch(annotationRepositoryProvider.future);
      final layers = await repository.getLayers(scoreId);
      if (layers.isEmpty) return null;
      return layers.firstWhere((l) => l.visible, orElse: () => layers.first);
    });

/// Identifies one page of one score.
typedef PageRef = ({String scoreId, int pageIndex});

/// Committed ink on a page, limited to the visible layers.
///
/// A stream, not a future: a stroke is persisted after the finger lifts, so a
/// one-shot read leaves the overlay showing the state from before the last mark
/// and nothing appears until the widget is rebuilt. `watchStrokes` re-emits
/// whenever the annotations table changes.
final strokesForPageProvider = StreamProvider.autoDispose
    .family<List<Stroke>, PageRef>((ref, key) async* {
      final repository = await ref.watch(annotationRepositoryProvider.future);
      // Layer visibility is streamed too, so hiding a layer redraws without
      // needing the page to be rebuilt.
      await for (final layers in repository.watchLayers(key.scoreId)) {
        final visible = layers.where((l) => l.visible).map((l) => l.id).toSet();
        yield* repository.watchStrokes(
          scoreId: key.scoreId,
          pageIndex: key.pageIndex,
          layerIds: visible,
        );
      }
    });

/// Rasterises pages with pdfrx.
///
/// Async because it needs the file store, and the library root is only known
/// once path_provider has answered.
final pageRendererProvider = FutureProvider.autoDispose<PageRenderer>((
  ref,
) async {
  final store = await ref.watch(fileStoreProvider.future);
  final renderer = PdfrxPageRenderer(store);
  ref.onDispose(renderer.clear);
  return renderer;
});



/// Paged view of a score, with pan and zoom wrapping the whole thing.
class PageStack extends ConsumerStatefulWidget {
  const PageStack({
    super.key,
    required this.pages,
    required this.pageController,
    required this.transformationController,
    required this.drawingMode,
    this.eraserMode = false,
    this.activeLayerId,
    required this.onPageChanged,
    required this.onTapZone,
    required this.onStrokeCompleted,
    this.onStrokeErased,
  });

  final List<ScorePage> pages;
  final PageController pageController;
  final TransformationController transformationController;
  final bool drawingMode;
  final bool eraserMode;
  final String? activeLayerId;
  final ValueChanged<int> onPageChanged;
  final ValueChanged<TapZone> onTapZone;
  final ValueChanged<Stroke> onStrokeCompleted;
  final ValueChanged<String>? onStrokeErased;

  @override
  ConsumerState<PageStack> createState() => _PageStackState();
}

class _PageStackState extends ConsumerState<PageStack> {
  /// Zoom level the rasters on screen were rendered for.
  ///
  /// A raster is sized for the zoom it was rendered at, so magnifying beyond
  /// that only stretches pixels. Watching the transform and re-rendering once
  /// the pinch settles keeps a zoomed page sharp without putting PDFium in the
  /// middle of a 60 fps gesture.
  double _renderScale = 1;

  /// Whether the page is currently magnified past a "fit" view.
  ///
  /// While zoomed, one-finger drags must pan the page rather than turn it: the
  /// child [PageView] and the [InteractiveViewer] both want a horizontal drag,
  /// and the child otherwise wins, so the user cannot pan a magnified page at
  /// all. Swiping pages is still available through the footer buttons and the
  /// tap-to-turn zones, which drive the [PageController] programmatically.
  bool _zoomed = false;

  /// Past this scale a drag is panning, not turning a page.
  ///
  /// A pinch settles around 1.05 even when the user meant to zoom, so the
  /// threshold is just above that to avoid flicking PageView's physics on a
  /// stray two-finger gesture.
  static const double _zoomThreshold = 1.05;

  /// How far the page may be dragged past the viewport before it stops.
  ///
  /// The old `double.infinity` margin meant there was no boundary at all, so a
  /// single fling could park the page off-screen with no way back except the
  /// reset button. A finite margin keeps the page reachable: panning is free
  /// while zoomed, and at fit scale there is still a little slack for reaching
  /// the edges of a letterboxed page.
  static const double _panMargin = 200;

  Timer? _zoomSettled;

  /// Above this, doubling the requested raster density spends memory to render
  /// pixels nobody can see: at a typical 2.6 device pixel ratio the long side of
  /// a page already hits `PdfrxPageRenderer.kMaxRasterSide` before 3x. The cap
  /// is what actually bounds sharpness; this only avoids re-rastering the same
  /// texture for a pinch that has gone further.
  static const double _maxRenderScale = 3;

  /// How long the transform must be still before a re-render is worth it.
  static const Duration _zoomDebounce = Duration(milliseconds: 250);

  @override
  void initState() {
    super.initState();
    widget.transformationController.addListener(_onTransformChanged);
  }

  @override
  void didUpdateWidget(PageStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transformationController != widget.transformationController) {
      oldWidget.transformationController.removeListener(_onTransformChanged);
      widget.transformationController.addListener(_onTransformChanged);
    }
  }

  @override
  void dispose() {
    widget.transformationController.removeListener(_onTransformChanged);
    _zoomSettled?.cancel();
    super.dispose();
  }

  void _onTransformChanged() {
    final scale = widget.transformationController.value.getMaxScaleOnAxis();

    // Track the pan-vs-page-turn switch before the raster-debounce early exit:
    // a small zoom can cross the threshold without moving the raster scale.
    final zoomed = scale > _zoomThreshold;
    if (zoomed != _zoomed) setState(() => _zoomed = zoomed);

    final target = scale.clamp(1.0, _maxRenderScale);
    // A quarter of a step is about where the extra pixels start to be visible;
    // re-rendering for less would thrash PDFium during a slow pinch.
    if ((target - _renderScale).abs() < 0.25) return;

    _zoomSettled?.cancel();
    _zoomSettled = Timer(_zoomDebounce, () {
      if (!mounted) return;
      setState(() => _renderScale = target);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ref
        .watch(pageRendererProvider)
        .when(
          data: _buildStack,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => Center(child: Text('$error')),
        );
  }

  Widget _buildStack(PageRenderer renderer) {
    return InteractiveViewer(
      transformationController: widget.transformationController,
      // Panning belongs to the page while reading and to the pen while
      // annotating. Pinch zoom stays live in both, because inspecting a
      // fingering still needs zooming without leaving the pen.
      panEnabled: !widget.drawingMode,
      scaleEnabled: true,
      minScale: 0.5,
      maxScale: 8,
      boundaryMargin: const EdgeInsets.all(_panMargin),
      clipBehavior: Clip.none,
      child: PageView.builder(
        controller: widget.pageController,
        // At fit scale the child owns horizontal drags (that is how a score is
        // turned). Once zoomed, handing drags to the InteractiveViewer is what
        // makes panning possible; page turns still come from the footer and the
        // tap zones, which animate the controller directly.
        physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
        onPageChanged: widget.onPageChanged,
        itemCount: widget.pages.length,
        itemBuilder: (context, index) => ScorePageView(
          page: widget.pages[index],
          renderer: renderer,
          renderScale: _renderScale,
          drawingMode: widget.drawingMode,
          eraserMode: widget.eraserMode,
          activeLayerId: widget.activeLayerId,
          onTapZone: widget.onTapZone,
          onStrokeCompleted: widget.onStrokeCompleted,
          onStrokeErased: widget.onStrokeErased,
        ),
      ),
    );
  }
}

/// One page: the raster and its ink, sharing a single box.
class ScorePageView extends ConsumerStatefulWidget {
  const ScorePageView({
    super.key,
    required this.page,
    required this.renderer,
    required this.drawingMode,
    this.eraserMode = false,
    this.activeLayerId,
    this.renderScale = 1,
    required this.onTapZone,
    required this.onStrokeCompleted,
    this.onStrokeErased,
  });

  final ScorePage page;
  final PageRenderer renderer;
  final bool drawingMode;
  final bool eraserMode;
  final String? activeLayerId;

  /// Current zoom, used to rasterise the page at the size it is displayed at.
  ///
  /// Without this, pinching to 4x magnifies a raster rendered for 1x, which is
  /// the visible blur the viewer used to have.
  final double renderScale;

  final ValueChanged<TapZone> onTapZone;
  final ValueChanged<Stroke> onStrokeCompleted;
  final ValueChanged<String>? onStrokeErased;

  @override
  ConsumerState<ScorePageView> createState() => _ScorePageViewState();
}

class _ScorePageViewState extends ConsumerState<ScorePageView> {
  ui.Image? _image;
  Size _logicalSize = Size.zero;
  bool _pending = true;
  Size? _lastAvailableSize;
  List<Stroke> _strokes = const <Stroke>[];

  /// Invalidates an in-flight render when a newer one is requested.
  ///
  /// Rotation, a page swap and a zoom re-render can all overlap; a render that
  /// started earlier must not paint its result over a later one.
  int _renderToken = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _render());
  }

  @override
  void didUpdateWidget(ScorePageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page.id != widget.page.id) {
      widget.renderer.evict(oldWidget.page);
      _image = null;
      _logicalSize = Size.zero;
      _pending = true;
      _lastAvailableSize = null;
      _renderToken++;
      WidgetsBinding.instance.addPostFrameCallback((_) => _render());
      return;
    }
    if (oldWidget.renderScale != widget.renderScale) {
      // Keep the current raster on screen while the sharper one is produced:
      // unlike a resize, the box does not change, so blanking it would flash.
      _pending = true;
      _renderToken++;
      WidgetsBinding.instance.addPostFrameCallback((_) => _render());
    }
  }

  @override
  void dispose() {
    widget.renderer.evict(widget.page);
    super.dispose();
  }

  Future<void> _render() async {
    if (!mounted || !_pending) return;
    final token = ++_renderToken;

    // context.size is null until the first layout pass. The render is kicked
    // off from a post-frame callback precisely so a size is available by then,
    // but bail out rather than risk a zero-sized render box.
    final available = context.size;
    if (available == null || available.isEmpty) return;

    // Read the pixel ratio before the first await; touching context after an
    // async gap is unsafe even when the State is still mounted. Multiplying by
    // the zoom is what keeps a magnified page from being a stretched raster.
    final pixelRatio =
        MediaQuery.devicePixelRatioOf(context) * widget.renderScale;

    final geometry = await widget.renderer.geometry(widget.page);
    final image = await widget.renderer.render(
      widget.page,
      maxSize: available,
      pixelRatio: pixelRatio,
    );
    if (!mounted || token != _renderToken) return;

    final fitted = geometry?.fitWithin(
          availableWidth: available.width,
          availableHeight: available.height,
        ) ??
        (width: available.width, height: available.height);

    setState(() {
      _image = image;
      _logicalSize = Size(fitted.width, fitted.height);
      _pending = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pageRef = (
      scoreId: widget.page.scoreId,
      pageIndex: widget.page.index,
    );
    final strokes =
        ref.watch(strokesForPageProvider(pageRef)).value ?? const <Stroke>[];
    _strokes = strokes;
    final live = ref.watch(liveStrokeProvider);
    final brush = ref.watch(brushProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final available = Size(constraints.maxWidth, constraints.maxHeight);
        if (_lastAvailableSize != available) {
          _lastAvailableSize = available;
          if (!_pending && _image != null) {
            widget.renderer.evict(widget.page);
            _image = null;
            _logicalSize = Size.zero;
            _pending = true;
            _renderToken++;
            WidgetsBinding.instance.addPostFrameCallback((_) => _render());
          }
        }
        // The gesture detector sits inside the SizedBox rather than wrapping it.
        // That makes its hit-test box exactly the box the page and the ink
        // occupy, so a normalized coordinate from a touch means the same thing
        // to the painter. Wrapping the SizedBox instead would make the gesture
        // box the whole viewport, and every mark would land in the wrong place
        // whenever the page does not fill it exactly.
        return Center(
          child: SizedBox(
            width: _logicalSize.width,
            height: _logicalSize.height,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: widget.eraserMode
                   ? (details) => _eraseStrokeAt(details.localPosition, _logicalSize)
                   : (widget.drawingMode
                       ? null
                       : (details) => _reportTap(
                           details.localPosition,
                           _logicalSize,
                         )),
              onPanStart: widget.drawingMode
                  ? (details) => _beginStroke(
                      details.localPosition,
                      _logicalSize,
                    )
                  : null,
              onPanUpdate: widget.drawingMode
                  ? (details) => _extendStroke(
                      details.localPosition,
                      _logicalSize,
                    )
                  : null,
              onPanEnd: widget.drawingMode ? (_) => _commitStroke() : null,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_image != null)
                    RawImage(
                      image: _image,
                      fit: BoxFit.fill,
                      // The raster is supersampled (and zoomed rasters are
                      // drawn back down), so this is usually minification.
                      // `medium` uses mipmaps instead of dropping pixels.
                      filterQuality: FilterQuality.medium,
                    )
                  else
                    const ColoredBox(color: Colors.white),
                  RepaintBoundary(
                    child: CustomPaint(
                      painter: AnnotationPainter(
                        strokes: strokes,
                        size: _logicalSize,
                        liveStroke: live.isEmpty ? null : live,
                        liveBrush: brush,
                      ),
                      size: _logicalSize,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Tapping the outer thirds of the page turns it.
  ///
  /// This is the fallback the design calls for alongside Bluetooth pedal
  /// support: pedals arrive as key events and are not always present, so there
  /// is always a way to turn the page with a thumb.
  void _reportTap(Offset local, Size box) {
    if (box.isEmpty || box.width <= 0) return;
    final third = box.width / 3;
    if (local.dx < third) {
      widget.onTapZone(TapZone.previous);
    } else if (local.dx > box.width - third) {
      widget.onTapZone(TapZone.next);
    } else {
      widget.onTapZone(TapZone.none);
    }
  }

  void _eraseStrokeAt(Offset local, Size box) {
    if (box.isEmpty || box.width <= 0 || box.height <= 0) return;
    if (_strokes.isEmpty) return;
    final nx = local.dx / box.width;
    final ny = local.dy / box.height;
    // find stroke with min distance
    String? candidate;
    var minDist = double.infinity;
    for (final stroke in _strokes) {
      for (final point in stroke.points) {
        final dx = point.position.x - nx;
        final dy = point.position.y - ny;
        final dist = dx * dx + dy * dy;
        if (dist < minDist) {
          minDist = dist;
          candidate = stroke.id;
        }
      }
    }
    if (candidate != null && minDist <= 0.03 * 0.03) {
      widget.onStrokeErased?.call(candidate);
    }
  }

  void _beginStroke(Offset local, Size box) {
    // Until the page has been measured _logicalSize is zero, and dividing by
    // it would yield infinities rather than coordinates.
    if (box.isEmpty || box.width <= 0 || box.height <= 0) return;
    ref
        .read(liveStrokeProvider.notifier)
        .begin(_normalized(local, box));
  }

  void _extendStroke(Offset local, Size box) {
    if (box.isEmpty || box.width <= 0 || box.height <= 0) return;
    ref.read(liveStrokeProvider.notifier).extend(_normalized(local, box));
  }

  NormalizedPoint _normalized(Offset local, Size box) =>
      NormalizedPoint.fromPixels(
        x: local.dx,
        y: local.dy,
        renderWidth: box.width,
        renderHeight: box.height,
      );

  Future<void> _commitStroke() async {
    final live = ref.read(liveStrokeProvider);
    if (live.length < 2) {
      ref.read(liveStrokeProvider.notifier).clear();
      return;
    }

    final brush = ref.read(brushProvider);
    final repository = await ref.read(annotationRepositoryProvider.future);
    final layers = await repository.getLayers(widget.page.scoreId);
    final layer = widget.activeLayerId == null
        ? layers.firstWhere((l) => l.visible, orElse: () => layers.first)
        : layers.firstWhere(
            (l) => l.id == widget.activeLayerId,
            orElse: () => layers.firstWhere(
              (l) => l.visible,
              orElse: () => layers.first,
            ),
          );


    widget.onStrokeCompleted(
      Stroke(
        id: newId(),
        scoreId: widget.page.scoreId,
        pageIndex: widget.page.index,
        layerId: layer.id,
        kind: brush.kind,
        colorValue: brush.color,
        widthFraction: brush.width,
        points: StrokeConditioner.finalize(
          live,
          minDistance: 0.002,
          simplifyTolerance: 0.0015,
        ),
        createdAt: DateTime.now().toUtc(),
      ),
    );
    ref.read(liveStrokeProvider.notifier).clear();
  }
}


