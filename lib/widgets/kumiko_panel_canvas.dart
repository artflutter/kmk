import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../engine/kumiko_grid.dart';
import '../engine/panel_calculator.dart';
import '../models/kumiko_project.dart';

/// Interactive rectangular Kumiko panel canvas supporting:
/// - High-DPI vector rendering of all triangles, borders, and 3D-printable patterns
/// - Click & drag cell painting / selection
/// - Subpanel (TL/ML/BL/TR/MR/BR) overlay & glue-point markers
/// - LED backlight preview glow
/// - Assembly highlight filter (dim non-matching inserts so user sees exact placements)
class KumikoPanelCanvas extends StatefulWidget {
  final KumikoGrid grid;
  final PanelCalculationResult calc;
  final Map<String, TriangleCellDesign> cells;
  final Set<String> selectedCells;
  final bool backlightPreview;
  final bool showSubpanelOverlay;
  final bool showGluePoints;
  final bool interactive;
  final bool showCornerHoverGuide;
  final String? previewPatternId;
  final Color? previewColor;
  final bool previewMirrored;
  final bool previewMirrorX;
  final bool previewMirrorY;
  final String? highlightPatternId;
  final String? highlightColorHex;
  final void Function(
    KumikoGridCell cell, {
    required Offset clickMm,
    required bool isDragContinuation,
    bool? dragSelectTargetState,
  })?
  onCellInteract;
  final void Function(KumikoGridCell cell)? onCellSecondaryTap;
  final void Function(KumikoGridCell cell)? onCellDoubleTap;

  const KumikoPanelCanvas({
    super.key,
    required this.grid,
    required this.calc,
    required this.cells,
    this.selectedCells = const {},
    this.backlightPreview = false,
    this.showSubpanelOverlay = false,
    this.showGluePoints = false,
    this.interactive = true,
    this.showCornerHoverGuide = false,
    this.previewPatternId,
    this.previewColor,
    this.previewMirrored = false,
    this.previewMirrorX = false,
    this.previewMirrorY = false,
    this.highlightPatternId,
    this.highlightColorHex,
    this.onCellInteract,
    this.onCellSecondaryTap,
    this.onCellDoubleTap,
  });

  @override
  State<KumikoPanelCanvas> createState() => _KumikoPanelCanvasState();
}

class _KumikoPanelCanvasState extends State<KumikoPanelCanvas> {
  static const _doubleTapMaxDelay = Duration(milliseconds: 350);
  final _geometry = _PanelGeometry();

  String? _lastDraggedCellKey;
  int? _lastDraggedRotation;
  bool? _dragSelectState;
  String? _hoverCellKey;
  int? _hoverRotation;
  Offset? _hoverMm;
  Duration? _currentPointerDownTime;
  Duration? _lastTapTime;
  String? _lastTapCellKey;
  bool _suppressPanAfterDoubleTap = false;

  Offset _localToInnerGridMm(Offset localPos, Size canvasSize) {
    final cfg = widget.grid.config;
    final totalW = cfg.totalWidthMm;
    final totalH = cfg.totalHeightMm;
    final scale = math.min(
      (canvasSize.width - 24) / totalW,
      (canvasSize.height - 24) / totalH,
    );
    final ox = (canvasSize.width - totalW * scale) * 0.5;
    final oy = (canvasSize.height - totalH * scale) * 0.5;
    final panelMmX = (localPos.dx - ox) / scale;
    final panelMmY = (localPos.dy - oy) / scale;
    final innerOffsetX = cfg.effectiveBorderWidthMm + cfg.gridThicknessMm * 0.5;
    final innerOffsetY = cfg.effectiveBorderHeightMm + cfg.gridThicknessMm;
    return Offset(panelMmX - innerOffsetX, panelMmY - innerOffsetY);
  }

  void _handleHover(Offset localPos, Size canvasSize) {
    if (!widget.interactive || !widget.showCornerHoverGuide) return;
    final mm = _localToInnerGridMm(localPos, canvasSize);
    final hit = widget.grid.hitTest(mm);
    final nextKey = hit?.key;
    final nextRot = hit?.rotationForPoint(mm);
    if (nextKey != _hoverCellKey || nextRot != _hoverRotation) {
      setState(() {
        _hoverCellKey = nextKey;
        _hoverRotation = nextRot;
        _hoverMm = hit != null ? mm : null;
      });
    } else if (hit != null) {
      _hoverMm = mm;
    }
  }

