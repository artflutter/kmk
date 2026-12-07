import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../engine/assembly_blowout_builder.dart';
import '../engine/mesh_builder.dart';
import '../engine/panel_calculator.dart';
import 'plate_minimap_painter.dart';

/// Interactive Color-Coded Assembly Schema with:
/// - True assembled Kumiko panel blueprint (real triangular grid + fitted rings)
/// - Every individual physical part highlighted in its own distinct color
/// - Layer tabs: All Front · Inner · Outer Frame · Seam Covers · Rear & Hangers
/// - Smooth pinch-to-zoom (touch & trackpad), pan, cursor-centered wheel zoom,
///   and viewport-centered zoom controls
/// - Hovering or tapping any colored part shows a floating popover with its
///   exact packed plate number (P#) and a live mini build-plate preview.
class AssemblyBlowoutView extends StatefulWidget {
  final AssemblyBlowoutPlan plan;
  final PanelCalculationResult calc;
  final AssemblyLayerFilter initialLayer;
  final bool showGluePoints;
  final bool focusRearParts;
  final Set<String> completedPlates;
  final void Function(String plateKey)? onTogglePlateCompleted;

  const AssemblyBlowoutView({
    super.key,
    required this.plan,
    required this.calc,
    this.initialLayer = AssemblyLayerFilter.all,
    this.showGluePoints = false,
    this.focusRearParts = false,
    this.completedPlates = const {},
    this.onTogglePlateCompleted,
  });

  @override
  State<AssemblyBlowoutView> createState() => _AssemblyBlowoutViewState();
}

class _AssemblyBlowoutViewState extends State<AssemblyBlowoutView> {
  static const double _minZoom = 0.7;
  static const double _maxZoom = 8.0;

  late AssemblyLayerFilter _layerFilter;
  BlowoutPiece? _hoveredPiece;
  BlowoutPiece? _pinnedPiece;
  Offset? _hoverLocalPos;
  Offset? _pinnedLocalPos;
  bool _pointerOverPopover = false;
  double _currentZoom = 1.0;

  final TransformationController _zoomCtrl = TransformationController();

  @override
  void initState() {
    super.initState();
    _layerFilter = _resolveInitialFilter(
      widget.initialLayer,
      widget.focusRearParts,
    );
    _zoomCtrl.addListener(_onZoomChanged);
  }

  AssemblyLayerFilter _resolveInitialFilter(
    AssemblyLayerFilter initial,
    bool focusRear,
  ) {
    if (focusRear) return AssemblyLayerFilter.rearMount;
    return initial;
  }

  void _onZoomChanged() {
    final nextZoom = _zoomCtrl.value.getMaxScaleOnAxis().clamp(_minZoom, _maxZoom);
    if ((nextZoom - _currentZoom).abs() >= 0.01 && mounted) {
      setState(() => _currentZoom = nextZoom);
    }
  }

  @override
  void didUpdateWidget(covariant AssemblyBlowoutView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialLayer != widget.initialLayer ||
        oldWidget.focusRearParts != widget.focusRearParts) {
      _layerFilter = _resolveInitialFilter(
        widget.initialLayer,
        widget.focusRearParts,
      );
      _hoveredPiece = null;
      _pinnedPiece = null;
      _zoomCtrl.value = Matrix4.identity();
    }
    if (oldWidget.plan != widget.plan) {
      _hoveredPiece = null;
      _pinnedPiece = null;
      _zoomCtrl.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _zoomCtrl.removeListener(_onZoomChanged);
    _zoomCtrl.dispose();
    super.dispose();
  }

  List<BlowoutPiece> get _visiblePieces =>
      widget.plan.piecesForLayer(_layerFilter);

  BlowoutPiece? get _activePiece => _pinnedPiece ?? _hoveredPiece;

