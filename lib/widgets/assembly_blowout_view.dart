import 'dart:math' as math;
import 'package:flutter/gestures.dart';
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

class _AssemblyBlowoutViewState extends State<AssemblyBlowoutView> {
  static const double _minZoom = 0.7;
  static const double _maxZoom = 8.0;

  late AssemblyLayerFilter _layerFilter;
  BlowoutPiece? _hoveredPiece;
  BlowoutPiece? _selectedPiece;
  double _currentZoom = 1.0;

  TransformationController? _ownedZoomCtrl;
  TransformationController get _zoomCtrl =>
      widget.transformationController ??
      (_ownedZoomCtrl ??= TransformationController());

  @override
  void initState() {
    super.initState();
    _layerFilter = _resolveInitialFilter(
      widget.initialLayer,
      widget.focusRearParts,
    );
    _selectedPiece = widget.selectedPiece;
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
      _layerFilter = _resolveInitialFilter(
        widget.initialLayer,
        widget.focusRearParts,
      );
      _hoveredPiece = null;
      _selectedPiece = null;
      // Preserve camera zoom/pan across step & layer changes for zero jump!
    }
    if (oldWidget.plan != widget.plan) {
      _hoveredPiece = null;
      _selectedPiece = null;
      if (oldWidget.plan.panelWidthMm != widget.plan.panelWidthMm ||
          oldWidget.plan.panelHeightMm != widget.plan.panelHeightMm ||
          oldWidget.plan.bedSizeMm != widget.plan.bedSizeMm) {
        _zoomCtrl.value = Matrix4.identity();
      }
    }
    if (widget.selectedPiece != oldWidget.selectedPiece) {
      _selectedPiece = widget.selectedPiece;
    }
  }

  @override
  void dispose() {
    _zoomCtrl.removeListener(_onZoomChanged);
    _ownedZoomCtrl?.dispose();
    super.dispose();
  }

  List<BlowoutPiece> get _visiblePieces =>
      widget.plan.piecesForLayer(_layerFilter);

  List<BlowoutPiece> get _contextPieces =>
      widget.plan.contextPiecesForLayer(_layerFilter);

  void _selectPiece(BlowoutPiece? piece) {
    setState(() => _selectedPiece = piece);
    widget.onPieceSelected?.call(piece);
  }

  ({double scale, double ox, double oy, Rect bounds}) _computeViewport(
    Size size,
  ) {
    // Use unified stableFrontSceneBounds across all 4 front stack layers so
    // Inner ↔ Outer Frame ↔ Seam Covers ↔ All Front NEVER jumps, and fills the
    // canvas cleanly without reserving empty top space for rear wall cleats!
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
    final slopMm = (6.5 / math.max(0.25, effectivePxPerMm)).clamp(1.5, 7.5);

    // Reverse paint order so topmost visible real CAD meshes win!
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
    final contextPieces = _paintOrder(_contextPieces);
    final visible = _paintOrder(_visiblePieces);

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
                              final childPos = _viewportToChild(e.localPosition);
                              final hit = _hitTestChildPos(childPos, canvasSize);
                              if (hit?.id != _hoveredPiece?.id) {
                                setState(() => _hoveredPiece = hit);
                              }
                            },
                            onExit: (_) {
                              if (_hoveredPiece != null) {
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
                                  if (hit == null ||
                                      _selectedPiece?.id == hit.id) {
                                    _selectPiece(null);
                                  } else {
                                    _selectPiece(hit);
                                  }
                                },
                                onDoubleTap: _resetZoom,
                                child: CustomPaint(
                                  size: canvasSize,
                                  painter: _AssemblySchemaPainter(
                                    plan: widget.plan,
                                    calc: widget.calc,
                                    contextPieces: contextPieces,
                                    visiblePieces: visible,
                                    layerFilter: _layerFilter,
                                    scale: vp.scale,
                                    ox: vp.ox,
                                    oy: vp.oy,
                                    zoom: _currentZoom,
                                    hoveredId: _hoveredPiece?.id,
                                    pinnedId: _selectedPiece?.id,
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
      onTap: () {
        if (_layerFilter == filter) return;
        final keepSelection =
            _selectedPiece != null && filter.includesPiece(_selectedPiece!);
        setState(() {
          _layerFilter = filter;
          _hoveredPiece = null;
          if (!keepSelection) {
            _selectedPiece = null;
          }
        });
        if (!keepSelection) {
          widget.onPieceSelected?.call(null);
        }
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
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

    return Container(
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
              Container(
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
              Container(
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

class _AssemblySchemaPainter extends CustomPainter {
  final AssemblyBlowoutPlan plan;
  final PanelCalculationResult calc;
  final List<BlowoutPiece> contextPieces;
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
    required this.contextPieces,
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

    // 3. Draw grayed-out LOWER stack layers first (non-interactive context),
    //    then draw ACTIVE colored REAL 1:1 mm CAD pieces directly on top!
    final focusedPieces = <BlowoutPiece>[];
    final mmPerScreenPx = 1.0 / math.max(0.15, scale * math.max(0.7, zoom));

    canvas.save();
    canvas.translate(ox, oy);
    canvas.scale(scale, scale);

    for (final ctxPiece in contextPieces) {
      _drawContextCadPieceMm(
        canvas,
        ctxPiece,
        mmPerScreenPx: mmPerScreenPx,
      );
    }

    for (final piece in visiblePieces) {
      if (piece.id == hoveredId || piece.id == pinnedId) {
        focusedPieces.add(piece);
      } else {
        _drawRealCadPieceMm(
          canvas,
          piece,
          isFocus: false,
          mmPerScreenPx: mmPerScreenPx,
        );
      }
    }

    for (final piece in focusedPieces) {
      _drawRealCadPieceMm(
        canvas,
        piece,
        isFocus: true,
        mmPerScreenPx: mmPerScreenPx,
      );
    }

    canvas.restore();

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

    // 4. Draw crisp scale-compensated `P#` badges on solid material of each piece
    final hasAnyFocus = hoveredId != null || pinnedId != null;
    for (final piece in visiblePieces) {
      final isFocus = piece.id == hoveredId || piece.id == pinnedId;
      if (isFocus) continue;
      _drawPieceBadge(
        canvas,
        piece,
        col: piece.highlightColor,
        isFocus: false,
        dimFactor: hasAnyFocus ? 0.65 : 1.0,
        invZoom: invZoom,
        labelInvScale: labelInvScale,
      );
    }
    for (final piece in focusedPieces) {
      _drawPieceBadge(
        canvas,
        piece,
        col: piece.highlightColor,
        isFocus: true,
        dimFactor: 1.0,
        invZoom: invZoom,
        labelInvScale: labelInvScale,
      );
    }
  }

  /// Renders a lower-stack layer piece in muted neutral architectural gray so
  /// the active colored layer sits visibly around/over the already-built stack
  /// without visual clutter, internal mesh lines, labels, or competing colors.
  void _drawContextCadPieceMm(
    Canvas canvas,
    BlowoutPiece piece, {
    required double mmPerScreenPx,
  }) {
    final path = piece.meshPathMm;
    // Subtle outer hairline drawn UNDER an opaque fill so internal tessellation
    // triangle edges are 100% hidden while the outer silhouette stays crisp.
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFFCBD5E1).withValues(alpha: 0.28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2 * mmPerScreenPx
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = Color.lerp(
          const Color(0xFF1A1715),
          const Color(0xFF9CA3AF),
          0.20,
        )!
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
  }

  void _drawRealCadPieceMm(
    Canvas canvas,
    BlowoutPiece piece, {
    required bool isFocus,
    required double mmPerScreenPx,
  }) {
    final hasAnyFocus = hoveredId != null || pinnedId != null;
    final col = piece.highlightColor;
    final dimFactor = (!hasAnyFocus || isFocus) ? 1.0 : 0.72;
    final path = piece.meshPathMm;

    // 1. Luminous halo glow behind focused real CAD silhouette
    if (isFocus) {
      canvas.drawPath(
        path,
        Paint()
          ..color = col.withValues(alpha: 0.68)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6.5 * mmPerScreenPx
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 4.5 * mmPerScreenPx),
      );
    }

    // 2. Outer contour drawn UNDERNEATH the opaque fill:
    //    - Focused piece: crisp outer white outline (only outer edge shows!)
    //    - Normal piece: dark separation casing so adjacent pieces stay crisp
    //    Because step 3 paints a 100% opaque fill on top, ZERO internal
    //    triangle tessellation lines ever appear inside the shape!
    canvas.drawPath(
      path,
      Paint()
        ..color = isFocus
            ? Colors.white.withValues(alpha: 0.94)
            : const Color(0xFF141211).withValues(alpha: 0.90)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (isFocus ? 2.6 : 1.8) * mmPerScreenPx
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true,
    );

    // 3. Solid opaque CAD fill on top — completely occludes internal mesh edges
    final fillColor = isFocus
        ? col
        : Color.lerp(const Color(0xFF1A1715), col, 0.90 * dimFactor)!;
    canvas.drawPath(
      path,
      Paint()
        ..color = fillColor
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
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
    if (!isFocus && effectiveSizePx < 22) return;

    final isNarrowVertical = heightZoomPx > widthZoomPx * 1.45 && widthZoomPx < 74;
    final showFullLabel = isFocus ||
        (!isNarrowVertical &&
            ((piece.layer == AssemblyLayer.inner && widthZoomPx >= 64) ||
                (widthZoomPx >= 110 && heightZoomPx >= 26)));

    final text = showFullLabel
        ? '${piece.shortLabel} · ${piece.plateBadge}'
        : piece.plateBadge;

    final fontSize = (isFocus ? 10.0 : 8.5) * labelInvScale;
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

    final padX = 5.0 * labelInvScale;
    final padY = 2.0 * labelInvScale;
    final dotR = 2.5 * labelInvScale;
    final dotGap = isFocus ? 0.0 : (dotR * 2 + 3.2 * labelInvScale);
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
      Radius.circular(4.2 * labelInvScale),
    );

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = isFocus
            ? col
            : const Color(0xFF141211).withValues(alpha: 0.90 * dimFactor),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = (isFocus ? Colors.white : col)
            .withValues(alpha: isFocus ? 0.95 : 0.85 * dimFactor)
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

  @override
  bool shouldRepaint(covariant _AssemblySchemaPainter old) =>
      old.plan != plan ||
      old.contextPieces != contextPieces ||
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
