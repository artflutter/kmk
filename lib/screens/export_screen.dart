import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../engine/mesh_builder.dart';
import '../engine/threemf_exporter.dart';
import '../state/kumiko_controller.dart';

class ExportScreen extends StatefulWidget {
  final KumikoController controller;
  const ExportScreen({super.key, required this.controller});

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  bool _includeSubpanels = true;
  bool _includeBorders = true;
  bool _includeHangers = true;
  bool _includeBgTriangles = true;
  bool _includePatternInserts = true;
  double _edgeMarginMm = 12.0;
  bool _isExporting = false;
  String? _statusMessage;

  ThreeMfExportOptions get _options => ThreeMfExportOptions(
        includeFrameSubpanels: _includeSubpanels,
        includeBordersAndSeams: _includeBorders,
        includeWallHangers: _includeHangers,
        includeBackgroundTriangles: _includeBgTriangles,
        includePatternInserts: _includePatternInserts,
        edgeMarginMm: _edgeMarginMm,
      );

  Future<void> _downloadThreeMf({bool mergeMakerWorld = false}) async {
    setState(() {
      _isExporting = true;
      _statusMessage = null;
    });
    // Yield a frame so spinner renders smoothly
    await Future<void>.delayed(const Duration(milliseconds: 40));
    try {
      final out = await widget.controller.exportThreeMf(
        options: _options,
        mergeWithMakerWorld: mergeMakerWorld,
      );
      if (!mounted) return;
      final kb = (out.result.bytes.length / 1024.0).toStringAsFixed(1);
      setState(() {
        _statusMessage = out.savedLocation != null
            ? 'Saved Bambu Studio .3mf (${out.result.plates.length} plates, ${out.result.totalObjectInstances} objects, $kb KB) → ${out.savedLocation}'
            : 'Export cancelled.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Export failed: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _pickMakerWorldFile() async {
    final f = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['3mf'],
    );
    if (f == null) return;
    try {
      final bytes = await f.readAsBytes();
      widget.controller.setMakerWorldProfile(bytes, f.name);
      setState(() {
        _statusMessage =
            'Loaded MakerWorld profile "${f.name}" — ready to merge with your custom inserts & BG triangles!';
      });
    } catch (e) {
      setState(() => _statusMessage = 'Could not read .3mf file: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final cfg = ctrl.config;
    final calc = ctrl.calc;

    // Preview build plate plan synchronously for instant plate gallery!
    final previewResult = BambuThreeMfExporter.exportProject(
      project: ctrl.project,
      options: _options,
    );

    final wide = MediaQuery.of(context).size.width >= 980;

    final leftConfigPane = SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Bambu Studio .3mf Export',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            'Packs every required plate with embedded Arachne wall generator, Lightning/Gyroid infill, 0.1mm BG triangles, 0.2mm inserts & filament colors.',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.65),
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 52,
            child: FilledButton.icon(
              onPressed: _isExporting ? null : () => _downloadThreeMf(),
              icon: _isExporting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_for_offline),
              label: Text(
                _isExporting
                    ? 'Generating .3mf...'
                    : 'Download .3mf (${previewResult.plates.length} Plates)',
                style:
                    const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
            ),
          ),
          if (_statusMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF28342A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFF4CAF50)),
              ),
              child: Text(
                _statusMessage!,
                style: const TextStyle(fontSize: 12, color: Color(0xFFC8E6C9)),
              ),
            ),
          ],
          const SizedBox(height: 16),
          const Text(
            'Included Plate Groups',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 6),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text('Frame Subpanels (${calc.subpanels.length} pcs)'),
            subtitle: const Text(
              'TL/ML/BL/TR/MR/BR • 1 wall, 30% Lightning, Arachne',
              style: TextStyle(fontSize: 11),
            ),
            value: _includeSubpanels,
            onChanged: (v) => setState(() => _includeSubpanels = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Outer Borders, Seams & LED Rails'),
            subtitle: const Text(
              '10% Gyroid borders + front joint seams + LED standoff rails',
              style: TextStyle(fontSize: 11),
            ),
            value: _includeBorders,
            onChanged: (v) => setState(() => _includeBorders = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text('Wall Hangers (TL + ${calc.wallHangerVariant} TR)'),
            subtitle: const Text(
              '3.6mm reinforced French cleats + drill templates • 5 walls, 15% Gyroid',
              style: TextStyle(fontSize: 11),
            ),
            value: _includeHangers,
            onChanged: (v) => setState(() => _includeHangers = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              'Background Triangles (${cfg.fullTriangleCount} Full + ${cfg.halfTriangleCount} Half)',
            ),
            subtitle: const Text(
              'Dedicated 0.10mm layer height plate(s) • 30% Lightning, Arachne',
              style: TextStyle(fontSize: 11),
            ),
            value: _includeBgTriangles,
            onChanged: (v) => setState(() => _includeBgTriangles = v ?? true),
          ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              'Designed Pattern Inserts (${calc.totalDesignedInserts} pcs)',
            ),
            subtitle: const Text(
              'Auto-grouped by color (single material per plate) + exact half-cuts',
              style: TextStyle(fontSize: 11),
            ),
            value: _includePatternInserts,
            onChanged: (v) =>
                setState(() => _includePatternInserts = v ?? true),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Plate Edge Keepout Margin',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '${_edgeMarginMm.round()} mm (avoids oily edges)',
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFFD99B5E)),
                ),
              ),
            ],
          ),
          Slider(
            value: _edgeMarginMm,
            min: 6,
            max: 24,
            divisions: 9,
            onChanged: (v) => setState(() => _edgeMarginMm = v),
          ),

          const Divider(height: 28),
          // Optional MakerWorld 3MF Frame Profile Merger
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF231F1D),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF3A332E)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.merge_type, size: 18, color: Color(0xFF4DB6AC)),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Optional: Merge Official MakerWorld .3mf',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Want to combine Paper View\'s official MakerWorld #1614814 frame profile with your auto-generated Pattern Inserts & BG Triangles? Import the downloaded .3mf here.',
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.white.withValues(alpha: 0.65),
                  ),
                ),
                const SizedBox(height: 8),
                if (ctrl.makerWorldInfo != null) ...[
                  Text(
                    'Loaded: ${ctrl.makerWorldInfo!.fileName} (${ctrl.makerWorldInfo!.plateCount} plates, ${ctrl.makerWorldInfo!.objectCount} objects)',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF80CBC4),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: _isExporting
                              ? null
                              : () => _downloadThreeMf(mergeMakerWorld: true),
                          icon: const Icon(Icons.layers, size: 18),
                          label: const Text('Export Merged .3mf'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: 'Remove imported profile',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: ctrl.clearMakerWorldProfile,
                      ),
                    ],
                  ),
                ] else
                  OutlinedButton.icon(
                    onPressed: _pickMakerWorldFile,
                    icon: const Icon(Icons.upload_file, size: 18),
                    label: const Text('Import MakerWorld Frame .3mf'),
                  ),
              ],
            ),
          ),

          const Divider(height: 28),
          const Text(
            'Filament Shopping List',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 8),
          for (final f in calc.filamentEstimates)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: f.color,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: Colors.white24),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${f.name} (${f.colorHex})',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          f.usedFor.join(' • '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: Colors.white.withValues(alpha: 0.55),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '~${f.grams.round()} g (${f.spoolsNeeded} spool${f.spoolsNeeded > 1 ? "s" : ""})',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFD99B5E),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => ctrl.setWorkflowStep(AppWorkflowStep.assembly),
            icon: const Icon(Icons.menu_book),
            label: const Text('Open Step-by-Step Assembly Guide →'),
          ),
        ],
      ),
    );

    final rightGalleryPane = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          color: const Color(0xFF211E1C),
          child: Wrap(
            spacing: 16,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Build Plate Preview (${previewResult.plates.length} Plates)',
                style:
                    const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              _chip(
                Icons.crop_square,
                'Bed: ${cfg.effectiveBedSizeMm.round()}×${cfg.effectiveBedSizeMm.round()} mm',
              ),
              _chip(
                Icons.widgets,
                '${previewResult.totalObjectInstances} parts (${previewResult.uniqueMeshCount} unique meshes)',
              ),
              _chip(
                Icons.palette,
                '${previewResult.filamentHexes.length} filament color${previewResult.filamentHexes.length == 1 ? "" : "s"}',
              ),
              _chip(
                Icons.file_present,
                '~${(previewResult.bytes.length / 1024).toStringAsFixed(0)} KB .3mf',
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: previewResult.plates.isEmpty
              ? const Center(
                  child: Text(
                    'Enable at least one plate group on the left to preview build plates.',
                    style: TextStyle(color: Colors.white54),
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.all(20),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 300,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 0.80,
                  ),
                  itemCount: previewResult.plates.length,
                  itemBuilder: (context, idx) {
                    final plate = previewResult.plates[idx];
                    return _BuildPlateCard(
                      plate: plate,
                      meshes: previewResult.meshes,
                      bedSizeMm: cfg.effectiveBedSizeMm,
                      edgeMarginMm: _edgeMarginMm,
                      onTap: () => _showPlateInspector(
                        context,
                        plate,
                        previewResult.meshes,
                        cfg.effectiveBedSizeMm,
                      ),
                    );
                  },
                ),
        ),
      ],
    );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: 410, child: leftConfigPane),
          const VerticalDivider(width: 1),
          Expanded(child: rightGalleryPane),
        ],
      );
    }

    return SingleChildScrollView(
      child: Column(
        children: [
          leftConfigPane,
          const Divider(height: 1),
          SizedBox(height: 600, child: rightGalleryPane),
        ],
      ),
    );
  }

  Widget _chip(IconData icon, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: const Color(0xFFD99B5E)),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 12, color: Colors.white70)),
      ],
    );
  }

  void _showPlateInspector(
    BuildContext context,
    BuildPlatePlan plate,
    Map<String, Mesh3D> meshes,
    double bedSizeMm,
  ) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1F1C1A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 700),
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
                        'Plate ${plate.plateId}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          color: Color(0xFFD99B5E),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        plate.name,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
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
                        painter: _PlateMiniMapPainter(
                          plate: plate,
                          meshes: meshes,
                          bedSizeMm: bedSizeMm,
                          edgeMarginMm: _edgeMarginMm,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Filament: ${plate.filamentName} • ${plate.items.length} parts • '
                  'Layer ${plate.settings.layerHeight}mm • ${plate.settings.wallGenerator} walls (${plate.settings.wallLoops}) • '
                  '${plate.settings.infillDensity} ${plate.settings.infillPattern} infill',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BuildPlateCard extends StatelessWidget {
  final BuildPlatePlan plate;
  final Map<String, Mesh3D> meshes;
  final double bedSizeMm;
  final double edgeMarginMm;
  final VoidCallback onTap;

  const _BuildPlateCard({
    required this.plate,
    required this.meshes,
    required this.bedSizeMm,
    required this.edgeMarginMm,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF211E1C),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF332D29)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
              child: Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF3A2D23),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      'P${plate.plateId}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFD99B5E),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      plate.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: CustomPaint(
                    painter: _PlateMiniMapPainter(
                      plate: plate,
                      meshes: meshes,
                      bedSizeMm: bedSizeMm,
                      edgeMarginMm: edgeMarginMm,
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: plate.filamentColor,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white38),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          plate.filamentName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                      Text(
                        '${plate.items.length} pcs',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${plate.settings.layerHeight}mm • ${plate.settings.wallGenerator} • ${plate.settings.infillDensity} ${plate.settings.infillPattern}',
                    style: TextStyle(
                      fontSize: 10,
                      color: Colors.white.withValues(alpha: 0.55),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlateMiniMapPainter extends CustomPainter {
  final BuildPlatePlan plate;
  final Map<String, Mesh3D> meshes;
  final double bedSizeMm;
  final double edgeMarginMm;

  _PlateMiniMapPainter({
    required this.plate,
    required this.meshes,
    required this.bedSizeMm,
    required this.edgeMarginMm,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    final ox = (size.width - side) * 0.5;
    final oy = (size.height - side) * 0.5;
    final scale = side / bedSizeMm;

    // PEI Build plate background
    final bedRect = Rect.fromLTWH(ox, oy, side, side);
    final bedRRect = RRect.fromRectAndRadius(bedRect, const Radius.circular(6));
    canvas.drawRRect(bedRRect, Paint()..color = const Color(0xFF171615));

    canvas.save();
    canvas.clipRRect(bedRRect);

    // 25mm grid lines
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.06)
      ..strokeWidth = 0.8;
    for (var mm = 25.0; mm < bedSizeMm; mm += 25.0) {
      final d = mm * scale;
      canvas.drawLine(Offset(ox + d, oy), Offset(ox + d, oy + side), gridPaint);
      canvas.drawLine(Offset(ox, oy + d), Offset(ox + side, oy + d), gridPaint);
    }

    // Safe edge keepout boundary
    final marginPx = edgeMarginMm * scale;
    canvas.drawRect(
      Rect.fromLTWH(
        ox + marginPx,
        oy + marginPx,
        side - 2 * marginPx,
        side - 2 * marginPx,
      ),
      Paint()
        ..color = const Color(0xFFD99B5E).withValues(alpha: 0.22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    // Render ACTUAL top-down 3D mesh geometry for every placed item on this plate!
    final baseCol = plate.filamentColor;
    final lum = baseCol.computeLuminance();
    final drawCol = lum < 0.04
        ? Color.lerp(baseCol, const Color(0xFF5A5A62), 0.55)!
        : baseCol;

    final fillPaint = Paint()
      ..color = drawCol.withValues(alpha: 0.92)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final edgePaint = Paint()
      ..color = Colors.white.withValues(alpha: lum < 0.08 ? 0.25 : 0.12)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.45
      ..isAntiAlias = true;

    for (final item in plate.items) {
      final mesh = meshes[item.meshKey];
      if (mesh == null || mesh.isEmpty) continue;

      final rad = item.rotZDeg * math.pi / 180.0;
      final cosA = math.cos(rad);
      final sinA = math.sin(rad);

      final path = Path();
      final verts = mesh.vertices;
      for (final tri in mesh.triangles) {
        final a = verts[tri.v1];
        final b = verts[tri.v2];
        final c = verts[tri.v3];
        if (a.z < 0.01 ||
            (a.z - b.z).abs() > 1e-3 ||
            (a.z - c.z).abs() > 1e-3) {
          continue;
        }
        final cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
        if (cross <= 0) continue;

        final ax = ox + (item.xMm + a.x * cosA - a.y * sinA) * scale;
        final ay = oy + (item.yMm + a.x * sinA + a.y * cosA) * scale;
        final bx = ox + (item.xMm + b.x * cosA - b.y * sinA) * scale;
        final by = oy + (item.yMm + b.x * sinA + b.y * cosA) * scale;
        final cx = ox + (item.xMm + c.x * cosA - c.y * sinA) * scale;
        final cy = oy + (item.yMm + c.x * sinA + c.y * cosA) * scale;

        path
          ..moveTo(ax, ay)
          ..lineTo(bx, by)
          ..lineTo(cx, cy)
          ..close();
      }
      canvas.drawPath(path, fillPaint);
      canvas.drawPath(path, edgePaint);
    }

    canvas.restore();

    // Outer plate border
    canvas.drawRRect(
      bedRRect,
      Paint()
        ..color = Colors.white24
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant _PlateMiniMapPainter old) => true;
}
