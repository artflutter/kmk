import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../engine/assembly_blowout_builder.dart';
import '../engine/mesh_builder.dart';
import '../engine/panel_calculator.dart';
import 'plate_minimap_painter.dart';

/// Interactive layered Blowout (Exploded) Assembly Schema with:
/// - Layer switcher: All Layers · Inner · Outer Frame · Seam Covers
/// - Live Explode Spread slider + Zoom/Pan controls
/// - Real official CAD mesh silhouettes + `P#` packed plate pills on every piece
/// - Hovering (or tapping) any piece displays an anchored floating popover with
///   orientation hints, "Take from Plate P#", and a live mini build-plate preview
///   highlighting the exact element to grab!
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
  late AssemblyLayerFilter _layerFilter;
  double _explodeSpread = 0.72;
  bool _onlyRearParts = false;

  BlowoutPiece? _hoveredPiece;
  BlowoutPiece? _pinnedPiece;
  Offset? _hoverLocalPos;
  Offset? _pinnedLocalPos;
  bool _pointerOverPopover = false;

  final TransformationController _zoomCtrl = TransformationController();

  @override
  void initState() {
    super.initState();
    _layerFilter = widget.initialLayer;
    _onlyRearParts = widget.focusRearParts;
  }

  @override
  void didUpdateWidget(covariant AssemblyBlowoutView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialLayer != widget.initialLayer ||
        oldWidget.focusRearParts != widget.focusRearParts) {
      _layerFilter = widget.initialLayer;
      _onlyRearParts = widget.focusRearParts;
      _hoveredPiece = null;
      _pinnedPiece = null;
    }
    if (oldWidget.plan != widget.plan) {
      _hoveredPiece = null;
      _pinnedPiece = null;
    }
  }

  @override
  void dispose() {
    _zoomCtrl.dispose();
    super.dispose();
  }

  List<BlowoutPiece> get _visiblePieces {
    final base = widget.plan.piecesForLayer(_layerFilter);
    if (_layerFilter == AssemblyLayerFilter.outerFrame && _onlyRearParts) {
      return [
        for (final p in base)
          if (p.isRearPart) p,
      ];
    }
    return base;
  }

  BlowoutPiece? get _activePiece => _pinnedPiece ?? _hoveredPiece;

  ({double scale, double ox, double oy, Rect bounds}) _computeViewport(
    Size size,
  ) {
    final bounds = widget.plan.sceneBoundsFor(_layerFilter, _explodeSpread);
    const pad = 28.0;
    final availW = math.max(40.0, size.width - pad * 2);
    final availH = math.max(40.0, size.height - pad * 2);
    final scale = math.min(
      availW / math.max(1.0, bounds.width),
      availH / math.max(1.0, bounds.height),
    );
    final ox = (size.width - bounds.width * scale) * 0.5 - bounds.left * scale;
    final oy = (size.height - bounds.height * scale) * 0.5 - bounds.top * scale;
    return (scale: scale, ox: ox, oy: oy, bounds: bounds);
  }

  Offset _screenToSceneMm(Offset localPos, Size canvasSize) {
    // Invert InteractiveViewer transform first
    final inv = Matrix4.tryInvert(_zoomCtrl.value);
    final childPos = inv != null
        ? MatrixUtils.transformPoint(inv, localPos)
        : localPos;
    final vp = _computeViewport(canvasSize);
    return Offset(
      (childPos.dx - vp.ox) / vp.scale,
      (childPos.dy - vp.oy) / vp.scale,
    );
  }

  BlowoutPiece? _hitTest(Offset localPos, Size canvasSize) {
    final ptMm = _screenToSceneMm(localPos, canvasSize);
    final visible = _visiblePieces;
    // Iterate in reverse paint order so topmost pieces win; check exact rect
    // first, then a small tolerance for slender seams/bars.
    BlowoutPiece? nearHit;
    var bestNearDist = double.infinity;

    for (var i = visible.length - 1; i >= 0; i--) {
      final p = visible[i];
      final r = p.rectForSpread(_explodeSpread);
      if (r.contains(ptMm)) return p;
      final inflated = r.inflate(6.0);
      if (inflated.contains(ptMm)) {
        final d = (r.center - ptMm).distance;
        if (d < bestNearDist) {
          bestNearDist = d;
          nearHit = p;
        }
      }
    }
    return nearHit;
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
                        color: const Color(0xFF3A2D23),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        'Plate P${plate.plateId}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          color: Color(0xFFD99B5E),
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
    final innerCount = widget.plan.countForLayer(AssemblyLayer.inner);
    final outerCount = widget.plan.countForLayer(AssemblyLayer.outerFrame);
    final seamCount = widget.plan.countForLayer(AssemblyLayer.seamCovers);
    final visible = _visiblePieces;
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
          // Top Layer & Blowout Controls Toolbar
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
                  label: 'All Layers (${innerCount + outerCount + seamCount})',
                  dotColor: Colors.white70,
                ),
                _layerPill(
                  filter: AssemblyLayerFilter.inner,
                  label: 'Inner ($innerCount)',
                  dotColor: AssemblyLayer.inner.accentColor,
                ),
                _layerPill(
                  filter: AssemblyLayerFilter.outerFrame,
                  label: 'Outer Frame ($outerCount)',
                  dotColor: AssemblyLayer.outerFrame.accentColor,
                ),
                _layerPill(
                  filter: AssemblyLayerFilter.seamCovers,
                  label: 'Seam Covers ($seamCount)',
                  dotColor: AssemblyLayer.seamCovers.accentColor,
                ),
                if (_layerFilter == AssemblyLayerFilter.outerFrame)
                  FilterChip(
                    label: const Text(
                      'Rear Only (Hangers & BB)',
                      style: TextStyle(fontSize: 11),
                    ),
                    selected: _onlyRearParts,
                    visualDensity: VisualDensity.compact,
                    onSelected: (v) => setState(() {
                      _onlyRearParts = v;
                      _hoveredPiece = null;
                      _pinnedPiece = null;
                    }),
                  ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.open_in_full,
                      size: 14,
                      color: Color(0xFFD99B5E),
                    ),
                    const SizedBox(width: 4),
                    const Text(
                      'Explode',
                      style: TextStyle(fontSize: 11, color: Colors.white70),
                    ),
                    SizedBox(
                      width: 110,
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 12,
                          ),
                        ),
                        child: Slider(
                          value: _explodeSpread,
                          min: 0.0,
                          max: 1.0,
                          onChanged: (v) => setState(() => _explodeSpread = v),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          // Interactive Blowout Canvas + Floating Hover Popover
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final canvasSize =
                    Size(constraints.maxWidth, constraints.maxHeight);
                final vp = _computeViewport(canvasSize);
                final popoverAnchor = _pinnedPiece != null
                    ? _pinnedLocalPos
                    : _hoverLocalPos;

                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: MouseRegion(
                        cursor: _hoveredPiece != null
                            ? SystemMouseCursors.click
                            : SystemMouseCursors.basic,
                        onHover: (e) {
                          if (_pointerOverPopover) return;
                          final hit = _hitTest(e.localPosition, canvasSize);
                          if (hit != _hoveredPiece ||
                              (hit != null && _pinnedPiece == null)) {
                            setState(() {
                              _hoveredPiece = hit;
                              _hoverLocalPos = e.localPosition;
                            });
                          }
                        },
                        onExit: (_) {
                          if (_hoveredPiece != null && !_pointerOverPopover) {
                            setState(() => _hoveredPiece = null);
                          }
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapUp: (d) {
                            final hit = _hitTest(d.localPosition, canvasSize);
                            setState(() {
                              if (hit == null) {
                                _pinnedPiece = null;
                                _pinnedLocalPos = null;
                              } else if (_pinnedPiece?.id == hit.id) {
                                _pinnedPiece = null;
                                _pinnedLocalPos = null;
                              } else {
                                _pinnedPiece = hit;
                                _pinnedLocalPos = d.localPosition;
                              }
                            });
                          },
                          child: InteractiveViewer(
                            transformationController: _zoomCtrl,
                            minScale: 0.6,
                            maxScale: 4.5,
                            boundaryMargin: const EdgeInsets.all(120),
                            child: CustomPaint(
                              size: canvasSize,
                              painter: _BlowoutSchemaPainter(
                                plan: widget.plan,
                                calc: widget.calc,
                                visiblePieces: visible,
                                layerFilter: _layerFilter,
                                explodeSpread: _explodeSpread,
                                scale: vp.scale,
                                ox: vp.ox,
                                oy: vp.oy,
                                hoveredId: _hoveredPiece?.id,
                                pinnedId: _pinnedPiece?.id,
                                showGluePoints: widget.showGluePoints,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Subtle bottom-left usage hint (kept clear of bottom-right zoom buttons)
                    Positioned(
                      bottom: 10,
                      left: 12,
                      right: 132,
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
                                  .withValues(alpha: 0.88),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white12),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.touch_app,
                                  size: 13,
                                  color: Color(0xFFD99B5E),
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'Hover piece for plate preview • Click to pin',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color:
                                          Colors.white.withValues(alpha: 0.72),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Bottom-right zoom controls
                    Positioned(
                      bottom: 10,
                      right: 10,
                      child: Card(
                        color:
                            const Color(0xFF231F1D).withValues(alpha: 0.92),
                        margin: EdgeInsets.zero,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Zoom Out',
                              icon: const Icon(Icons.zoom_out, size: 17),
                              visualDensity: VisualDensity.compact,
                              onPressed: () {
                                final m = _zoomCtrl.value.clone()
                                  ..scaleByDouble(0.84, 0.84, 1, 1);
                                _zoomCtrl.value = m;
                              },
                            ),
                            IconButton(
                              tooltip: 'Fit Blowout View',
                              icon: const Icon(Icons.fit_screen, size: 17),
                              visualDensity: VisualDensity.compact,
                              onPressed: () =>
                                  _zoomCtrl.value = Matrix4.identity(),
                            ),
                            IconButton(
                              tooltip: 'Zoom In',
                              icon: const Icon(Icons.zoom_in, size: 17),
                              visualDensity: VisualDensity.compact,
                              onPressed: () {
                                final m = _zoomCtrl.value.clone()
                                  ..scaleByDouble(1.2, 1.2, 1, 1);
                                _zoomCtrl.value = m;
                              },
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

    // Flip horizontally/vertically so the popover never clips off the canvas!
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
                  : piece.layer.accentColor.withValues(alpha: 0.8),
              width: 1.5,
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
              // Layer & Plate Header
              Row(
                children: [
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
                      color: piece.layer.accentColor.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      piece.layer.label,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: piece.layer.accentColor,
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
              // Live Highlighted Mini Build-Plate Preview!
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
                            isPrinted ? 'P${piece.plateId} Printed' : 'Mark P${piece.plateId}',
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

class _BlowoutSchemaPainter extends CustomPainter {
  final AssemblyBlowoutPlan plan;
  final PanelCalculationResult calc;
  final List<BlowoutPiece> visiblePieces;
  final AssemblyLayerFilter layerFilter;
  final double explodeSpread;
  final double scale;
  final double ox;
  final double oy;
  final String? hoveredId;
  final String? pinnedId;
  final bool showGluePoints;

  _BlowoutSchemaPainter({
    required this.plan,
    required this.calc,
    required this.visiblePieces,
    required this.layerFilter,
    required this.explodeSpread,
    required this.scale,
    required this.ox,
    required this.oy,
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
    // 1. Subtle architectural grid background
    final bgGrid = Paint()
      ..color = Colors.white.withValues(alpha: 0.03)
      ..strokeWidth = 1.0;
    const gridStepPx = 32.0;
    for (var x = 0.0; x < size.width; x += gridStepPx) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), bgGrid);
    }
    for (var y = 0.0; y < size.height; y += gridStepPx) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), bgGrid);
    }

    // 2. Assembled panel reference blueprint silhouette
    final panelRectPx = _rectToPx(
      Rect.fromLTWH(0, 0, plan.panelWidthMm, plan.panelHeightMm),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(panelRectPx, const Radius.circular(4)),
      Paint()..color = const Color(0xFF1C1917).withValues(alpha: 0.65),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(panelRectPx, const Radius.circular(4)),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.16)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    // Draw faint subpanel slot divisions inside the reference blueprint
    final colW = plan.panelWidthMm / math.max(1, calc.config.widthTriangles);
    final pitch = calc.config.pitchMm;
    final slotLinePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    for (final slot in calc.subpanels) {
      final sr = _rectToPx(Rect.fromLTWH(
        slot.startTriCol * colW,
        slot.startTriRow * pitch,
        slot.triCols * colW,
        slot.triRows * pitch,
      ));
      canvas.drawRect(sr, slotLinePaint);
    }

    // Optional red super-glue dots along horizontal row seams (Step 3)
    if (showGluePoints && calc.nRows > 1) {
      final glueFill = Paint()..color = const Color(0xFFFF4D6D);
      final glueRing = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;
      for (var r = 1; r < calc.nRows; r++) {
        final seamY = r * calc.maxSubpanelRows * pitch;
        for (var c = 1; c < calc.config.widthTriangles; c++) {
          final pt = _toPx(Offset(c * colW, seamY));
          canvas.drawCircle(pt, 4.0, glueFill);
          canvas.drawCircle(pt, 4.0, glueRing);
        }
      }
    }

    // 3. Draw dashed alignment leader lines connecting exploded pieces to targets
    for (final piece in visiblePieces) {
      final isFocus = piece.id == hoveredId || piece.id == pinnedId;
      final fromPx = _toPx(piece.centerForSpread(explodeSpread));
      final toPx = _toPx(piece.targetAnchorMm);
      if ((fromPx - toPx).distance < 6.0) continue;

      _drawDashedLine(
        canvas,
        fromPx,
        toPx,
        Paint()
          ..color = isFocus
              ? const Color(0xFFFFD166).withValues(alpha: 0.92)
              : piece.layer.accentColor.withValues(alpha: 0.25)
          ..strokeWidth = isFocus ? 1.8 : 0.9,
      );
      if (isFocus) {
        canvas.drawCircle(
          toPx,
          4.5,
          Paint()..color = const Color(0xFFFFD166),
        );
      }
    }

    // 4. Draw all visible blowout pieces (non-focused first, focused last on top)
    final focusedPieces = <BlowoutPiece>[];
    for (final piece in visiblePieces) {
      if (piece.id == hoveredId || piece.id == pinnedId) {
        focusedPieces.add(piece);
      } else {
        _drawPiece(canvas, piece, isFocus: false);
      }
    }
    for (final piece in focusedPieces) {
      _drawPiece(canvas, piece, isFocus: true);
    }
  }

  void _drawPiece(
    Canvas canvas,
    BlowoutPiece piece, {
    required bool isFocus,
  }) {
    final rectPx = _rectToPx(piece.rectForSpread(explodeSpread));
    final accent = piece.layer.accentColor;
    final hasAnyFocus = hoveredId != null || pinnedId != null;
    final alphaFactor = (!hasAnyFocus || isFocus) ? 1.0 : 0.58;

    // Soft card backdrop behind CAD silhouette so hit area & grouping are unmistakable
    final rrect = RRect.fromRectAndRadius(rectPx, const Radius.circular(6));
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = (isFocus ? const Color(0xFF33291F) : const Color(0xFF211E1C))
            .withValues(alpha: 0.88 * alphaFactor),
    );

    // Draw REAL top-down official CAD mesh silhouette rigidly fitted inside rectPx!
    final mesh = plan.meshes[piece.meshKey];
    if (mesh != null && !mesh.isEmpty) {
      _drawMeshSilhouette(
        canvas: canvas,
        mesh: mesh,
        componentIndex: piece.componentIndex,
        targetRectPx: rectPx.deflate(math.min(4.0, rectPx.shortestSide * 0.12)),
        fillColor: (isFocus ? const Color(0xFFFFD166) : accent)
            .withValues(alpha: isFocus ? 0.95 : 0.80 * alphaFactor),
        strokeColor: Colors.white.withValues(alpha: isFocus ? 0.65 : 0.16),
      );
    }

    // Card frame border
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = (isFocus ? const Color(0xFFFFD166) : accent)
            .withValues(alpha: isFocus ? 0.95 : 0.45 * alphaFactor)
        ..style = PaintingStyle.stroke
        ..strokeWidth = isFocus ? 2.0 : 1.0,
    );

    // Compact Plate Badge Pill (`P1`, `P3`, ...) anchored on every piece
    if (rectPx.longestSide >= 16) {
      final badgeText = piece.plateBadge;
      final tp = TextPainter(
        text: TextSpan(
          text: badgeText,
          style: TextStyle(
            fontSize: isFocus ? 10.0 : 8.5,
            fontWeight: FontWeight.w800,
            color: isFocus ? Colors.black : const Color(0xFFFFD166),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final pillW = tp.width + 7.0;
      final pillH = tp.height + 2.5;
      final fitsInside = rectPx.width >= pillW + 4 && rectPx.height >= pillH + 4;
      final pillRect = fitsInside
          ? Rect.fromLTWH(rectPx.left + 2.5, rectPx.top + 2.5, pillW, pillH)
          : Rect.fromCenter(
              center: Offset(rectPx.center.dx, rectPx.top - pillH * 0.55),
              width: pillW,
              height: pillH,
            );
      canvas.drawRRect(
        RRect.fromRectAndRadius(pillRect, const Radius.circular(4)),
        Paint()
          ..color = isFocus
              ? const Color(0xFFFFD166)
              : const Color(0xFF141211).withValues(alpha: 0.92 * alphaFactor),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(pillRect, const Radius.circular(4)),
        Paint()
          ..color = const Color(0xFFD99B5E).withValues(alpha: 0.7 * alphaFactor)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8,
      );
      tp.paint(canvas, Offset(pillRect.left + 3.5, pillRect.top + 1.2));

      // Secondary role tag if room allows
      if (rectPx.width >= 54 && rectPx.height >= 34) {
        final labelTp = TextPainter(
          text: TextSpan(
            text: piece.shortLabel,
            style: TextStyle(
              fontSize: 8.5,
              fontWeight: FontWeight.w700,
              color: Colors.white.withValues(alpha: 0.88 * alphaFactor),
              shadows: const [Shadow(color: Colors.black, blurRadius: 4)],
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: rectPx.width - 8);
        labelTp.paint(
          canvas,
          Offset(
            rectPx.left + (rectPx.width - labelTp.width) * 0.5,
            rectPx.bottom - labelTp.height - 3.0,
          ),
        );
      }
    }
  }

  void _drawMeshSilhouette({
    required Canvas canvas,
    required Mesh3D mesh,
    required int? componentIndex,
    required Rect targetRectPx,
    required Color fillColor,
    required Color strokeColor,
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

    // Auto-rotate 90° if swapping axes gives a much better rigid fit inside
    // horizontal/vertical rail slots without ever distorting the mesh aspect!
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
        ..strokeWidth = 0.45
        ..isAntiAlias = true,
    );
  }

  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    final delta = b - a;
    final dist = delta.distance;
    if (dist < 1.0) return;
    final dir = delta / dist;
    const dash = 4.5;
    const gap = 3.5;
    var cur = 0.0;
    while (cur < dist) {
      final next = math.min(dist, cur + dash);
      canvas.drawLine(a + dir * cur, a + dir * next, paint);
      cur = next + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _BlowoutSchemaPainter old) =>
      old.plan != plan ||
      old.visiblePieces != visiblePieces ||
      old.layerFilter != layerFilter ||
      old.explodeSpread != explodeSpread ||
      old.scale != scale ||
      old.ox != ox ||
      old.oy != oy ||
      old.hoveredId != hoveredId ||
      old.pinnedId != pinnedId ||
      old.showGluePoints != showGluePoints;
}
