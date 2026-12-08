import 'dart:ui';

import 'integrated_triangle_backing.dart';
import 'mesh_builder.dart';

typedef BackingColorChoice = ({Color color, String cellKey});

/// A physical comb and its coloured additions, plus their external union for
/// packing and previews. Material parts have shared surfaces, not overlapping
/// interiors. Same-colour additions are fused directly into the frame mesh.
class ColoredBackingComponent {
  final Mesh3D combined;
  final Mesh3D frame;
  final List<({BackingColorChoice choice, Mesh3D mesh})> parts;
  final List<MeshColorPatch> patches;
  int get count => patches.length;

  const ColoredBackingComponent({
    required this.combined,
    required this.frame,
    required this.parts,
    required this.patches,
  });
}

ColoredBackingComponent colorTriangleBackings(
  Mesh3D source, {
  required double thicknessMm,
  required Color frameColor,
  required BackingColorChoice? Function(TriangleBacking) choose,
}) {
  final choices = <BackingColorChoice?>[];
  final combined = integrateTriangleBackings(
    source,
    backgroundThicknessMm: thicknessMm,
    shouldIntegrate: (backing) {
      final choice = choose(backing);
      choices.add(choice);
      return choice != null;
    },
  );
  var index = 0;
  final frame = integrateTriangleBackings(
    source,
    backgroundThicknessMm: thicknessMm,
    shouldIntegrate: (_) {
      final choice = choices[index++];
      return choice != null && choice.color == frameColor;
    },
  );
  final selected = choices.whereType<BackingColorChoice>().toList();
  return ColoredBackingComponent(
    combined: combined.mesh,
    frame: frame.mesh,
    parts: [
      for (var i = 0; i < selected.length; i++)
        if (selected[i].color != frameColor)
          (choice: selected[i], mesh: combined.backings[i].addedMaterial),
    ],
    patches: [
      for (var i = 0; i < selected.length; i++)
        MeshColorPatch(
          polygon: combined.backings[i].footprint,
          color: selected[i].color,
          cellKey: selected[i].cellKey,
        ),
    ],
  );
}
