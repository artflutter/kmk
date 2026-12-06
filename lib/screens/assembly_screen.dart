import 'package:flutter/material.dart';
import '../data/kumiko_palette.dart';
import '../data/kumiko_patterns.dart';
import '../engine/panel_calculator.dart';
import '../state/kumiko_controller.dart';
import '../widgets/kumiko_panel_canvas.dart';
import '../widgets/kumiko_pattern_thumbnail.dart';

class AssemblyScreen extends StatefulWidget {
  final KumikoController controller;
  const AssemblyScreen({super.key, required this.controller});

  @override
  State<AssemblyScreen> createState() => _AssemblyScreenState();
}

class _AssemblyScreenState extends State<AssemblyScreen> {
  String? _filterPatternId;
  String? _filterColorHex;

  static const _stepTitles = [
    '1. Print Checklist & Sorting',
    '2. Lay Out & Join Subpanel Rows',
    '3. Attach Outer Borders & Glue Joints',
    '4. Snap In Front Joint Seams',
    '5. Seat Background Triangles',
    '6. Install Pattern Inserts (Interactive Map)',
    '7. Flip Panel, Wall Hangers & LEDs',
    '8. Mount Wall Cleats & Hang Panel',
  ];

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final cfg = ctrl.config;
    final calc = ctrl.calc;
    final step = ctrl.project.assemblyStepIndex.clamp(0, _stepTitles.length - 1);
    final wide = MediaQuery.of(context).size.width >= 960;