  void _handlePointer(
    Offset localPos,
    Size canvasSize, {
    required bool isStart,
  }) {
    if (!widget.interactive || widget.onCellInteract == null) return;
    final mm = _localToInnerGridMm(localPos, canvasSize);
    final hit = widget.grid.hitTest(mm);
    if (hit == null) return;

    final rot = hit.rotationForPoint(mm);
    if (isStart) {
      _lastDraggedCellKey = hit.key;
      _lastDraggedRotation = rot;
      _dragSelectState = !widget.selectedCells.contains(hit.key);
      widget.onCellInteract!(
        hit,
        clickMm: mm,
        isDragContinuation: false,
        dragSelectTargetState: _dragSelectState,
      );
    } else if (hit.key != _lastDraggedCellKey ||
        (widget.showCornerHoverGuide && rot != _lastDraggedRotation)) {
      if (hit.key != _lastTapCellKey) {
        _lastTapTime = null;
        _lastTapCellKey = null;
      }
      _lastDraggedCellKey = hit.key;
      _lastDraggedRotation = rot;
      widget.onCellInteract!(
        hit,
        clickMm: mm,
        isDragContinuation: true,
        dragSelectTargetState: _dragSelectState,
      );
    }
  }

  void _handleTapDown(Offset localPos, Size canvasSize) {
    if (!widget.interactive) return;
    final mm = _localToInnerGridMm(localPos, canvasSize);
    final hit = widget.grid.hitTest(mm);
    if (hit == null) {
      _lastTapTime = null;
      _lastTapCellKey = null;
      _suppressPanAfterDoubleTap = false;
      return;
    }

    final now = _currentPointerDownTime ?? Duration.zero;
    final isDoubleTap =
        widget.onCellDoubleTap != null &&
        _lastTapTime != null &&
        _lastTapCellKey == hit.key &&
        (now - _lastTapTime!) >= Duration.zero &&
        (now - _lastTapTime!) <= _doubleTapMaxDelay;

    if (isDoubleTap) {
      _lastTapTime = null;
      _lastTapCellKey = null;
      _suppressPanAfterDoubleTap = true;
      widget.onCellDoubleTap!(hit);
      return;
    }

    _suppressPanAfterDoubleTap = false;
    _lastTapTime = now;
    _lastTapCellKey = hit.key;
    _handlePointer(localPos, canvasSize, isStart: true);
  }

  void _handleSecondaryTap(Offset localPos, Size canvasSize) {
    _lastTapTime = null;
    _lastTapCellKey = null;
    if (!widget.interactive || widget.onCellSecondaryTap == null) return;
    final mm = _localToInnerGridMm(localPos, canvasSize);
    final hit = widget.grid.hitTest(mm);
    if (hit != null) {
      widget.onCellSecondaryTap!(hit);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        _geometry.useGrid(widget.grid);
        final panel = RepaintBoundary(
          child: CustomPaint(
            size: size,
            painter: _KumikoPanelPainter(
              geometry: _geometry,
              grid: widget.grid,
              calc: widget.calc,
              cells: widget.cells,
              selectedCells: widget.selectedCells,
              backlightPreview: widget.backlightPreview,
              showSubpanelOverlay: widget.showSubpanelOverlay,
              showGluePoints: widget.showGluePoints,
              highlightPatternId: widget.highlightPatternId,
              highlightColorHex: widget.highlightColorHex,
            ),
          ),
        );
        final painter = Stack(
          children: [
            panel,
            RepaintBoundary(
              child: CustomPaint(
                size: size,
                painter: _KumikoPanelPainter(
                  geometry: _geometry,
                  hoverOnly: true,
                  grid: widget.grid,
                  calc: widget.calc,
                  cells: widget.cells,
                  selectedCells: widget.selectedCells,
                  backlightPreview: widget.backlightPreview,
                  showSubpanelOverlay: widget.showSubpanelOverlay,
                  showGluePoints: widget.showGluePoints,
                  highlightPatternId: widget.highlightPatternId,
                  highlightColorHex: widget.highlightColorHex,
                  hoverCellKey: widget.showCornerHoverGuide
                      ? _hoverCellKey
                      : null,
                  hoverRotation: widget.showCornerHoverGuide
                      ? _hoverRotation
                      : null,
                  hoverMm: widget.showCornerHoverGuide ? _hoverMm : null,
                  previewPatternId: widget.previewPatternId,
                  previewColor: widget.previewColor,
                  previewMirrored: widget.previewMirrored,
                  previewMirrorX: widget.previewMirrorX,
                  previewMirrorY: widget.previewMirrorY,
                ),
              ),
            ),
          ],
        );

        if (!widget.interactive) return painter;

        return MouseRegion(
          onHover: (e) => _handleHover(e.localPosition, size),
          onExit: (_) {
            if (_hoverCellKey != null || _hoverRotation != null) {
              setState(() {
                _hoverCellKey = null;
                _hoverRotation = null;
                _hoverMm = null;
              });
            }
          },
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) {
              if (e.buttons == kPrimaryButton || e.buttons == 0) {
                _currentPointerDownTime = e.timeStamp;
              } else {
                _lastTapTime = null;
                _lastTapCellKey = null;
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (d) {
                if (_suppressPanAfterDoubleTap) return;
                _handlePointer(d.localPosition, size, isStart: true);
              },
              onPanUpdate: (d) {
                if (_suppressPanAfterDoubleTap) return;
                _handlePointer(d.localPosition, size, isStart: false);
              },
              onPanEnd: (_) {
                _lastDraggedCellKey = null;
                _lastDraggedRotation = null;
                _dragSelectState = null;
                _suppressPanAfterDoubleTap = false;
              },
              onTapDown: (d) => _handleTapDown(d.localPosition, size),
              onTapUp: (_) => _suppressPanAfterDoubleTap = false,
              onSecondaryTapDown: (d) =>
                  _handleSecondaryTap(d.localPosition, size),
              child: painter,
            ),
          ),
        );
      },
    );
  }
}