  ({double scale, double ox, double oy, Rect bounds}) _computeViewport(
    Size size,
  ) {
    final bounds = widget.plan.sceneBoundsFor(_layerFilter);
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

  Offset _childToViewport(Offset childPos) =>
      MatrixUtils.transformPoint(_zoomCtrl.value, childPos);

  Offset _childToSceneMm(Offset childPos, Size canvasSize) {
    final vp = _computeViewport(canvasSize);
    return Offset(
      (childPos.dx - vp.ox) / vp.scale,
      (childPos.dy - vp.oy) / vp.scale,
    );
  }

  BlowoutPiece? _hitTestChildPos(Offset childPos, Size canvasSize) {
    final vp = _computeViewport(canvasSize);
    final ptMm = _childToSceneMm(childPos, canvasSize);
    final ordered = _paintOrder(_visiblePieces);
    final effectivePxPerMm = vp.scale * _currentZoom;
    final slopMm = (6.0 / math.max(0.25, effectivePxPerMm)).clamp(1.2, 8.0);

    // Reverse paint order so topmost visible pieces (e.g. seams on top of inner) win!
    for (var i = ordered.length - 1; i >= 0; i--) {
      final p = ordered[i];
      if (p.containsPointMm(ptMm, toleranceMm: 0.0)) return p;
    }
    for (var i = ordered.length - 1; i >= 0; i--) {
      final p = ordered[i];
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

  void _openFullPlateInspector(BlowoutPiece piece) {
    final plate = widget.plan.plateById[piece.plateId];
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
                          meshes: widget.plan.meshes,
                          bedSizeMm: widget.plan.bedSizeMm,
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
    final allFrontCount = widget.plan.countForFilter(AssemblyLayerFilter.all);
    final innerCount = widget.plan.countForFilter(AssemblyLayerFilter.inner);
    final outerFrontCount =
        widget.plan.countForFilter(AssemblyLayerFilter.outerFrame);
    final seamCount =
        widget.plan.countForFilter(AssemblyLayerFilter.seamCovers);
    final rearCount =
        widget.plan.countForFilter(AssemblyLayerFilter.rearMount);
    final visible = _paintOrder(_visiblePieces);
    final active = _activePiece;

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
                final vp = _computeViewport(canvasSize);
                final popoverAnchor = _pinnedPiece != null
                    ? _pinnedLocalPos
                    : _hoverLocalPos;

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
                            onHover: (e) {
                              if (_pointerOverPopover) return;
                              final childPos = _viewportToChild(e.localPosition);
                              final hit = _hitTestChildPos(childPos, canvasSize);
                              if (hit != _hoveredPiece ||
                                  (hit != null && _pinnedPiece == null)) {
                                setState(() {
                                  _hoveredPiece = hit;
                                  _hoverLocalPos = e.localPosition;
                                });
                              }
                            },
                            onExit: (_) {
                              if (_hoveredPiece != null &&
                                  !_pointerOverPopover) {
                                setState(() => _hoveredPiece = null);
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
                                  final vpPos =
                                      _childToViewport(d.localPosition);
                                  setState(() {
                                    if (hit == null) {
                                      _pinnedPiece = null;
                                      _pinnedLocalPos = null;
                                    } else if (_pinnedPiece?.id == hit.id) {
                                      _pinnedPiece = null;
                                      _pinnedLocalPos = null;
                                    } else {
                                      _pinnedPiece = hit;
                                      _pinnedLocalPos = vpPos;
                                    }
                                  });
                                },
                                onDoubleTap: _resetZoom,
                                child: CustomPaint(
                                  size: canvasSize,
                                  painter: _AssemblySchemaPainter(
                                    plan: widget.plan,
                                    calc: widget.calc,
                                    visiblePieces: visible,
                                    layerFilter: _layerFilter,
                                    scale: vp.scale,
                                    ox: vp.ox,
                                    oy: vp.oy,
                                    zoom: _currentZoom,
                                    hoveredId: _hoveredPiece?.id,
                                    pinnedId: _pinnedPiece?.id,
                                    showGluePoints: widget.showGluePoints,
                                  ),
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
                                      'Pinch or scroll to zoom • Hover/tap part for plate preview',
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
                      // Floating Hover / Pinned Plate Preview Popover
                      if (active != null && popoverAnchor != null)
                        _buildPositionedPopover(
                          piece: active,
                          anchor: popoverAnchor,
                          viewport: canvasSize,
                          isPinned: _pinnedPiece?.id == active.id,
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
      onTap: () => setState(() {
        _layerFilter = filter;
        _hoveredPiece = null;
        _pinnedPiece = null;
        _zoomCtrl.value = Matrix4.identity();
      }),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF3A2D23) : const Color(0xFF26221F),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? const Color(0xFFD99B5E) : Colors.white12,
            width: selected ? 1.5 : 1.0,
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
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : Colors.white70,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPositionedPopover({
    required BlowoutPiece piece,
    required Offset anchor,
    required Size viewport,
    required bool isPinned,
  }) {
    const popW = 264.0;
    const popH = 356.0;
    const gap = 18.0;

    var left = anchor.dx + gap;
    if (left + popW > viewport.width - 10) {
      left = anchor.dx - popW - gap;
    }
    left = left.clamp(10.0, math.max(10.0, viewport.width - popW - 10));

    var top = anchor.dy - popH * 0.35;
    top = top.clamp(10.0, math.max(10.0, viewport.height - popH - 10));

    final plate = widget.plan.plateById[piece.plateId];
    final plateKey = 'packed_plate_${piece.plateId}';
    final isPrinted = widget.completedPlates.contains(plateKey);

    final card = Material(
      color: Colors.transparent,
      child: MouseRegion(
        onEnter: (_) => _pointerOverPopover = true,
        onExit: (_) {
          _pointerOverPopover = false;
          if (_pinnedPiece == null && mounted) {
            setState(() => _hoveredPiece = null);
          }
        },
        child: Container(
          width: popW,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF211E1C),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isPinned
                  ? const Color(0xFFFFD166)
                  : piece.highlightColor.withValues(alpha: 0.9),
              width: 1.6,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.65),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: piece.highlightColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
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
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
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
                  if (isPinned)
                    InkWell(
                      onTap: () => setState(() {
                        _pinnedPiece = null;
                        _pinnedLocalPos = null;
                      }),
                      child: const Icon(Icons.close, size: 16),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                piece.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                piece.orientationHint,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.3,
                  color: Colors.white.withValues(alpha: 0.72),
                ),
              ),
              const SizedBox(height: 8),
              if (plate != null) ...[
                Center(
                  child: SizedBox(
                    width: 190,
                    height: 190,
                    child: CustomPaint(
                      painter: PlateMiniMapPainter(
                        plate: plate,
                        meshes: widget.plan.meshes,
                        bedSizeMm: widget.plan.bedSizeMm,
                        highlightItemIndex: piece.itemIndex,
                        highlightComponentIndex: piece.componentIndex,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  plate.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    color: Colors.white.withValues(alpha: 0.58),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (widget.onTogglePlateCompleted != null)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () =>
                              widget.onTogglePlateCompleted!(plateKey),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          icon: Icon(
                            isPrinted
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            size: 14,
                            color: isPrinted
                                ? const Color(0xFF4CAF50)
                                : Colors.white60,
                          ),
                          label: Text(
                            isPrinted
                                ? 'P${piece.plateId} Printed'
                                : 'Mark P${piece.plateId}',
                            style: const TextStyle(fontSize: 10),
                          ),
                        ),
                      ),
                    if (widget.onTogglePlateCompleted != null)
                      const SizedBox(width: 6),
                    FilledButton.tonal(
                      onPressed: () => _openFullPlateInspector(piece),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: const Text(
                        'Inspect Plate',
                        style: TextStyle(fontSize: 10),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );

    return Positioned(
      left: left,
      top: top,
      child: isPinned ? card : IgnorePointer(child: card),
    );
  }
}

class _AssemblySchemaPainter extends CustomPainter {
  final AssemblyBlowoutPlan plan;
  final PanelCalculationResult calc;
  final List<BlowoutPiece> visiblePieces;
  final AssemblyLayerFilter layerFilter;
  final double scale;
  final double ox;
  final double oy;
  final double zoom;
  final String? hoveredId;
  final String? pinnedId;
  final bool showGluePoints;

  _AssemblySchemaPainter({
    required this.plan,
    required this.calc,
    required this.visiblePieces,
    required this.layerFilter,
    required this.scale,
    required this.ox,
    required this.oy,
    required this.zoom,
    required this.hoveredId,
    required this.pinnedId,
    required this.showGluePoints,
  });

  Offset _toPx(Offset mm) => Offset(ox + mm.dx * scale, oy + mm.dy * scale);

  Rect _rectToPx(Rect mm) => Rect.fromLTRB(
        ox + mm.left * scale,
        oy + mm.top * scale,
        ox + mm.right * scale,
        oy + mm.bottom * scale,
      );

  @override
  void paint(Canvas canvas, Size size) {
    final invZoom = 1.0 / math.max(0.7, zoom);
    final labelInvScale = 1.0 / math.pow(math.max(1.0, zoom), 0.72);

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
        ..color = Colors.white.withValues(
          alpha: layerFilter == AssemblyLayerFilter.seamCovers ? 0.12 : 0.08,
        )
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

    // Optional subtle header label for Rear & Hangers view
    if (layerFilter == AssemblyLayerFilter.rearMount) {
      final rearTp = TextPainter(
        text: TextSpan(
          text: 'REAR VIEW (PANEL FACE-DOWN)',
          style: TextStyle(
            fontSize: 10.5 * labelInvScale,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.2,
            color: Colors.white.withValues(alpha: 0.26),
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

    // 3. Draw every individual color-coded part (focused piece painted last!)
    final focusedPieces = <BlowoutPiece>[];
    for (final piece in visiblePieces) {
      if (piece.id == hoveredId || piece.id == pinnedId) {
        focusedPieces.add(piece);
      } else {
        _drawPiece(
          canvas,
          piece,
          isFocus: false,
          invZoom: invZoom,
          labelInvScale: labelInvScale,
        );
      }
    }

    // Optional red super-glue dots along horizontal row seams (Step 3 front views)
    final showGlueHere = showGluePoints &&
        calc.nRows > 1 &&
        (layerFilter == AssemblyLayerFilter.outerFrame ||
            layerFilter == AssemblyLayerFilter.inner);
    if (showGlueHere) {
      final dotR = (4.5 * invZoom).clamp(2.2, 6.0);
      final glueFill = Paint()..color = const Color(0xFFFF4D6D);
      final glueRing = Paint()
        ..color = Colors.white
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

    for (final piece in focusedPieces) {
      _drawPiece(
        canvas,
        piece,
        isFocus: true,
        invZoom: invZoom,
        labelInvScale: labelInvScale,
      );
    }
  }

  void _drawPiece(
    Canvas canvas,
    BlowoutPiece piece, {
    required bool isFocus,
    required double invZoom,
    required double labelInvScale,
  }) {
    final hasAnyFocus = hoveredId != null || pinnedId != null;
    final col = piece.highlightColor;
    final dimFactor = (!hasAnyFocus || isFocus) ? 1.0 : 0.35;

    switch (piece.shape) {
      case BlowoutPieceShape.polygon:
        _drawPolygonPiece(
          canvas,
          piece,
          col: col,
          isFocus: isFocus,
          dimFactor: dimFactor,
          invZoom: invZoom,
        );
      case BlowoutPieceShape.seamRibbon:
        _drawSeamRibbonPiece(
          canvas,
          piece,
          col: col,
          isFocus: isFocus,
          dimFactor: dimFactor,
          invZoom: invZoom,
        );
      case BlowoutPieceShape.meshPart:
        _drawMeshPartPiece(
          canvas,
          piece,
          col: col,
          isFocus: isFocus,
          dimFactor: dimFactor,
          invZoom: invZoom,
        );
    }

    // Compact color-coded badge (`P#` or `TL · P#`)
    _drawPieceBadge(
      canvas,
      piece,
      col: col,
      isFocus: isFocus,
      dimFactor: dimFactor,
      invZoom: invZoom,
      labelInvScale: labelInvScale,
    );
  }

  void _drawPolygonPiece(
    Canvas canvas,
    BlowoutPiece piece, {
    required Color col,
    required bool isFocus,
    required double dimFactor,
    required double invZoom,
  }) {
    if (piece.polygonMm.length < 3) return;
    final path = Path();
    final first = _toPx(piece.polygonMm.first);
    path.moveTo(first.dx, first.dy);
    for (var i = 1; i < piece.polygonMm.length; i++) {
      final pt = _toPx(piece.polygonMm[i]);
      path.lineTo(pt.dx, pt.dy);
    }
    path.close();

    // Soft glow behind focused piece
    if (isFocus) {
      canvas.drawPath(
        path,
        Paint()
          ..color = col.withValues(alpha: 0.45)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7.0 * invZoom
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }

    // Translucent tinted body so underlying Kumiko triangular grid stays visible
    final fillAlpha = piece.layer == AssemblyLayer.inner
        ? (isFocus ? 0.46 : 0.28 * dimFactor)
        : (isFocus ? 0.62 : 0.38 * dimFactor);
    canvas.drawPath(
      path,
      Paint()
        ..color = col.withValues(alpha: fillAlpha)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );

    // Subtle colored triangular grid accent inside inner subpanels
    if (piece.layer == AssemblyLayer.inner) {
      canvas.save();
      canvas.clipPath(path);
      final accentTri = Path();
      final slotBounds = piece.assembledBoundsMm;
      for (final cell in plan.grid.cells) {
        if (!slotBounds.overlaps(cell.bounds)) continue;
        final v0 = _toPx(cell.outlineVertices[0]);
        final v1 = _toPx(cell.outlineVertices[1]);
        final v2 = _toPx(cell.outlineVertices[2]);
        accentTri
          ..moveTo(v0.dx, v0.dy)
          ..lineTo(v1.dx, v1.dy)
          ..lineTo(v2.dx, v2.dy)
          ..close();
      }
      canvas.drawPath(
        accentTri,
        Paint()
          ..color = col.withValues(alpha: isFocus ? 0.55 : 0.28 * dimFactor)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9 * invZoom,
      );
      canvas.restore();
    }

    // Crisp colored outline
    canvas.drawPath(
      path,
      Paint()
        ..color = isFocus
            ? Colors.white.withValues(alpha: 0.96)
            : col.withValues(alpha: 0.92 * dimFactor)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (isFocus ? 2.6 : 1.7) * invZoom
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true,
    );
  }

  void _drawSeamRibbonPiece(
    Canvas canvas,
    BlowoutPiece piece, {
    required Color col,
    required bool isFocus,
    required double dimFactor,
    required double invZoom,
  }) {
    if (piece.polylineMm.length < 2) return;
    final path = Path();
    final first = _toPx(piece.polylineMm.first);
    path.moveTo(first.dx, first.dy);
    for (var i = 1; i < piece.polylineMm.length; i++) {
      final pt = _toPx(piece.polylineMm[i]);
      path.lineTo(pt.dx, pt.dy);
    }

    final strokePx = math.max(4.5 * invZoom, piece.ribbonWidthMm * scale);

    if (isFocus) {
      canvas.drawPath(
        path,
        Paint()
          ..color = col.withValues(alpha: 0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokePx + 6.0 * invZoom
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }

    // Dark outline casing so seam pops cleanly over subpanels
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFF141211).withValues(alpha: 0.92 * dimFactor)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokePx + 2.6 * invZoom
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true,
    );

    // Vibrant colored seam strip
    canvas.drawPath(
      path,
      Paint()
        ..color = col.withValues(alpha: isFocus ? 1.0 : 0.90 * dimFactor)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokePx
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true,
    );

    // Crisp bright center highlight when focused
    if (isFocus) {
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1.2 * invZoom, strokePx * 0.25)
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  void _drawMeshPartPiece(
    Canvas canvas,
    BlowoutPiece piece, {
    required Color col,
    required bool isFocus,
    required double dimFactor,
    required double invZoom,
  }) {
    final rectPx = _rectToPx(piece.assembledBoundsMm);
    final rrect = RRect.fromRectAndRadius(rectPx, Radius.circular(5 * invZoom));

    if (isFocus) {
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = col.withValues(alpha: 0.4)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6.0 * invZoom
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = col.withValues(alpha: isFocus ? 0.26 : 0.14 * dimFactor),
    );

    final mesh = plan.meshes[piece.meshKey];
    if (mesh != null && !mesh.isEmpty) {
      _drawMeshSilhouette(
        canvas: canvas,
        mesh: mesh,
        componentIndex: piece.componentIndex,
        targetRectPx: rectPx.deflate(math.min(4.0 * invZoom, rectPx.shortestSide * 0.14)),
        fillColor: col.withValues(alpha: isFocus ? 0.96 : 0.82 * dimFactor),
        strokeColor: Colors.white.withValues(alpha: isFocus ? 0.7 : 0.18 * dimFactor),
        invZoom: invZoom,
      );
    }

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = isFocus
            ? Colors.white.withValues(alpha: 0.95)
            : col.withValues(alpha: 0.85 * dimFactor)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (isFocus ? 2.2 : 1.3) * invZoom,
    );
  }

  void _drawPieceBadge(
    Canvas canvas,
    BlowoutPiece piece, {
    required Color col,
    required bool isFocus,
    required double dimFactor,
    required double invZoom,
    required double labelInvScale,
  }) {
    final rectPx = _rectToPx(piece.assembledBoundsMm);
    final widthZoomPx = rectPx.width * zoom;
    final heightZoomPx = rectPx.height * zoom;
    final effectiveSizePx = math.max(widthZoomPx, heightZoomPx);
    if (!isFocus && effectiveSizePx < 24) return;

    final isNarrowVertical = heightZoomPx > widthZoomPx * 1.45 && widthZoomPx < 74;
    final showFullLabel = isFocus ||
        (!isNarrowVertical &&
            ((piece.layer == AssemblyLayer.inner && widthZoomPx >= 64) ||
                (piece.shape == BlowoutPieceShape.polygon &&
                    widthZoomPx >= 86 &&
                    heightZoomPx >= 18) ||
                (piece.shape == BlowoutPieceShape.meshPart &&
                    widthZoomPx >= 78)));

    final text = showFullLabel
        ? '${piece.shortLabel} · ${piece.plateBadge}'
        : piece.plateBadge;

    final fontSize = (isFocus ? 10.0 : 8.8) * labelInvScale;
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w800,
          color: isFocus ? const Color(0xFF141211) : Colors.white,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    final padX = 5.5 * labelInvScale;
    final padY = 2.2 * labelInvScale;
    final dotR = 2.6 * labelInvScale;
    final dotGap = isFocus ? 0.0 : (dotR * 2 + 3.5 * labelInvScale);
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
      Radius.circular(4.5 * labelInvScale),
    );

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = isFocus
            ? col
            : const Color(0xFF141211).withValues(alpha: 0.88 * dimFactor),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = (isFocus ? Colors.white : col)
            .withValues(alpha: isFocus ? 0.95 : 0.82 * dimFactor)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0 * invZoom,
    );

    if (!isFocus) {
      canvas.drawCircle(
        Offset(pillRect.left + padX + dotR, pillRect.center.dy),
        dotR,
        Paint()..color = col.withValues(alpha: dimFactor),
      );
    }

    tp.paint(
      canvas,
      Offset(
        pillRect.left + padX + dotGap,
        pillRect.top + padY,
      ),
    );
  }

  void _drawMeshSilhouette({
    required Canvas canvas,
    required Mesh3D mesh,
    required int? componentIndex,
    required Rect targetRectPx,
    required Color fillColor,
    required Color strokeColor,
    required double invZoom,
  }) {
    if (targetRectPx.width <= 3 || targetRectPx.height <= 3) return;

    var startTri = 0;
    var endTri = mesh.triangles.length;
    var minX = -mesh.widthMm * 0.5;
    var maxX = mesh.widthMm * 0.5;
    var minY = -mesh.depthMm * 0.5;
    var maxY = mesh.depthMm * 0.5;

    if (componentIndex != null && mesh.componentSlices.length > 1) {
      final slice = mesh.componentSlices
          .where((s) => s.componentIndex == componentIndex)
          .firstOrNull;
      if (slice != null) {
        startTri = slice.triStart.clamp(0, mesh.triangles.length);
        endTri = (slice.triStart + slice.triCount)
            .clamp(startTri, mesh.triangles.length);
        minX = slice.minX;
        maxX = slice.maxX;
        minY = slice.minY;
        maxY = slice.maxY;
      }
    }

    final srcW = math.max(1e-3, maxX - minX);
    final srcH = math.max(1e-3, maxY - minY);
    final srcCx = (minX + maxX) * 0.5;
    final srcCy = (minY + maxY) * 0.5;

    final sNoRot =
        math.min(targetRectPx.width / srcW, targetRectPx.height / srcH);
    final sRot90 =
        math.min(targetRectPx.width / srcH, targetRectPx.height / srcW);
    final rotate90 = sRot90 > sNoRot * 1.18;
    final fitScale = rotate90 ? sRot90 : sNoRot;

    final path = Path();
    final verts = mesh.vertices;
    final dstCx = targetRectPx.center.dx;
    final dstCy = targetRectPx.center.dy;

    Offset mapPt(Vec3 v) {
      final lx = v.x - srcCx;
      final ly = v.y - srcCy;
      if (rotate90) {
        return Offset(dstCx - ly * fitScale, dstCy - lx * fitScale);
      }
      return Offset(dstCx + lx * fitScale, dstCy - ly * fitScale);
    }

    for (var i = startTri; i < endTri; i++) {
      final t = mesh.triangles[i];
      final a = verts[t.v1];
      final b = verts[t.v2];
      final c = verts[t.v3];
      final ux = b.x - a.x;
      final uy = b.y - a.y;
      final uz = b.z - a.z;
      final vx = c.x - a.x;
      final vy = c.y - a.y;
      final vz = c.z - a.z;
      final nx = uy * vz - uz * vy;
      final ny = uz * vx - ux * vz;
      final nz = ux * vy - uy * vx;
      if (nz <= 1e-6) continue;
      final nLenSq = nx * nx + ny * ny + nz * nz;
      if (nz * nz < 0.15 * nLenSq) continue;

      final pa = mapPt(a);
      final pb = mapPt(b);
      final pc = mapPt(c);
      path
        ..moveTo(pa.dx, pa.dy)
        ..lineTo(pb.dx, pb.dy)
        ..lineTo(pc.dx, pc.dy)
        ..close();
    }

    canvas.drawPath(
      path,
      Paint()
        ..color = fillColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.45 * invZoom
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _AssemblySchemaPainter old) =>
      old.plan != plan ||
      old.visiblePieces != visiblePieces ||
      old.layerFilter != layerFilter ||
      old.scale != scale ||
      old.ox != ox ||
      old.oy != oy ||
      old.zoom != zoom ||
      old.hoveredId != hoveredId ||
      old.pinnedId != pinnedId ||
      old.showGluePoints != showGluePoints;
}