    final stepListPane = Container(
      color: const Color(0xFF1D1A18),
      child: ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: _stepTitles.length,
        separatorBuilder: (_, _) => const SizedBox(height: 6),
        itemBuilder: (context, idx) {
          final active = idx == step;
          final passed = idx < step;
          return InkWell(
            onTap: () => ctrl.setAssemblyStep(idx),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                color: active
                    ? const Color(0xFF3A2D23)
                    : const Color(0xFF24201E),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: active ? const Color(0xFFD99B5E) : Colors.white10,
                ),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 12,
                    backgroundColor: active
                        ? const Color(0xFFD99B5E)
                        : passed
                            ? const Color(0xFF4CAF50)
                            : Colors.white12,
                    child: passed
                        ? const Icon(Icons.check, size: 14, color: Colors.black)
                        : Text(
                            '${idx + 1}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: active ? Colors.black : Colors.white70,
                            ),
                          ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _stepTitles[idx].substring(3),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    final mainContent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Step Header + Prev/Next Navigation
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          color: const Color(0xFF211E1C),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'STEP ${step + 1} OF ${_stepTitles.length}',
                      style: const TextStyle(
                        fontSize: 11,
                        letterSpacing: 1.1,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFD99B5E),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _stepTitles[step].substring(3),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: step > 0 ? () => ctrl.setAssemblyStep(step - 1) : null,
                icon: const Icon(Icons.arrow_back, size: 16),
                label: const Text('Back'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: step < _stepTitles.length - 1
                    ? () => ctrl.setAssemblyStep(step + 1)
                    : null,
                icon: const Icon(Icons.arrow_forward, size: 16),
                label: Text(
                  step == _stepTitles.length - 1 ? 'Complete!' : 'Next Step',
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: _buildStepBody(step, ctrl, calc, cfg),
          ),
        ),
      ],
    );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: 280, child: stepListPane),
          const VerticalDivider(width: 1),
          Expanded(child: mainContent),
        ],
      );
    }

    return Column(
      children: [
        SizedBox(
          height: 54,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            itemCount: _stepTitles.length,
            itemBuilder: (_, idx) => Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text('Step ${idx + 1}'),
                selected: idx == step,
                onSelected: (_) => ctrl.setAssemblyStep(idx),
              ),
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(child: mainContent),
      ],
    );
  }

  Widget _buildStepBody(
    int step,
    KumikoController ctrl,
    PanelCalculationResult calc,
    dynamic cfg,
  ) {
    switch (step) {
      case 0:
        return _step1PrintChecklist(ctrl, calc);
      case 1:
        return _visualSplit(
          canvas: KumikoPanelCanvas(
            grid: ctrl.grid,
            calc: calc,
            cells: const {},
            showSubpanelOverlay: true,
            interactive: false,
          ),
          instructions: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _instructionCard(
                  'Arrange Your ${calc.subpanels.length} Subpanels (${calc.nCols} cols × ${calc.nRows} rows)',
                  [
                    'Lay out all printed subpanels on a flat table grouped by location: TL, ML, BL, TR, MR, BR.',
                    'CRITICAL ORIENTATION: Large dovetails on TL & TR subpanels MUST point UP ↑. Large dovetails on BL & BR subpanels MUST point DOWN ↓.',
                    'Snap each horizontal row together first (left to right) before joining rows vertically.',
                    'Your bottom-right (BR) subpanel is ${calc.lastColWidth} wide × ${calc.lastRowHeight} tall.',
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in SubpanelType.values)
                      Chip(
                        avatar: CircleAvatar(backgroundColor: t.previewColor),
                        label: Text(
                          '${t.code}: ${t.dovetailHint}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );

      case 2:
        return _visualSplit(
          canvas: KumikoPanelCanvas(
            grid: ctrl.grid,
            calc: calc,
            cells: const {},
            showSubpanelOverlay: true,
            showGluePoints: true,
            interactive: false,
          ),
          instructions: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _instructionCard(
                'Join Borders & Super-Glue Subpanel Rows',
                [
                  'Slide the TL, TR, BL, BR corner borders and straight horizontal/vertical border rails around the assembled subpanels.',
                  'Place cardboard or scrap paper underneath to protect your work surface.',
                  'Apply a small drop of super glue at each RED dot shown on the map between vertical subpanel rows — this stabilizes the center of the panel when lifting.',
                  if (calc.hasUnsupportedBrCorner)
                    'UNSUPPORTED BR CORNER: Because your BR subpanel is 1 unit wide/tall, add a drop of super glue to secure the BR corner!',
                  if (calc.needsSuperGlueForSize)
                    'LARGE PANEL (>3 ft wide): Use extra care when lifting; support the middle with cardboard or a wooden board.',
                ],
              ),
            ],
          ),
        );

      case 3:
        return _visualSplit(
          canvas: KumikoPanelCanvas(
            grid: ctrl.grid,
            calc: calc,
            cells: const {},
            showSubpanelOverlay: true,
            interactive: false,
          ),
          instructions: _instructionCard(
            'Install Front Joint Seams',
            [
              'Press the zigzag seam cover strips into the front joints between subpanels to hide every seam seamlessly.',
              'Top-row and bottom-row seams are mirror images of each other — if a seam does not drop in cleanly, try it on the opposite edge.',
              'Optional: add a tiny dab of super glue under each seam once satisfied with the fit so seams cannot pop out when hanging.',
            ],
          ),
        );

      case 4:
        return _visualSplit(
          canvas: KumikoPanelCanvas(
            grid: ctrl.grid,
            calc: calc,
            cells: const {},
            backlightPreview: ctrl.backlightPreview,
            interactive: false,
          ),
          instructions: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _instructionCard(
                  'Seat Background Triangles (${ctrl.config.fullTriangleCount} Full + ${ctrl.config.halfTriangleCount} Half)',
                  [
                    'Drop one thin 0.1mm-layer background triangle into the back of every cell in your frame.',
                    'Push all 3 corners cleanly down to the bottom ledge of each triangle (using a thin flat tool or stamping tool) so none sit crooked or creased.',
                    'Especially important if backlighting: flip or peek underneath to confirm every triangle sits flat before locking them in with pattern inserts!',
                  ],
                ),
                const SizedBox(height: 12),
                for (final e in calc.bgColorCounts.entries)
                  ListTile(
                    dense: true,
                    leading: CircleAvatar(
                      radius: 10,
                      backgroundColor: e.value.color,
                    ),
                    title: Text(nearestFilamentName(e.value.color)),
                    trailing: Text(
                      '${e.value.fullCount} Full • ${e.value.halfCount} Half',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
              ],
            ),
          ),
        );

      case 5:
        return _step6InteractiveInsertMap(ctrl, calc);

      case 6:
        return _visualSplit(
          canvas: KumikoPanelCanvas(
            grid: ctrl.grid,
            calc: calc,
            cells: ctrl.project.cells,
            backlightPreview: true,
            interactive: false,
          ),
          instructions: _instructionCard(
            'Flip Panel, Attach Hangers & Optional LED Strip',
            [
              'Carefully flip the completed panel face-down onto a soft surface (support the center with cardboard/wood for wide panels).',
              'Attach the TL Wall Hanger at the top-left rear corner and the ${calc.wallHangerVariant} TR Wall Hanger at the top-right rear corner (auto-selected for width W=${ctrl.config.widthTriangles}).',
              'Snap in the remaining Border Background standoff rails around the back perimeter.',
              'Optional LED Backlighting: route an LED strip inside the Border Background channel starting from the bottom center (cut a small notch for the wire). Total perimeter: ${ctrl.config.perimeterMeters.toStringAsFixed(2)} m${calc.needsLongLedStrip ? " (>5m: daisy-chain two strips!)" : " (fits a single 5m LED strip!)"}.',
            ],
          ),
        );

      case 7:
      default:
        final wMm = ctrl.config.totalWidthMm;
        final hMm = ctrl.config.totalHeightMm;
        return _visualSplit(
          canvas: KumikoPanelCanvas(
            grid: ctrl.grid,
            calc: calc,
            cells: ctrl.project.cells,
            backlightPreview: ctrl.backlightPreview,
            interactive: false,
          ),
          instructions: _instructionCard(
            'Mount Wall Cleats & Hang Your Kumiko Art',
            [
              'Exact Outer Frame Dimensions:\n'
                  '  • Width: ${wMm.toStringAsFixed(1)} mm (${(wMm / 10).toStringAsFixed(1)} cm / ${(wMm / 25.4).toStringAsFixed(2)}")\n'
                  '  • Height: ${hMm.toStringAsFixed(1)} mm (${(hMm / 10).toStringAsFixed(1)} cm / ${(hMm / 25.4).toStringAsFixed(2)}")\n'
                  '  • Total Depth: ${ctrl.config.totalDepthMm.toStringAsFixed(0)} mm',
              'Use a spirit level to mark the top-left and top-right corners on your wall.',
              'Hold the TL marking template against the top-left mark and the ${calc.wallHangerVariant} TR marking template against the top-right mark, then mark the screw slot centers.',
              'Drill, insert drywall anchors, and screw both wall cleats firmly into the wall.',
              'Lift the panel evenly and engage ALL rungs of both French cleats (never hang only by the top rung!). Adjust cleat slots slightly if needed to level perfectly.',
            ],
          ),
        );
    }
  }

  Widget _step1PrintChecklist(
    KumikoController ctrl,
    PanelCalculationResult calc,
  ) {
    final completed = ctrl.project.completedPlates;
    final totalItems = calc.framePlates.length +
        calc.bgColorCounts.length +
        calc.insertGroups.length;
    final doneCount = completed.length;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Track every plate as it finishes printing on your Smooth PEI plate. Keep components from each plate grouped together on your workbench!',
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Chip(
                label: Text(
                  '$doneCount / $totalItems Printed',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const Text(
            'Frame, Border & Hanger Plates',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 8),
          for (final p in calc.framePlates)
            Card(
              color: const Color(0xFF231F1D),
              child: CheckboxListTile(
                value: completed.contains(p.plateId),
                onChanged: (_) => ctrl.togglePlateCompleted(p.plateId),
                title: Text(
                  '${p.title}  —  ${p.formulaText}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                subtitle: Text(
                  '${p.selectionNote.isNotEmpty ? "${p.selectionNote}\n" : ""}${p.printProfileNote}',
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.white.withValues(alpha: 0.6),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 14),
          const Text(
            'Background Triangles (0.10mm Layer Height)',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 8),
          for (final e in calc.bgColorCounts.entries)
            Card(
              color: const Color(0xFF231F1D),
              child: CheckboxListTile(
                value: completed.contains('bg_${e.key}'),
                onChanged: (_) => ctrl.togglePlateCompleted('bg_${e.key}'),
                secondary: CircleAvatar(
                  radius: 12,
                  backgroundColor: e.value.color,
                ),
                title: Text(
                  'BG Triangles — ${nearestFilamentName(e.value.color)} (${e.value.fullCount} Full + ${e.value.halfCount} Half)',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                subtitle: const Text(
                  PanelCalculator.bgInsertSettingsNote,
                  style: TextStyle(fontSize: 11, color: Colors.white60),
                ),
              ),
            ),
          if (calc.insertGroups.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text(
              'Designed Pattern Inserts (0.20mm Layer Height)',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            const SizedBox(height: 8),
            for (final grp in calc.insertGroups)
              Card(
                color: const Color(0xFF231F1D),
                child: CheckboxListTile(
                  value: completed.contains('ins_${grp.patternId}_${grp.colorHex}'),
                  onChanged: (_) => ctrl.togglePlateCompleted(
                    'ins_${grp.patternId}_${grp.colorHex}',
                  ),
                  secondary: CircleAvatar(
                    radius: 12,
                    backgroundColor: grp.color,
                  ),
                  title: Text(
                    '${grp.makerWorldLabel} ${grp.patternName} — ${nearestFilamentName(grp.color)} (${grp.fullCount} Full${grp.halfCount > 0 ? ", ${grp.halfCount} Half" : ""})',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                  subtitle: Text(
                    '${PanelCalculator.patternInsertSettingsNote}${grp.needsGlueWarning ? " • Tip: delicate insert, glue if loose" : ""}',
                    style: const TextStyle(fontSize: 11, color: Colors.white60),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _step6InteractiveInsertMap(
    KumikoController ctrl,
    PanelCalculationResult calc,
  ) {
    return _visualSplit(
      canvas: KumikoPanelCanvas(
        grid: ctrl.grid,
        calc: calc,
        cells: ctrl.project.cells,
        highlightPatternId: _filterPatternId,
        highlightColorHex: _filterColorHex,
        interactive: false,
      ),
      instructions: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Tap any insert group below to spotlight ONLY its exact locations on the panel!',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
              if (_filterPatternId != null || _filterColorHex != null)
                TextButton(
                  onPressed: () => setState(() {
                    _filterPatternId = null;
                    _filterColorHex = null;
                  }),
                  child: const Text('Show All'),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (calc.insertGroups.isEmpty)
            const Text(
              'No pattern inserts designed yet — go back to Step 2 (Design) to add patterns!',
              style: TextStyle(color: Colors.white54),
            )
          else
            Expanded(
              child: ListView.builder(
                itemCount: calc.insertGroups.length,
                itemBuilder: (context, i) {
                  final grp = calc.insertGroups[i];
                  final selected = _filterPatternId == grp.patternId &&
                      _filterColorHex == grp.colorHex;
                  final pat = kKumikoPatternById[grp.patternId];
                  return Card(
                    color: selected
                        ? const Color(0xFF3E3024)
                        : const Color(0xFF231F1D),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(
                        color: selected
                            ? const Color(0xFFFFD166)
                            : Colors.white10,
                        width: selected ? 2 : 1,
                      ),
                    ),
                    child: ListTile(
                      onTap: () {
                        setState(() {
                          if (selected) {
                            _filterPatternId = null;
                            _filterColorHex = null;
                          } else {
                            _filterPatternId = grp.patternId;
                            _filterColorHex = grp.colorHex;
                          }
                        });
                      },
                      leading: pat != null
                          ? KumikoPatternThumbnail(
                              pattern: pat,
                              insertColor: grp.color,
                              size: 40,
                            )
                          : CircleAvatar(backgroundColor: grp.color),
                      title: Text(
                        '${grp.makerWorldLabel} ${grp.patternName}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                      subtitle: Text(
                        '${nearestFilamentName(grp.color)} • ${grp.fullCount} Full'
                        '${grp.leftHalfCount > 0 ? ", ${grp.leftHalfCount} Left-Half" : ""}'
                        '${grp.rightHalfCount > 0 ? ", ${grp.rightHalfCount} Right-Half" : ""}',
                        style: const TextStyle(fontSize: 11),
                      ),
                      trailing: selected
                          ? const Icon(
                              Icons.visibility,
                              color: Color(0xFFFFD166),
                            )
                          : const Icon(Icons.touch_app, size: 18),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _visualSplit({
    required Widget canvas,
    required Widget instructions,
  }) {
    final wide = MediaQuery.of(context).size.width >= 900;
    final framedCanvas = Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141211),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF332D29)),
      ),
      padding: const EdgeInsets.all(14),
      child: canvas,
    );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: 3, child: framedCanvas),
          const SizedBox(width: 20),
          Expanded(flex: 2, child: instructions),
        ],
      );
    }

    return Column(
      children: [
        Expanded(flex: 2, child: framedCanvas),
        const SizedBox(height: 14),
        Expanded(flex: 2, child: instructions),
      ],
    );
  }

  Widget _instructionCard(String heading, List<String> bullets) {
    return SingleChildScrollView(
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFF211E1C),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF332D29)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              heading,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            for (final b in bullets)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 5),
                      child: Icon(
                        Icons.circle,
                        size: 7,
                        color: Color(0xFFD99B5E),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        b,
                        style: const TextStyle(fontSize: 13, height: 1.45),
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