class _KumikoPanelPainter extends CustomPainter {
  final _PanelGeometry geometry;
  final bool hoverOnly;
  final KumikoGrid grid;
  final PanelCalculationResult calc;
  final Map<String, TriangleCellDesign> cells;
  final Set<String> selectedCells;
  final bool backlightPreview;
  final bool showSubpanelOverlay;
  final bool showGluePoints;
  final String? highlightPatternId;
  final String? highlightColorHex;
  final String? hoverCellKey;
  final int? hoverRotation;
  final Offset? hoverMm;
  final String? previewPatternId;
  final Color? previewColor;
  final bool previewMirrored;
  final bool previewMirrorX;
  final bool previewMirrorY;

  _KumikoPanelPainter({
    required this.geometry,
    this.hoverOnly = false,
    required this.grid,
    required this.calc,
    required this.cells,
    required Set<String> selectedCells,
    required this.backlightPreview,
    required this.showSubpanelOverlay,
    required this.showGluePoints,
    required this.highlightPatternId,
    required this.highlightColorHex,
    this.hoverCellKey,
    this.hoverRotation,
    this.hoverMm,
    this.previewPatternId,
    this.previewColor,
    this.previewMirrored = false,
    this.previewMirrorX = false,
    this.previewMirrorY = false,
  }) : selectedCells = Set.of(selectedCells);

