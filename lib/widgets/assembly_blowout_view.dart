import 'dart:async';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/material.dart';
import '../engine/assembly_blowout_builder.dart';
import '../engine/panel_calculator.dart';
import 'plate_minimap_painter.dart';

/// Interactive Color-Coded Assembly Schema with:
/// - True assembled Kumiko panel blueprint (real triangular grid + fitted rings)
/// - Every individual physical part highlighted in its own distinct color
/// - Layer tabs: All Front · Inner · Outer Frame · Seam Covers · Rear & Hangers
/// - Smooth pinch-to-zoom (touch & trackpad), pan, cursor-centered wheel zoom,
///   and viewport-centered zoom controls
/// - Hovering highlights only the hovered part on the schema (no floating popup)
/// - Clicking/tapping a part selects it and notifies [onPieceSelected] so the
///   right panel shows its exact packed plate number (P#) and live mini preview.
class AssemblyBlowoutView extends StatefulWidget {
  final AssemblyBlowoutPlan plan;
  final PanelCalculationResult calc;
  final AssemblyLayerFilter initialLayer;
  final int? stepKey;
  final bool showGluePoints;
  final bool focusRearParts;
  final Set<String> completedPlates;
  final void Function(String plateKey)? onTogglePlateCompleted;
  final BlowoutPiece? selectedPiece;
  final ValueChanged<BlowoutPiece?>? onPieceSelected;
  final TransformationController? transformationController;

  const AssemblyBlowoutView({
    super.key,
    required this.plan,
    required this.calc,
    this.initialLayer = AssemblyLayerFilter.all,
    this.stepKey,
    this.showGluePoints = false,
    this.focusRearParts = false,
    this.completedPlates = const {},
    this.onTogglePlateCompleted,
    this.selectedPiece,
    this.onPieceSelected,
    this.transformationController,
  });

  @override
  State<AssemblyBlowoutView> createState() => _AssemblyBlowoutViewState();
}

