import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';
import 'package:kmk/engine/mesh_builder.dart';
import 'package:kmk/engine/mesh_repair.dart';

// A nearby origin keeps this check independent of large CAD coordinate offsets.
double volume(List<Vec3> vertices, List<Tri3> triangles) {
  final o = vertices.first;
  return triangles.fold(0, (v, t) {
    final av = vertices[t.v1], bv = vertices[t.v2], cv = vertices[t.v3];
    final ax = av.x - o.x, ay = av.y - o.y, az = av.z - o.z;
    final bx = bv.x - o.x, by = bv.y - o.y, bz = bv.z - o.z;
    final cx = cv.x - o.x, cy = cv.y - o.y, cz = cv.z - o.z;
    return v +
        (ax * (by * cz - bz * cy) +
                ay * (bz * cx - bx * cz) +
                az * (bx * cy - by * cx)) /
            6;
  });
}

void main() {
  test(
    'the downloadable trial already contains only closed, oriented meshes',
    () {
      final zip = ZipDecoder().decodeBytes(
        File('artifacts/integrated-backing-trial.3mf').readAsBytesSync(),
      );
      for (final file in zip.files.where((f) => f.name.endsWith('.model'))) {
        final xml = XmlDocument.parse(utf8.decode(file.content as List<int>));
        for (final mesh in xml.findAllElements('mesh')) {
          final faces = [
            for (final t in mesh.findAllElements('triangle'))
              Tri3(
                int.parse(t.getAttribute('v1')!),
                int.parse(t.getAttribute('v2')!),
                int.parse(t.getAttribute('v3')!),
              ),
          ];
          expect(
            meshEdgeDiagnostics(faces).isClosedAndOriented,
            isTrue,
            reason: file.name,
          );
        }
      }
    },
  );
  test('removes a zero-thickness flap without changing the tetrahedron', () {
    const v = [
      Vec3(0, 0, 0),
      Vec3(1, 0, 0),
      Vec3(0, 1, 0),
      Vec3(0, 0, 1),
      Vec3(.5, -1, 0),
    ];
    const solid = [Tri3(0, 2, 1), Tri3(0, 1, 3), Tri3(0, 3, 2), Tri3(1, 2, 3)];
    final bad = [...solid, const Tri3(0, 1, 4), const Tri3(0, 4, 1)];
    expect(meshEdgeDiagnostics(bad).nonManifoldEdges, 1);
    final result = repairZeroThicknessSheets(v, bad);
    expect(result.removedFaces, 2);
    expect(result.sourceFaceIndices, [0, 1, 2, 3]);
    expect(meshEdgeDiagnostics(result.triangles).isClosedAndOriented, isTrue);
    expect(volume(v, result.triangles), volume(v, solid));
  });

  test('does not delete real solids that share a non-manifold edge', () {
    const v = [
      Vec3(0, 0, 0),
      Vec3(1, 0, 0),
      Vec3(0, 1, 0),
      Vec3(0, 0, 1),
      Vec3(0, -1, 0),
      Vec3(0, 0, -1),
    ];
    const faces = [
      Tri3(0, 2, 1),
      Tri3(0, 1, 3),
      Tri3(0, 3, 2),
      Tri3(1, 2, 3),
      Tri3(0, 4, 1),
      Tri3(0, 1, 5),
      Tri3(0, 5, 4),
      Tri3(1, 4, 5),
    ];
    final result = repairZeroThicknessSheets(v, faces);
    expect(result.changed, isFalse);
    expect(meshEdgeDiagnostics(result.triangles).nonManifoldEdges, 1);
    expect(volume(v, result.triangles), closeTo(1 / 3, 1e-12));
  });

  for (final profile in ['180by180_v1', '250by250_v1']) {
    test('$profile has zero bad edges after volume-preserving repair', () {
      final zip = ZipDecoder().decodeBytes(
        File('assets/makerworld/$profile.3mf').readAsBytesSync(),
      );
      var repaired = 0;
      for (final file in zip.files.where(
        (f) => f.name.startsWith('3D/Objects/') && f.name.endsWith('.model'),
      )) {
        final xml = XmlDocument.parse(utf8.decode(file.content as List<int>));
        for (final mesh in xml.findAllElements('mesh')) {
          final vertices = mesh
              .findAllElements('vertex')
              .map(
                (v) => Vec3(
                  double.parse(v.getAttribute('x')!),
                  double.parse(v.getAttribute('y')!),
                  double.parse(v.getAttribute('z')!),
                ),
              )
              .toList();
          final triangles = mesh
              .findAllElements('triangle')
              .map(
                (t) => Tri3(
                  int.parse(t.getAttribute('v1')!),
                  int.parse(t.getAttribute('v2')!),
                  int.parse(t.getAttribute('v3')!),
                ),
              )
              .toList();
          final result = repairZeroThicknessSheets(vertices, triangles);
          final diagnostic = meshEdgeDiagnostics(result.triangles);
          expect(diagnostic.nonManifoldEdges, 0, reason: file.name);
          expect(diagnostic.openEdges, 0, reason: file.name);
          expect(diagnostic.sameDirectionEdges, 0, reason: file.name);
          expect(
            volume(vertices, result.triangles),
            closeTo(volume(vertices, triangles), 1e-5),
            reason: file.name,
          );
          expect(
            repairZeroThicknessSheets(vertices, result.triangles).changed,
            isFalse,
            reason: 'idempotent ${file.name}',
          );
          if (result.changed) repaired++;
        }
      }
      expect(
        repaired,
        greaterThan(0),
        reason: 'The source template defects must actually be exercised.',
      );
    });
  }
}