  @override
  void paint(Canvas canvas, Size size) {
    final cfg = grid.config;
    final totalW = cfg.totalWidthMm;
    final totalH = cfg.totalHeightMm;
    if (totalW <= 0 || totalH <= 0 || size.width <= 24 || size.height <= 24) {
      return;
    }

    final scale = math.min(
      (size.width - 24) / totalW,
      (size.height - 24) / totalH,
    );
    final ox = (size.width - totalW * scale) * 0.5;
    final oy = (size.height - totalH * scale) * 0.5;

    canvas.save();
    canvas.translate(ox, oy);
    canvas.scale(scale, scale);

    if (!hoverOnly) {
      // Soft drop shadow / LED backlight halo around panel
      final outerRect = Rect.fromLTWH(0, 0, totalW, totalH);
      if (backlightPreview) {
        canvas.drawRect(
          outerRect.inflate(6),
          Paint()
            ..color = const Color(0xFFFFD89B).withValues(alpha: 0.45)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
        );
      } else {
        canvas.drawRect(
          outerRect.shift(const Offset(3, 5)),
          Paint()
            ..color = Colors.black.withValues(alpha: 0.45)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
        );
      }

      // 1. Outer Border
      canvas.drawRect(outerRect, Paint()..color = cfg.borderColor);

      // 2. Inner Grid Frame Base
      final frameRect = Rect.fromLTWH(
        cfg.effectiveBorderWidthMm,
        cfg.effectiveBorderHeightMm,
        totalW - 2 * cfg.effectiveBorderWidthMm,
        totalH - 2 * cfg.effectiveBorderHeightMm,
      );
      canvas.drawRect(frameRect, Paint()..color = cfg.frameColor);
    }
    final innerOffsetX = cfg.effectiveBorderWidthMm + cfg.gridThicknessMm * 0.5;
    final innerOffsetY = cfg.effectiveBorderHeightMm + cfg.gridThicknessMm;

    // Translate to inner grid coordinate space (0..innerWidthMm, 0..innerHeightMm)
    canvas.save();
    canvas.translate(innerOffsetX, innerOffsetY);

    final innerClipRect = Rect.fromLTWH(
      0,
      0,
      grid.innerWidthMm,
      grid.innerHeightMm,
    );
    canvas.clipRect(innerClipRect);

    final hasFilter = highlightPatternId != null || highlightColorHex != null;
    final gridStrokeW = cfg.gridThicknessMm;

    // 4. Crisp Kumiko Grid Lattice Bars drawn on top so joints are razor sharp!
    final gridPaint = Paint()
      ..color = cfg.frameColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = gridStrokeW
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    if (!hoverOnly) {
      // 3. Draw each triangle cell: BG triangle + Pattern Insert + Selection highlight
      for (final cell in grid.cells) {
        final design = cells[cell.key];
        final backgroundColor = cfg.integrateBackgroundTriangles
            ? cfg.frameColor
            : (design?.bgColor ?? cfg.defaultBgColor);
        final bgCol = backlightPreview
            ? Color.lerp(backgroundColor, const Color(0xFFFFF1D0), 0.72)!
            : backgroundColor;

        final triPath = geometry.outline(cell);

        // Background triangle fill
        canvas.drawPath(triPath, Paint()..color = bgCol);

        // Pattern insert polygons
        if (design != null && !design.isEmpty) {
          final pat = kKumikoPatternById[design.patternId];
          if (pat != null && !pat.isEmpty) {
            var matchesFilter = true;
            if (hasFilter) {
              if (highlightPatternId != null &&
                  design.patternId != highlightPatternId) {
                matchesFilter = false;
              }
              if (highlightColorHex != null &&
                  colorToHex(design.color) != highlightColorHex) {
                matchesFilter = false;
              }
            }

            final drawColor = matchesFilter
                ? design.color
                : design.color.withValues(alpha: 0.16);

            canvas.save();
            canvas.clipPath(triPath);
            final piecePaint = Paint()
              ..color = drawColor
              ..style = PaintingStyle.fill
              ..isAntiAlias = true;
            for (final path in geometry.patternPaths(
              cell,
              pat,
              design.rotationSteps,
              design.mirrored,
            )) {
              canvas.drawPath(path, piecePaint);
            }
            canvas.restore();

            // Bright highlight outline when filtered in Assembly Guide
            if (hasFilter && matchesFilter) {
              canvas.drawPath(
                triPath,
                Paint()
                  ..color = const Color(0xFFFFD166)
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = gridStrokeW * 0.75,
              );
            }
          }
        }

        // Selection tint
        if (selectedCells.contains(cell.key)) {
          canvas.drawPath(
            triPath,
            Paint()..color = const Color(0xFFFFB74D).withValues(alpha: 0.34),
          );
        }
      }

      for (final cell in grid.cells) {
        final path = geometry.outline(cell);
        canvas.drawPath(path, gridPaint);
      }

      // Selection bright borders on top of grid
      if (selectedCells.isNotEmpty) {
        final selStroke = Paint()
          ..color = const Color(0xFFFFC107)
          ..style = PaintingStyle.stroke
          ..strokeWidth = gridStrokeW * 0.85;
        for (final key in selectedCells) {
          final cell = grid.cellByKey[key];
          if (cell == null) continue;
          final path = geometry.outline(cell);
          canvas.drawPath(path, selStroke);
        }
      }

      // 5. Optional Subpanel Tiling Overlay (TL/ML/BL/TR/MR/BR) + Labels!
      if (showSubpanelOverlay) {
        final dx = grid.colWidthMm;
        final p = cfg.pitchMm;
        for (final slot in calc.subpanels) {
          final rect = Rect.fromLTWH(
            slot.startTriCol * dx,
            slot.startTriRow * p,
            slot.triCols * dx,
            slot.triRows * p,
          );
          canvas.drawRect(
            rect,
            Paint()..color = slot.type.previewColor.withValues(alpha: 0.22),
          );
          canvas.drawRect(
            rect,
            Paint()
              ..color = slot.type.previewColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = math.max(2.0, gridStrokeW * 1.1),
          );

          final label = '${slot.type.code}\n${slot.triCols}×${slot.triRows}';
          final tp = TextPainter(
            text: TextSpan(
              text: label,
              style: TextStyle(
                color: Colors.white,
                fontSize: math.min(rect.width, rect.height) * 0.20,
                fontWeight: FontWeight.w800,
                shadows: const [Shadow(color: Colors.black, blurRadius: 6)],
              ),
            ),
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: rect.width);
          tp.paint(
            canvas,
            Offset(
              rect.center.dx - tp.width * 0.5,
              rect.center.dy - tp.height * 0.5,
            ),
          );
        }
      }

      // 6. Optional Super-Glue Dot Overlay (Assembly Step 5.3)
      if (showGluePoints && calc.nRows > 1) {
        final dx = grid.colWidthMm;
        final p = cfg.pitchMm;
        final gluePaint = Paint()..color = const Color(0xFFFF4D6D);
        final ringPaint = Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0;

        for (var r = 1; r < calc.nRows; r++) {
          final seamY = r * calc.maxSubpanelRows * p;
          for (var c = 1; c < cfg.widthTriangles; c++) {
            final gx = c * dx;
            canvas.drawCircle(Offset(gx, seamY), gridStrokeW * 1.6, gluePaint);
            canvas.drawCircle(Offset(gx, seamY), gridStrokeW * 1.6, ringPaint);
          }
        }
      }
    }

    // 7. Live Full-Shape Hover Projection (projects the exact rotated/mirrored
    //    pattern into the hovered triangle & any active symmetry twins!)
    if (hoverCellKey != null && hoverRotation != null) {
      final hoveredCell = grid.cellByKey[hoverCellKey];
      if (hoveredCell != null) {
        final targets = (previewMirrorX || previewMirrorY) && hoverMm != null
            ? grid.symmetricTargets(
                hoveredCell,
                hoverMm!,
                mirrorHorizontal: previewMirrorX,
                mirrorVertical: previewMirrorY,
              )
            : [
                (
                  cell: hoveredCell,
                  mirroredPoint: hoveredCell.cornerForRotation(hoverRotation!),
                ),
              ];

        final pat = previewPatternId != null
            ? kKumikoPatternById[previewPatternId]
            : null;
        final isClearMode = previewPatternId == 'empty';
        final ghostColor = (previewColor ?? const Color(0xFFFFD166)).withValues(
          alpha: 0.88,
        );
        final outlineColor = isClearMode
            ? const Color(0xFFFF7043).withValues(alpha: 0.85)
            : const Color(0xFFFFD166).withValues(alpha: 0.85);

        for (final t in targets) {
          final cell = t.cell;
          final rot = t.cell.key == hoveredCell.key
              ? hoverRotation!
              : cell.rotationForPoint(t.mirroredPoint);
          final triPath = geometry.outline(cell);

          final design = cells[cell.key];
          final backgroundColor = cfg.integrateBackgroundTriangles
              ? cfg.frameColor
              : (design?.bgColor ?? cfg.defaultBgColor);
          final bgCol = backlightPreview
              ? Color.lerp(backgroundColor, const Color(0xFFFFF1D0), 0.72)!
              : backgroundColor;

          canvas.save();
          canvas.clipPath(triPath);
          // Softly veil any existing pattern underneath so the projected shape reads cleanly
          canvas.drawPath(
            triPath,
            Paint()..color = bgCol.withValues(alpha: isClearMode ? 0.82 : 0.72),
          );

          if (!isClearMode && pat != null && !pat.isEmpty) {
            final pieces = KumikoGrid.transformedCanonicalPieces(
              pat,
              rotationSteps: rot,
              mirrored: previewMirrored,
              halfKind: cell.halfKind,
            );
            final ghostPaint = Paint()
              ..color = ghostColor
              ..style = PaintingStyle.fill
              ..isAntiAlias = true;
            for (final pc in pieces) {
              if (pc.points.length < 3) continue;
              final pPath = Path();
              final p0 = cell.canonicalToGrid(pc.points[0].dx, pc.points[0].dy);
              pPath.moveTo(p0.dx, p0.dy);
              for (var i = 1; i < pc.points.length; i++) {
                final pt = cell.canonicalToGrid(
                  pc.points[i].dx,
                  pc.points[i].dy,
                );
                pPath.lineTo(pt.dx, pt.dy);
              }
              pPath.close();
              canvas.drawPath(pPath, ghostPaint);
            }
          }
          canvas.restore();

          // Re-draw crisp lattice frame + highlight outline around the projected cell
          canvas.drawPath(triPath, gridPaint);
          canvas.drawPath(
            triPath,
            Paint()
              ..color = outlineColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = gridStrokeW * 0.75
              ..strokeJoin = StrokeJoin.round,
          );
        }
      }
    }

    canvas.restore(); // inner grid
    canvas.restore(); // panel transform
  }