class _AssemblyBlowoutViewState extends State<AssemblyBlowoutView>
    with TickerProviderStateMixin {
  static const double _minZoom = 0.7;
  static const double _maxZoom = 8.0;

  late AssemblyLayerFilter _layerFilter;
  late AssemblyLayerFilter _prevLayerFilter;
  late final AnimationController _layerAnimCtrl;
  late final Animation<double> _layerAnim;
  late final AnimationController _focusAnimCtrl;
  late final Animation<double> _focusAnim;
  late final Listenable _canvasAnim;
  final _sceneRaster = _AssemblySceneRaster();
  late List<BlowoutPiece> _allOrderedPieces;
  late Map<String, BlowoutPiece> _piecesById;
  late Map<AssemblyLayerFilter, Rect> _sceneBounds;
  final _hitBuckets = <(int, int), List<BlowoutPiece>>{};
  static const _hitBucketMm = 80.0;
  int? _hoverFrameId;
  Offset? _pendingHover;

  BlowoutPiece? _hoveredPiece;
  BlowoutPiece? _selectedPiece;
  Map<String, double> _fromFocusWeights = const {};
  Map<String, double> _toFocusWeights = const {};
  double _currentZoom = 1.0;

  TransformationController? _ownedZoomCtrl;
  TransformationController get _zoomCtrl =>
      widget.transformationController ??
      (_ownedZoomCtrl ??= TransformationController());

  void _indexPlan() {
    _allOrderedPieces = _paintOrder(widget.plan.pieces);
    _piecesById = {for (final p in _allOrderedPieces) p.id: p};
    _sceneBounds = {
      for (final f in AssemblyLayerFilter.values)
        f: widget.plan.sceneBoundsFor(f),
    };
    _hitBuckets.clear();
    for (final piece in _allOrderedPieces) {
      // Match the maximum hit-test slop (7.5 mm) plus the bounds guard (2 mm).
      final r = piece.assembledBoundsMm.inflate(9.5);
      for (
        var x = (r.left / _hitBucketMm).floor();
        x <= (r.right / _hitBucketMm).floor();
        x++
      ) {
        for (
          var y = (r.top / _hitBucketMm).floor();
          y <= (r.bottom / _hitBucketMm).floor();
          y++
        ) {
          (_hitBuckets[(x, y)] ??= []).add(piece);
        }
      }
    }
  }

  void _cancelPendingHover() {
    if (_hoverFrameId != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_hoverFrameId!);
    }
    _hoverFrameId = null;
    _pendingHover = null;
  }

  void _queueHover(Offset position, Size canvasSize) {
    _pendingHover = position;
    _hoverFrameId ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
      _hoverFrameId = null;
      final position = _pendingHover;
      _pendingHover = null;
      if (!mounted || position == null) return;
      final hit = _hitTestChildPos(_viewportToChild(position), canvasSize);
      if (hit?.id == _hoveredPiece?.id) return;
      setState(() {
        _hoveredPiece = hit;
        _animateFocusTransition(nextHovered: hit, nextSelected: _selectedPiece);
      });
    });
  }

  @override
  void initState() {
    super.initState();
    _layerFilter = _resolveInitialFilter(
      widget.initialLayer,
      widget.focusRearParts,
    );
    _prevLayerFilter = _layerFilter;
    _indexPlan();
    _layerAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      value: 1.0,
    );
    _layerAnim = CurvedAnimation(
      parent: _layerAnimCtrl,
      curve: Curves.easeInOutCubic,
    );
    _focusAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      value: 1.0,
    );
    _focusAnim = CurvedAnimation(
      parent: _focusAnimCtrl,
      curve: Curves.easeOutCubic,
    );
    _canvasAnim = Listenable.merge([_layerAnim, _focusAnim]);
    _selectedPiece = widget.selectedPiece;
    if (_selectedPiece != null) {
      _fromFocusWeights = {_selectedPiece!.id: 1.0};
      _toFocusWeights = {_selectedPiece!.id: 1.0};
    }
    _currentZoom =
        _zoomCtrl.value.getMaxScaleOnAxis().clamp(_minZoom, _maxZoom);
    _zoomCtrl.addListener(_onZoomChanged);
  }

  AssemblyLayerFilter _resolveInitialFilter(
    AssemblyLayerFilter initial,
    bool focusRear,
  ) {
    if (focusRear) return AssemblyLayerFilter.rearMount;
    return initial;
  }

  double _currentFocusWeight(String id) {
    final f = _fromFocusWeights[id] ?? 0.0;
    final t = _toFocusWeights[id] ?? 0.0;
    return f + (t - f) * _focusAnim.value;
  }

  void _animateFocusTransition({
    required BlowoutPiece? nextHovered,
    required BlowoutPiece? nextSelected,
  }) {
    final prevFocusedIds = <String>{
      ..._fromFocusWeights.keys,
      ..._toFocusWeights.keys,
    };
    final nextFocusedIds = <String>{
      if (nextHovered != null) nextHovered.id,
      if (nextSelected != null) nextSelected.id,
    };

    final nextFrom = <String, double>{};
    final nextTo = <String, double>{};
    for (final id in {...prevFocusedIds, ...nextFocusedIds}) {
      final cw = _currentFocusWeight(id);
      final tw = nextFocusedIds.contains(id) ? 1.0 : 0.0;
      if (cw > 0.001 || tw > 0.001) {
        nextFrom[id] = cw;
        nextTo[id] = tw;
      }
    }

    _fromFocusWeights = nextFrom;
    _toFocusWeights = nextTo;
    _focusAnimCtrl.forward(from: 0.0);
  }

  void _transitionToFilter(
    AssemblyLayerFilter next, {
    bool preserveCompatibleSelection = false,
  }) {
    if (_layerFilter == next) return;
    _cancelPendingHover();
    final keepSelection = preserveCompatibleSelection &&
        _selectedPiece != null &&
        next.includesPiece(_selectedPiece!);
    final nextSel = keepSelection ? _selectedPiece : null;
    setState(() {
      _prevLayerFilter = _layerFilter;
      _layerFilter = next;
      _hoveredPiece = null;
      _selectedPiece = nextSel;
      _animateFocusTransition(nextHovered: null, nextSelected: nextSel);
    });
    _layerAnimCtrl.forward(from: 0.0);
    if (!keepSelection && preserveCompatibleSelection) {
      widget.onPieceSelected?.call(null);
    }
  }

  void _onZoomChanged() {
    final nextZoom =
        _zoomCtrl.value.getMaxScaleOnAxis().clamp(_minZoom, _maxZoom);
    if ((nextZoom - _currentZoom).abs() >= 0.01 && mounted) {
      setState(() => _currentZoom = nextZoom);
    }
  }

  @override
  void didUpdateWidget(covariant AssemblyBlowoutView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transformationController != widget.transformationController) {
      final oldCtrl = oldWidget.transformationController ?? _ownedZoomCtrl;
      oldCtrl?.removeListener(_onZoomChanged);
      if (widget.transformationController != null) {
        _ownedZoomCtrl?.dispose();
        _ownedZoomCtrl = null;
      }
      _currentZoom =
          _zoomCtrl.value.getMaxScaleOnAxis().clamp(_minZoom, _maxZoom);
      _zoomCtrl.addListener(_onZoomChanged);
    }
    if (oldWidget.initialLayer != widget.initialLayer ||
        oldWidget.focusRearParts != widget.focusRearParts ||
        oldWidget.stepKey != widget.stepKey) {
      _cancelPendingHover();
      final next = _resolveInitialFilter(
        widget.initialLayer,
        widget.focusRearParts,
      );
      if (next != _layerFilter) {
        _prevLayerFilter = _layerFilter;
        _layerFilter = next;
        _layerAnimCtrl.forward(from: 0.0);
      }
      _hoveredPiece = null;
      _selectedPiece = null;
      _animateFocusTransition(nextHovered: null, nextSelected: null);
      // Preserve camera zoom/pan across step & layer changes for zero jump!
    }
    if (oldWidget.plan != widget.plan) {
      _cancelPendingHover();
      _indexPlan();
      _prevLayerFilter = _layerFilter;
      _layerAnimCtrl.value = 1.0;
      _hoveredPiece = null;
      _selectedPiece = null;
      _fromFocusWeights = const {};
      _toFocusWeights = const {};
      _focusAnimCtrl.value = 1.0;
      if (oldWidget.plan.panelWidthMm != widget.plan.panelWidthMm ||
          oldWidget.plan.panelHeightMm != widget.plan.panelHeightMm ||
          oldWidget.plan.bedSizeMm != widget.plan.bedSizeMm) {
        _zoomCtrl.value = Matrix4.identity();
      }
    }
    if (widget.selectedPiece?.id != oldWidget.selectedPiece?.id) {
      _selectedPiece = widget.selectedPiece;
      _animateFocusTransition(
        nextHovered: _hoveredPiece,
        nextSelected: _selectedPiece,
      );
    }
  }

  @override
  void dispose() {
    _cancelPendingHover();
    _sceneRaster.dispose();
    _layerAnimCtrl.dispose();
    _focusAnimCtrl.dispose();
    _zoomCtrl.removeListener(_onZoomChanged);
    _ownedZoomCtrl?.dispose();
    super.dispose();
  }

  void _selectPiece(BlowoutPiece? piece) {
    setState(() {
      _selectedPiece = piece;
      _animateFocusTransition(
        nextHovered: _hoveredPiece,
        nextSelected: _selectedPiece,
      );
    });
    widget.onPieceSelected?.call(piece);
  }

  ({double scale, double ox, double oy, Rect bounds}) _computeViewport(
    Size size, {
    double? animT,
  }) {
    // Use unified stableFrontSceneBounds across all 4 front stack layers (zero
    // jump!), and smoothly glide bounds if transitioning Front <-> Rear.
    final fromBounds = _sceneBounds[_prevLayerFilter]!;
    final toBounds = _sceneBounds[_layerFilter]!;
    final t = animT ?? _layerAnim.value;
    final bounds = (t >= 0.999 || fromBounds == toBounds)
        ? toBounds
        : (Rect.lerp(fromBounds, toBounds, t) ?? toBounds);
    const topPad = 18.0;
    const bottomPad = 56.0;
    const sidePad = 24.0;
    final availW = math.max(40.0, size.width - sidePad * 2);
    final availH = math.max(40.0, size.height - topPad - bottomPad);
    final scale = math.min(
      availW / math.max(1.0, bounds.width),
      availH / math.max(1.0, bounds.height),
    );
    final ox = (size.width - bounds.width * scale) * 0.5 - bounds.left * scale;
    final oy = topPad +
        (availH - bounds.height * scale) * 0.5 -
        bounds.top * scale;
    return (scale: scale, ox: ox, oy: oy, bounds: bounds);
  }

  Offset _viewportToChild(Offset viewportPos) {
    final inv = Matrix4.tryInvert(_zoomCtrl.value);
    return inv != null
        ? MatrixUtils.transformPoint(inv, viewportPos)
        : viewportPos;
  }

  BlowoutPiece? _hitTestChildPos(Offset childPos, Size canvasSize) {
    final vp = _computeViewport(canvasSize);
    final ptMm = Offset(
      (childPos.dx - vp.ox) / vp.scale,
      (childPos.dy - vp.oy) / vp.scale,
    );
    final ordered = _hitBuckets[(
      (ptMm.dx / _hitBucketMm).floor(),
      (ptMm.dy / _hitBucketMm).floor(),
    )] ?? const <BlowoutPiece>[];
    final effectivePxPerMm = vp.scale * _currentZoom;
    final slopMm = (6.5 / math.max(0.25, effectivePxPerMm)).clamp(1.5, 7.5);

    // Reverse paint order so topmost visible real CAD meshes win!
    for (var i = ordered.length - 1; i >= 0; i--) {
      final p = ordered[i];
      if (!_layerFilter.includesPiece(p)) continue;
      if (p.containsPointMm(ptMm, toleranceMm: 0.0)) return p;
    }
    for (var i = ordered.length - 1; i >= 0; i--) {
      final p = ordered[i];
      if (!_layerFilter.includesPiece(p)) continue;
      if (p.containsPointMm(ptMm, toleranceMm: slopMm)) return p;
    }
    return null;
  }

  static List<BlowoutPiece> _paintOrder(List<BlowoutPiece> pieces) {
    int rank(BlowoutPiece p) {
      if (p.layer == AssemblyLayer.inner) return 0;
      if (p.layer == AssemblyLayer.outerFrame) {
        return switch (p.role) {
          BlowoutPartRole.cornerFrame ||
          BlowoutPartRole.horizFrame ||
          BlowoutPartRole.vertFrame =>
            1,
          BlowoutPartRole.cornerBorder ||
          BlowoutPartRole.horizBorder ||
          BlowoutPartRole.vertBorder =>
            2,
          BlowoutPartRole.borderBg => 3,
          _ => 4,
        };
      }
      return 5; // Seam covers always paint cleanly on top
    }

    final sorted = List<BlowoutPiece>.from(pieces);
    sorted.sort((a, b) => rank(a).compareTo(rank(b)));
    return sorted;
  }

  void _zoomAroundViewportPoint(Offset focalViewport, double factor) {
    final cur = _zoomCtrl.value;
    final curScale = cur.getMaxScaleOnAxis();
    final targetScale = (curScale * factor).clamp(_minZoom, _maxZoom);
    final appliedFactor = targetScale / curScale;
    if ((appliedFactor - 1.0).abs() < 1e-4) return;

    final next = Matrix4.identity()
      ..translateByDouble(focalViewport.dx, focalViewport.dy, 0, 1)
      ..scaleByDouble(appliedFactor, appliedFactor, 1, 1)
      ..translateByDouble(-focalViewport.dx, -focalViewport.dy, 0, 1)
      ..multiply(cur);
    _zoomCtrl.value = next;
  }

  void _resetZoom() {
    _zoomCtrl.value = Matrix4.identity();
  }

  Widget _schemaLayer(Size size, {required bool focusOnly}) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: focusOnly ? _canvasAnim : _layerAnim,
        builder: (context, _) {
          final t = _layerAnim.value;
          final vp = _computeViewport(size, animT: t);
          final pieces = focusOnly
              ? <BlowoutPiece>[
                  for (final id in {
                    ..._fromFocusWeights.keys,
                    ..._toFocusWeights.keys,
                  })
                    ?_piecesById[id],
                ]
              : _allOrderedPieces;
          final painter = _AssemblySchemaPainter(
            plan: widget.plan,
            calc: widget.calc,
            allOrderedPieces: pieces,
            prevLayerFilter: _prevLayerFilter,
            layerFilter: _layerFilter,
            transitionT: t,
            scale: vp.scale,
            ox: vp.ox,
            oy: vp.oy,
            zoom: _currentZoom,
            fromFocusWeights: focusOnly ? _fromFocusWeights : const {},
            toFocusWeights: focusOnly ? _toFocusWeights : const {},
            focusT: focusOnly ? _focusAnim.value : 1.0,
            focusOnly: focusOnly,
            showGluePoints: widget.showGluePoints,
            raster: focusOnly ? null : _sceneRaster,
          );
          if (!focusOnly) {
            _sceneRaster.prepare(
              painter,
              size,
              MediaQuery.devicePixelRatioOf(context) * _currentZoom,
              settled: !_layerAnimCtrl.isAnimating,
            );
          }
          return CustomPaint(
            key: ValueKey(focusOnly ? 'assembly-focus' : 'assembly-scene'),
            size: size,
            isComplex: !focusOnly,
            willChange: focusOnly,
            painter: painter,
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allFrontCount = widget.plan.countForFilter(AssemblyLayerFilter.all);
    final innerCount = widget.plan.countForFilter(AssemblyLayerFilter.inner);
    final outerFrontCount =
        widget.plan.countForFilter(AssemblyLayerFilter.outerFrame);
    final seamCount =
        widget.plan.countForFilter(AssemblyLayerFilter.seamCovers);
    final rearCount =
        widget.plan.countForFilter(AssemblyLayerFilter.rearMount);

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141211),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF332D29)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Clean Layer Switcher Toolbar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: const BoxDecoration(
              color: Color(0xFF1D1A18),
              borderRadius: BorderRadius.vertical(top: Radius.circular(13)),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _layerPill(
                  filter: AssemblyLayerFilter.all,
                  label: 'All Front ($allFrontCount)',
                  dotColor: Colors.white70,
                ),
                _layerPill(
                  filter: AssemblyLayerFilter.inner,
                  label: 'Inner ($innerCount)',
                  dotColor: AssemblyLayer.inner.accentColor,
                ),
                _layerPill(
                  filter: AssemblyLayerFilter.outerFrame,
                  label: 'Outer Frame ($outerFrontCount)',
                  dotColor: AssemblyLayer.outerFrame.accentColor,
                ),
                _layerPill(
                  filter: AssemblyLayerFilter.seamCovers,
                  label: 'Seam Covers ($seamCount)',
                  dotColor: AssemblyLayer.seamCovers.accentColor,
                ),
                if (rearCount > 0)
                  _layerPill(
                    filter: AssemblyLayerFilter.rearMount,
                    label: 'Rear & Hangers ($rearCount)',
                    dotColor: const Color(0xFFF472B6),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          // Interactive Color-Coded Assembly Schema Canvas + Pinch-to-Zoom
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final canvasSize =
                    Size(constraints.maxWidth, constraints.maxHeight);

                return ClipRect(
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: Listener(
                          behavior: HitTestBehavior.translucent,
                          onPointerSignal: (event) {
                            if (event is PointerScrollEvent) {
                              final dy = event.scrollDelta.dy;
                              if (dy.abs() > 0.1) {
                                final factor = dy < 0 ? 1.14 : 1 / 1.14;
                                _zoomAroundViewportPoint(
                                  event.localPosition,
                                  factor,
                                );
                              }
                            }
                          },
                          child: MouseRegion(
                            cursor: _hoveredPiece != null
                                ? SystemMouseCursors.click
                                : SystemMouseCursors.grab,
                            onHover: (e) => _queueHover(e.localPosition, canvasSize),
                            onExit: (_) {
                              _cancelPendingHover();
                              if (_hoveredPiece != null) {
                                setState(() {
                                  _hoveredPiece = null;
                                  _animateFocusTransition(
                                    nextHovered: null,
                                    nextSelected: _selectedPiece,
                                  );
                                });
                              }
                            },
                            child: InteractiveViewer(
                              transformationController: _zoomCtrl,
                              minScale: _minZoom,
                              maxScale: _maxZoom,
                              panEnabled: true,
                              scaleEnabled: true,
                              trackpadScrollCausesScale: true,
                              boundaryMargin: const EdgeInsets.all(240),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapUp: (d) {
                                  final hit = _hitTestChildPos(
                                    d.localPosition,
                                    canvasSize,
                                  );
                                  if (hit == null ||
                                      _selectedPiece?.id == hit.id) {
                                    _selectPiece(null);
                                  } else {
                                    _selectPiece(hit);
                                  }
                                },
                                onDoubleTap: _resetZoom,
                                child: Stack(
                                  children: [
                                    _schemaLayer(canvasSize, focusOnly: false),
                                    _schemaLayer(canvasSize, focusOnly: true),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Bottom-left usage hint (clear of zoom bar)
                      Positioned(
                        bottom: 10,
                        left: 12,
                        right: 176,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: IgnorePointer(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF211E1C)
                                    .withValues(alpha: 0.9),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: Colors.white12),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.pinch,
                                    size: 13,
                                    color: Color(0xFFD99B5E),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      'Pinch or scroll to zoom • Click part to inspect in right panel',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color:
                                            Colors.white.withValues(alpha: 0.74),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Bottom-right viewport-centered zoom bar
                      Positioned(
                        bottom: 10,
                        right: 10,
                        child: Card(
                          color:
                              const Color(0xFF231F1D).withValues(alpha: 0.94),
                          margin: EdgeInsets.zero,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Zoom Out',
                                icon: const Icon(Icons.remove, size: 16),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _zoomAroundViewportPoint(
                                  Offset(
                                    canvasSize.width * 0.5,
                                    canvasSize.height * 0.5,
                                  ),
                                  0.8,
                                ),
                              ),
                              InkWell(
                                onTap: _resetZoom,
                                borderRadius: BorderRadius.circular(4),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 4,
                                  ),
                                  child: Text(
                                    '${(_currentZoom * 100).round()}%',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Zoom In',
                                icon: const Icon(Icons.add, size: 16),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _zoomAroundViewportPoint(
                                  Offset(
                                    canvasSize.width * 0.5,
                                    canvasSize.height * 0.5,
                                  ),
                                  1.25,
                                ),
                              ),
                              IconButton(
                                tooltip: 'Fit Schema',
                                icon: const Icon(Icons.fit_screen, size: 16),
                                visualDensity: VisualDensity.compact,
                                onPressed: _resetZoom,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _layerPill({
    required AssemblyLayerFilter filter,
    required String label,
    required Color dotColor,
  }) {
    final selected = _layerFilter == filter;
    return InkWell(
      onTap: () => _transitionToFilter(
        filter,
        preserveCompatibleSelection: true,
      ),
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF3A2D23) : const Color(0xFF26221F),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? const Color(0xFFD99B5E) : Colors.white12,
            width: 1.5,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : Colors.white70,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Right-panel inspector card displaying a clicked [BlowoutPiece]'s plate
/// preview, highlighted element to take, orientation hint, and plate actions.
class BlowoutPieceInspectorCard extends StatelessWidget {
  final AssemblyBlowoutPlan plan;
  final BlowoutPiece piece;
  final Set<String> completedPlates;
  final void Function(String plateKey)? onTogglePlateCompleted;
  final VoidCallback? onClose;

  const BlowoutPieceInspectorCard({
    super.key,
    required this.plan,
    required this.piece,
    this.completedPlates = const {},
    this.onTogglePlateCompleted,
    this.onClose,
  });

  void _openFullPlateInspector(BuildContext context) {
    final plate = plan.plateById[piece.plateId];
    if (plate == null) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1F1C1A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600, maxHeight: 680),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: piece.highlightColor.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: piece.highlightColor),
                      ),
                      child: Text(
                        'Plate P${plate.plateId}',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: piece.highlightColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            piece.title,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            plate.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white60,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: CustomPaint(
                        painter: PlateMiniMapPainter(
                          plate: plate,
                          meshes: plan.meshes,
                          bedSizeMm: plan.bedSizeMm,
                          highlightItemIndex: piece.itemIndex,
                          highlightComponentIndex: piece.componentIndex,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  piece.orientationHint,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final plate = plan.plateById[piece.plateId];
    final plateKey = 'packed_plate_${piece.plateId}';
    final isPrinted = completedPlates.contains(plateKey);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF211E1C),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: piece.highlightColor.withValues(alpha: 0.85),
          width: 1.5,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: piece.highlightColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF3A2D23),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: const Color(0xFFD99B5E)),
                ),
                child: Text(
                  'Take from Plate P${piece.plateId}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFFFFD166),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(
                  horizontal: 7,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: piece.highlightColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  piece.isRearPart ? 'Rear' : piece.layer.label,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: piece.highlightColor,
                  ),
                ),
              ),
              const Spacer(),
              if (onClose != null)
                IconButton(
                  tooltip: 'Clear selection',
                  icon: const Icon(Icons.close, size: 17),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  onPressed: onClose,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            piece.title,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            piece.orientationHint,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: Colors.white.withValues(alpha: 0.78),
            ),
          ),
          if (plate != null) ...[
            const SizedBox(height: 12),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240, maxHeight: 240),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: TweenAnimationBuilder<double>(
                    key: ValueKey(
                      '${piece.plateId}|${piece.itemIndex}|${piece.componentIndex ?? -1}',
                    ),
                    tween: Tween<double>(begin: 0.0, end: 1.0),
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    builder: (context, hiT, _) => CustomPaint(
                      painter: PlateMiniMapPainter(
                        plate: plate,
                        meshes: plan.meshes,
                        bedSizeMm: plan.bedSizeMm,
                        highlightItemIndex: piece.itemIndex,
                        highlightComponentIndex: piece.componentIndex,
                        highlightIntensity: hiT,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              plate.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                color: Colors.white.withValues(alpha: 0.62),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                if (onTogglePlateCompleted != null)
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => onTogglePlateCompleted!(plateKey),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: Icon(
                        isPrinted
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        size: 15,
                        color: isPrinted
                            ? const Color(0xFF4CAF50)
                            : Colors.white60,
                      ),
                      label: Text(
                        isPrinted
                            ? 'P${piece.plateId} Printed'
                            : 'Mark P${piece.plateId}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  ),
                if (onTogglePlateCompleted != null) const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: () => _openFullPlateInspector(context),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text(
                    'Inspect Plate',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// CanvasKit may replay a retained display list on every frame. Keep one
/// resolution-matched raster of the settled scene, invalidated by its painter.
/// Transitions and oversized zooms use the vector scene without loss of detail.
class _AssemblySceneRaster extends ChangeNotifier {
  _AssemblySchemaPainter? _source;
  Size? _size;
  double? _pixelRatio;
  bool? _settled;
  ui.Image? image;
  Timer? _timer;
  int _generation = 0;
  bool _disposed = false;

  void prepare(
    _AssemblySchemaPainter source,
    Size size,
    double pixelRatio, {
    required bool settled,
  }) {
    if (_source != null &&
        !source.shouldRepaint(_source!) &&
        _size == size &&
        _pixelRatio == pixelRatio &&
        _settled == settled) {
      return;
    }
    _source = source;
    _size = size;
    _pixelRatio = pixelRatio;
    _settled = settled;
    final generation = ++_generation;
    _timer?.cancel();
    image?.dispose();
    image = null;
    final width = (size.width * pixelRatio).ceil();
    final height = (size.height * pixelRatio).ceil();
    // Bound the cache to 32 MB; preserve vector fidelity beyond this limit.
    if (!settled ||
        width <= 0 ||
        height <= 0 ||
        width > 4096 ||
        height > 4096 ||
        width * height > 8000000) {
      return;
    }
    // Coalesce resize and wheel/pinch bursts instead of rasterizing every tick.
    _timer = Timer(const Duration(milliseconds: 80), () async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(pixelRatio, pixelRatio);
      source.paintVector(canvas, size);
      final picture = recorder.endRecording();
      try {
        final rendered = await picture.toImage(width, height);
        if (_disposed || generation != _generation) {
          rendered.dispose();
          return;
        }
        image = rendered;
        notifyListeners();
      } finally {
        picture.dispose();
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    image?.dispose();
    image = null;
    super.dispose();
  }
}

enum _PieceStackRole { hidden, context, active }

class _AssemblySchemaPainter extends CustomPainter {
  final AssemblyBlowoutPlan plan;
  final PanelCalculationResult calc;
  final List<BlowoutPiece> allOrderedPieces;
  final AssemblyLayerFilter prevLayerFilter;
  final AssemblyLayerFilter layerFilter;
  final double transitionT;
  final double scale;
  final double ox;
  final double oy;
  final double zoom;
  final Map<String, double> fromFocusWeights;
  final Map<String, double> toFocusWeights;
  final double focusT;
  final bool focusOnly;
  final bool showGluePoints;
  final _AssemblySceneRaster? raster;

  _AssemblySchemaPainter({
    required this.plan,
    required this.calc,
    required this.allOrderedPieces,
    required this.prevLayerFilter,
    required this.layerFilter,
    required this.transitionT,
    required this.scale,
    required this.ox,
    required this.oy,
    required this.zoom,
    required this.fromFocusWeights,
    required this.toFocusWeights,
    required this.focusT,
    required this.focusOnly,
    required this.showGluePoints,
    this.raster,
  }) : super(repaint: raster);

  double _focusWeightFor(String id) {
    final f = fromFocusWeights[id] ?? 0.0;
    final t = toFocusWeights[id] ?? 0.0;
    return (f + (t - f) * focusT).clamp(0.0, 1.0);
  }

  static _PieceStackRole _roleFor(BlowoutPiece p, AssemblyLayerFilter f) {
    if (f.includesPiece(p)) return _PieceStackRole.active;
    if (f.includesLowerContextPiece(p)) return _PieceStackRole.context;
    return _PieceStackRole.hidden;
  }

  Offset _toPx(Offset mm) => Offset(ox + mm.dx * scale, oy + mm.dy * scale);

  Rect _rectToPx(Rect mm) => Rect.fromLTRB(
        ox + mm.left * scale,
        oy + mm.top * scale,
        ox + mm.right * scale,
        oy + mm.bottom * scale,
      );

  @override
  void paint(Canvas canvas, Size size) {
    final image = raster?.image;
    if (image != null) {
      canvas.drawImageRect(
        image,
        // Exclude the fractional-pixel padding introduced by ceil(), so the
        // cached geometry aligns exactly with vector highlights and hit tests.
        Rect.fromLTWH(0, 0, size.width * raster!._pixelRatio!,
            size.height * raster!._pixelRatio!),
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.low,
      );
      return;
    }
    paintVector(canvas, size);
  }

  void paintVector(Canvas canvas, Size size) {
    final invZoom = 1.0 / math.max(0.7, zoom);
    final labelInvScale = 1.0 / math.pow(math.max(1.0, zoom), 0.72);

    if (!focusOnly) {
      // 1. Subtle architectural blueprint grid
      final bgGrid = Paint()
        ..color = Colors.white.withValues(alpha: 0.028)
        ..strokeWidth = 1.0 * invZoom;
      const gridStepPx = 32.0;
      for (var x = 0.0; x < size.width; x += gridStepPx) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), bgGrid);
      }
      for (var y = 0.0; y < size.height; y += gridStepPx) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), bgGrid);
      }

      // 2. Assembled Kumiko Panel Blueprint Backdrop (true triangular lattice!)
      final panelRectPx = _rectToPx(
        Rect.fromLTWH(0, 0, plan.panelWidthMm, plan.panelHeightMm),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(panelRectPx, const Radius.circular(3)),
        Paint()..color = const Color(0xFF1A1715),
      );

      // Draw the exact Kumiko triangular lattice cells underneath!
      final triPath = Path();
      for (final cell in plan.grid.cells) {
        final v0 = _toPx(cell.outlineVertices[0]);
        final v1 = _toPx(cell.outlineVertices[1]);
        final v2 = _toPx(cell.outlineVertices[2]);
        triPath
          ..moveTo(v0.dx, v0.dy)
          ..lineTo(v1.dx, v1.dy)
          ..lineTo(v2.dx, v2.dy)
          ..close();
      }
      canvas.drawPath(
        triPath,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.08)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9 * invZoom,
      );

      // Faint subpanel seam lines inside the blueprint (always helpful reference)
      final colW = plan.grid.colWidthMm;
      final pitch = calc.config.pitchMm;
      final slotLinePaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.14)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1 * invZoom;
      for (final slot in calc.subpanels) {
        final sr = _rectToPx(Rect.fromLTWH(
          slot.startTriCol * colW,
          slot.startTriRow * pitch,
          slot.triCols * colW,
          slot.triRows * pitch,
        ));
        canvas.drawRect(sr, slotLinePaint);
      }

      // Crisp outer boundary of the inner Kumiko panel
      canvas.drawRect(
        panelRectPx,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.22)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2 * invZoom,
      );

      // Optional subtle header label for Rear & Hangers view (cross-fades smoothly)
      final rearFrom = prevLayerFilter == AssemblyLayerFilter.rearMount ? 1.0 : 0.0;
      final rearTo = layerFilter == AssemblyLayerFilter.rearMount ? 1.0 : 0.0;
      final rearAlpha = rearFrom + (rearTo - rearFrom) * transitionT;
      if (rearAlpha > 0.02) {
        final rearTp = TextPainter(
          text: TextSpan(
            text: 'REAR VIEW (PANEL FACE-DOWN)',
            style: TextStyle(
              fontSize: 10.5 * labelInvScale,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              color: Colors.white.withValues(alpha: 0.26 * rearAlpha),
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        rearTp.paint(
          canvas,
          Offset(
            panelRectPx.center.dx - rearTp.width * 0.5,
            panelRectPx.center.dy - rearTp.height * 0.5,
          ),
        );
      }
    }

    // 3. Pure smooth crossfade between stack layers (zero sliding/displacement):
    //    - Lower-layer pieces crossfade cleanly between vivid color and muted gray
    //    - Entering/exiting pieces crossfade in place via opacity
    final mmPerScreenPx = 1.0 / math.max(0.15, scale * math.max(0.7, zoom));
    final t = transitionT.clamp(0.0, 1.0);

    final contextDrawQueue = <({BlowoutPiece piece, double opacity, double activeWeight})>[];
    final activeDrawQueue = <({BlowoutPiece piece, double opacity, double activeWeight, double badgeAlpha, double focusWeight})>[];
    final focusedDrawQueue = <({BlowoutPiece piece, double opacity, double activeWeight, double badgeAlpha, double focusWeight})>[];

    for (final piece in allOrderedPieces) {
      final fromRole = _roleFor(piece, prevLayerFilter);
      final toRole = _roleFor(piece, layerFilter);
      if (fromRole == _PieceStackRole.hidden && toRole == _PieceStackRole.hidden) {
        continue;
      }

      double opacity;
      double activeWeight;
      double badgeAlpha;

      if (fromRole == toRole) {
        opacity = 1.0;
        activeWeight = toRole == _PieceStackRole.active ? 1.0 : 0.0;
        badgeAlpha = toRole == _PieceStackRole.active ? 1.0 : 0.0;
      } else if (fromRole == _PieceStackRole.hidden &&
          toRole == _PieceStackRole.active) {
        opacity = t;
        activeWeight = 1.0;
        badgeAlpha = t;
      } else if (fromRole == _PieceStackRole.active &&
          toRole == _PieceStackRole.hidden) {
        opacity = 1.0 - t;
        activeWeight = 1.0;
        badgeAlpha = 1.0 - t;
      } else if (fromRole == _PieceStackRole.active &&
          toRole == _PieceStackRole.context) {
        opacity = 1.0;
        activeWeight = 1.0 - t;
        badgeAlpha = 1.0 - t;
      } else if (fromRole == _PieceStackRole.context &&
          toRole == _PieceStackRole.active) {
        opacity = 1.0;
        activeWeight = t;
        badgeAlpha = t;
      } else if (fromRole == _PieceStackRole.hidden &&
          toRole == _PieceStackRole.context) {
        opacity = t;
        activeWeight = 0.0;
        badgeAlpha = 0.0;
      } else {
        // context -> hidden
        opacity = 1.0 - t;
        activeWeight = 0.0;
        badgeAlpha = 0.0;
      }

      if (opacity <= 0.01) continue;

      final isTargetActive = toRole == _PieceStackRole.active;
      final focusWeight = isTargetActive ? _focusWeightFor(piece.id) : 0.0;
      if (focusOnly && focusWeight <= 0.01) continue;

      if (toRole == _PieceStackRole.context ||
          (toRole == _PieceStackRole.hidden &&
              fromRole == _PieceStackRole.context)) {
        contextDrawQueue.add((
          piece: piece,
          opacity: opacity,
          activeWeight: activeWeight,
        ));
      } else if (focusWeight > 0.01) {
        focusedDrawQueue.add((
          piece: piece,
          opacity: opacity,
          activeWeight: activeWeight,
          badgeAlpha: badgeAlpha,
          focusWeight: focusWeight,
        ));
      } else {
        activeDrawQueue.add((
          piece: piece,
          opacity: opacity,
          activeWeight: activeWeight,
          badgeAlpha: badgeAlpha,
          focusWeight: 0.0,
        ));
      }
    }

    // Paint less-focused (fading out) pieces beneath more-focused (fading in) pieces
    focusedDrawQueue.sort((a, b) => a.focusWeight.compareTo(b.focusWeight));

    canvas.save();
    canvas.translate(ox, oy);
    canvas.scale(scale, scale);

    for (final item in contextDrawQueue) {
      _drawAnimatedCadPieceMm(
        canvas,
        item.piece,
        focusWeight: 0.0,
        opacity: item.opacity,
        activeWeight: item.activeWeight,
        mmPerScreenPx: mmPerScreenPx,
      );
    }

    for (final item in activeDrawQueue) {
      _drawAnimatedCadPieceMm(
        canvas,
        item.piece,
        focusWeight: 0.0,
        opacity: item.opacity,
        activeWeight: item.activeWeight,
        mmPerScreenPx: mmPerScreenPx,
      );
    }

    for (final item in focusedDrawQueue) {
      _drawAnimatedCadPieceMm(
        canvas,
        item.piece,
        focusWeight: item.focusWeight,
        opacity: item.opacity,
        activeWeight: item.activeWeight,
        mmPerScreenPx: mmPerScreenPx,
      );
    }

    canvas.restore();

    // Optional red super-glue dots along horizontal row seams (Step 3 front views)
    final pitch = calc.config.pitchMm;
    final colW = plan.grid.colWidthMm;
    final glueFrom = !focusOnly && showGluePoints &&
            calc.nRows > 1 &&
            (prevLayerFilter == AssemblyLayerFilter.outerFrame ||
                prevLayerFilter == AssemblyLayerFilter.inner)
        ? 1.0
        : 0.0;
    final glueTo = !focusOnly && showGluePoints &&
            calc.nRows > 1 &&
            (layerFilter == AssemblyLayerFilter.outerFrame ||
                layerFilter == AssemblyLayerFilter.inner)
        ? 1.0
        : 0.0;
    final glueAlpha = glueFrom + (glueTo - glueFrom) * t;
    if (glueAlpha > 0.02) {
      final dotR = (4.5 * invZoom).clamp(2.2, 6.0);
      final glueFill = Paint()
        ..color = const Color(0xFFFF4D6D).withValues(alpha: glueAlpha);
      final glueRing = Paint()
        ..color = Colors.white.withValues(alpha: glueAlpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4 * invZoom;
      for (var r = 1; r < calc.nRows; r++) {
        final seamY = r * calc.maxSubpanelRows * pitch;
        for (var c = 1; c < calc.config.widthTriangles; c++) {
          final pt = _toPx(Offset(c * colW, seamY));
          canvas.drawCircle(pt, dotR, glueFill);
          canvas.drawCircle(pt, dotR, glueRing);
        }
      }
    }

    // 4. Draw crisp scale-compensated piece labels ONLY on hover/selection
    //    (smoothly crossfading in/out with focusWeight so resting CAD geometry
    //    stays 100% unobstructed)
    for (final item in focusedDrawQueue) {
      final labelAlpha = item.focusWeight * item.badgeAlpha;
      if (labelAlpha <= 0.02) continue;
      _drawPieceBadge(
        canvas,
        item.piece,
        col: item.piece.highlightColor,
        alpha: labelAlpha,
        invZoom: invZoom,
        labelInvScale: labelInvScale,
      );
    }
  }

  /// Renders a CAD piece smoothly interpolated between muted grayed-out lower
  /// stack context (`activeWeight = 0.0`) and vivid active color
  /// (`activeWeight = 1.0`), with animated hover/selection highlight border
  /// (`focusWeight`) and pure in-place crossfade (`opacity`) while guaranteeing
  /// ZERO internal triangle wireframe lines!
  void _drawAnimatedCadPieceMm(
    Canvas canvas,
    BlowoutPiece piece, {
    required double focusWeight,
    required double opacity,
    required double activeWeight,
    required double mmPerScreenPx,
  }) {
    final col = piece.highlightColor;
    final fw = focusWeight.clamp(0.0, 1.0);
    final path = piece.meshPathMm;
    final aw = activeWeight.clamp(0.0, 1.0);

    final needsLayer = opacity < 0.995;

    if (needsLayer) {
      final pad = (4.0 + 8.0 * fw) * mmPerScreenPx;
      final layerBounds = piece.assembledBoundsMm.inflate(pad);
      canvas.saveLayer(
        layerBounds,
        Paint()..color = Colors.white.withValues(alpha: opacity.clamp(0.0, 1.0)),
      );
    }

    // 1. Animated luminous halo glow behind focused active CAD silhouette
    if (fw > 0.01 && aw > 0.05) {
      canvas.drawPath(
        path,
        Paint()
          ..color = col.withValues(alpha: 0.68 * aw * fw)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (2.0 + 4.8 * fw) * mmPerScreenPx
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // 2. Animated outer contour drawn UNDERNEATH the opaque fill (interpolates
    //    smoothly between muted context hairline, dark separation, and luminous
    //    white highlight border on hover/selection)
    final contextStrokeColor = const Color(0xFFCBD5E1).withValues(alpha: 0.28);
    final activeStrokeColor = Color.lerp(
      const Color(0xFF141211).withValues(alpha: 0.90),
      Colors.white.withValues(alpha: 0.96),
      fw,
    )!;
    final strokeColor = Color.lerp(contextStrokeColor, activeStrokeColor, aw)!;
    final activeStrokeW = 1.8 + 0.95 * fw;
    final strokeW = (1.2 + (activeStrokeW - 1.2) * aw) * mmPerScreenPx;

    canvas.drawPath(
      path,
      Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true,
    );

    // 3. Solid opaque CAD fill on top — completely occludes internal mesh edges
    final contextFillColor = Color.lerp(
      const Color(0xFF1A1715),
      const Color(0xFF9CA3AF),
      0.20,
    )!;
    final activeFillColor = Color.lerp(
      Color.lerp(const Color(0xFF1A1715), col, 0.90)!,
      col,
      fw,
    )!;
    final fillColor = Color.lerp(contextFillColor, activeFillColor, aw)!;

    canvas.drawPath(
      path,
      Paint()
        ..color = fillColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );

    if (needsLayer) {
      canvas.restore();
    }
  }

  void _drawPieceBadge(
    Canvas canvas,
    BlowoutPiece piece, {
    required Color col,
    required double alpha,
    required double invZoom,
    required double labelInvScale,
  }) {
    final a = alpha.clamp(0.0, 1.0);
    if (a <= 0.02) return;

    final text = '${piece.shortLabel} · ${piece.plateBadge}';
    final fontSize = 9.8 * labelInvScale;
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w800,
          color: Colors.white.withValues(alpha: a),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    final padX = 6.0 * labelInvScale;
    final padY = 2.6 * labelInvScale;
    final dotR = 2.6 * labelInvScale;
    final dotGap = dotR * 2 + 3.6 * labelInvScale;
    final pillW = tp.width + padX * 2 + dotGap;
    final pillH = tp.height + padY * 2;
    final centerPx = _toPx(piece.labelAnchorMm);
    final pillRect = Rect.fromCenter(
      center: centerPx,
      width: pillW,
      height: pillH,
    );
    final rrect = RRect.fromRectAndRadius(
      pillRect,
      Radius.circular(4.8 * labelInvScale),
    );

    canvas.drawRRect(
      rrect,
      Paint()..color = const Color(0xFF141211).withValues(alpha: 0.92 * a),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = col.withValues(alpha: 0.92 * a)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2 * invZoom,
    );
    canvas.drawCircle(
      Offset(pillRect.left + padX + dotR, pillRect.center.dy),
      dotR,
      Paint()..color = col.withValues(alpha: a),
    );

    tp.paint(
      canvas,
      Offset(
        pillRect.left + padX + dotGap,
        pillRect.top + padY,
      ),
    );
  }

  @override
  bool shouldRepaint(covariant _AssemblySchemaPainter old) =>
      old.plan != plan ||
      old.calc != calc ||
      old.allOrderedPieces != allOrderedPieces ||
      old.prevLayerFilter != prevLayerFilter ||
      old.layerFilter != layerFilter ||
      old.transitionT != transitionT ||
      old.scale != scale ||
      old.ox != ox ||
      old.oy != oy ||
      old.zoom != zoom ||
      old.fromFocusWeights != fromFocusWeights ||
      old.toFocusWeights != toFocusWeights ||
      old.focusT != focusT ||
      old.focusOnly != focusOnly ||
      old.showGluePoints != showGluePoints;
}