  @override
  bool shouldRepaint(covariant _KumikoPanelPainter old) =>
      old.grid != grid ||
      old.cells != cells ||
      !setEquals(old.selectedCells, selectedCells) ||
      old.backlightPreview != backlightPreview ||
      old.showSubpanelOverlay != showSubpanelOverlay ||
      old.showGluePoints != showGluePoints ||
      old.highlightPatternId != highlightPatternId ||
      old.highlightColorHex != highlightColorHex ||
      old.hoverOnly != hoverOnly ||
      (hoverOnly &&
          (old.hoverCellKey != hoverCellKey ||
              old.hoverRotation != hoverRotation ||
              old.hoverMm != hoverMm ||
              old.previewPatternId != previewPatternId ||
              old.previewColor != previewColor ||
              old.previewMirrored != previewMirrored ||
              old.previewMirrorX != previewMirrorX ||
              old.previewMirrorY != previewMirrorY));
}

/// At most one design per cell is retained, so painting through the catalog does
/// not grow the cache. Paths survive color edits but are replaced on shape edits.
class _PanelGeometry {
  KumikoGrid? _grid;
  final _outlines = <String, Path>{};
  final _patterns =
      <
        String,
        ({
          KumikoPatternDef pattern,
          int rotation,
          bool mirrored,
          List<Path> paths,
        })
      >{};

  void useGrid(KumikoGrid grid) {
    if (identical(_grid, grid)) return;
    _grid = grid;
    _patterns.clear();
    _outlines.clear();
  }

  Path outline(KumikoGridCell cell) => _outlines.putIfAbsent(
    cell.key,
    () => Path()
      ..moveTo(cell.outlineVertices[0].dx, cell.outlineVertices[0].dy)
      ..lineTo(cell.outlineVertices[1].dx, cell.outlineVertices[1].dy)
      ..lineTo(cell.outlineVertices[2].dx, cell.outlineVertices[2].dy)
      ..close(),
  );

  List<Path> patternPaths(
    KumikoGridCell cell,
    KumikoPatternDef pattern,
    int rotation,
    bool mirrored,
  ) {
    final cached = _patterns[cell.key];
    if (cached != null &&
        identical(cached.pattern, pattern) &&
        cached.rotation == rotation &&
        cached.mirrored == mirrored) {
      return cached.paths;
    }
    final paths = <Path>[];
    for (final piece in KumikoGrid.transformedCanonicalPieces(
      pattern,
      rotationSteps: rotation,
      mirrored: mirrored,
      halfKind: cell.halfKind,
    )) {
      final path = Path();
      final first = cell.canonicalToGrid(
        piece.points.first.dx,
        piece.points.first.dy,
      );
      path.moveTo(first.dx, first.dy);
      for (final point in piece.points.skip(1)) {
        final p = cell.canonicalToGrid(point.dx, point.dy);
        path.lineTo(p.dx, p.dy);
      }
      path.close();
      paths.add(path);
    }
    _patterns[cell.key] = (
      pattern: pattern,
      rotation: rotation,
      mirrored: mirrored,
      paths: paths,
    );
    return paths;
  }
}
