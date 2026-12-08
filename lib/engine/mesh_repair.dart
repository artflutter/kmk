import 'dart:math' as math;

import 'mesh_builder.dart';

class MeshEdgeDiagnostics {
  final int openEdges;
  final int nonManifoldEdges;
  final int sameDirectionEdges;
  const MeshEdgeDiagnostics(
    this.openEdges,
    this.nonManifoldEdges,
    this.sameDirectionEdges,
  );
  bool get isClosedAndOriented =>
      openEdges == 0 && nonManifoldEdges == 0 && sameDirectionEdges == 0;
}

class MeshRepairResult {
  final List<Tri3> triangles;

  /// Original face indices, for retaining face properties when writing 3MF.
  final List<int> sourceFaceIndices;
  final int removedFaces;
  const MeshRepairResult(
    this.triangles,
    this.sourceFaceIndices,
    this.removedFaces,
  );
  bool get changed => removedFaces > 0;
}

typedef _Edge = (int, int);

List<int> _indices(Tri3 t) => [t.v1, t.v2, t.v3];
List<_Edge> _edges(Tri3 t) => [
  for (final (a, b) in [(t.v1, t.v2), (t.v2, t.v3), (t.v3, t.v1)])
    a < b ? (a, b) : (b, a),
];

MeshEdgeDiagnostics meshEdgeDiagnostics(List<Tri3> triangles) {
  final counts = <_Edge, (int, int)>{};
  for (final t in triangles) {
    for (final (a, b) in [(t.v1, t.v2), (t.v2, t.v3), (t.v3, t.v1)]) {
      final key = a < b ? (a, b) : (b, a);
      final prev = counts[key] ?? (0, 0);
      counts[key] = a < b ? (prev.$1 + 1, prev.$2) : (prev.$1, prev.$2 + 1);
    }
  }
  return MeshEdgeDiagnostics(
    counts.values.where((n) => n.$1 + n.$2 == 1).length,
    counts.values.where((n) => n.$1 + n.$2 > 2).length,
    counts.values.where((n) => n.$1 > 1 || n.$2 > 1).length,
  );
}

Vec3 _normal(List<Vec3> v, Tri3 t) {
  final a = v[t.v1], b = v[t.v2], c = v[t.v3];
  final ux = b.x - a.x, uy = b.y - a.y, uz = b.z - a.z;
  final vx = c.x - a.x, vy = c.y - a.y, vz = c.z - a.z;
  return Vec3(uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx);
}

double _dot(Vec3 a, Vec3 b) => a.x * b.x + a.y * b.y + a.z * b.z;

/// Removes closed, zero-volume sheets attached to non-manifold edges in the
/// source CAD. No point is moved, no hole is capped, and no global welding is
/// performed. Only exactly coincident vertices within an identified sheet are
/// joined. Ordinary intersecting solids are deliberately left for diagnosis.
MeshRepairResult repairZeroThicknessSheets(
  List<Vec3> vertices,
  List<Tri3> source,
) {
  final faces = List<Tri3>.of(source);
  final active = {for (var i = 0; i < faces.length; i++) i};

  Map<int, int>? closedSheet(Set<int> group) {
    final canonical = <(double, double, double), int>{};
    final remap = <int, int>{};
    final ids = {for (final i in group) ..._indices(faces[i])}.toList()..sort();
    for (final i in ids) {
      final p = vertices[i];
      remap[i] = canonical.putIfAbsent((p.x, p.y, p.z), () => i);
    }
    final merged = <Tri3>[];
    for (final i in group) {
      final t = faces[i];
      final a = remap[t.v1]!, b = remap[t.v2]!, c = remap[t.v3]!;
      if (a != b && b != c && c != a) merged.add(Tri3(a, b, c));
    }
    if (merged.isEmpty || !meshEdgeDiagnostics(merged).isClosedAndOriented) {
      return null;
    }
    // Measure around a nearby origin to avoid cancellation from CAD offsets.
    final origin = vertices[merged.first.v1];
    var volume6 = 0.0, area = 0.0;
    for (final t in merged) {
      final normal = _normal(vertices, t);
      final p = vertices[t.v1];
      volume6 +=
          (p.x - origin.x) * normal.x +
          (p.y - origin.y) * normal.y +
          (p.z - origin.z) * normal.z;
      area += math.sqrt(_dot(normal, normal));
    }
    if (area < 1e-9 || volume6.abs() > 6e-7) return null;
    return remap;
  }

  void removeSheet(Set<int> group, Map<int, int> remap) {
    active.removeAll(group);
    final collapsed = <int>[];
    for (final i in active) {
      final t = faces[i];
      final a = remap[t.v1] ?? t.v1,
          b = remap[t.v2] ?? t.v2,
          c = remap[t.v3] ?? t.v3;
      if (a == b || b == c || c == a) {
        collapsed.add(i);
      } else if (a != t.v1 || b != t.v2 || c != t.v3) {
        faces[i] = Tri3(a, b, c);
      }
    }
    active.removeAll(collapsed);
  }

  while (true) {
    final edgeFaces = <_Edge, List<int>>{};
    for (final i in active) {
      for (final e in _edges(faces[i])) {
        edgeFaces.putIfAbsent(e, () => []).add(i);
      }
    }
    var repaired = false;
    for (final incident in edgeFaces.values.where((ids) => ids.length > 2)) {
      // The simplest sheet is two geometrically identical opposite faces.
      for (var a = 0; a < incident.length && !repaired; a++) {
        for (var b = a + 1; b < incident.length; b++) {
          final group = {incident[a], incident[b]};
          final na = _normal(vertices, faces[incident[a]]);
          final nb = _normal(vertices, faces[incident[b]]);
          if (_dot(na, nb) >= -1e-14) continue;
          final remap = closedSheet(group);
          if (remap == null) continue;
          removeSheet(group, remap);
          repaired = true;
          break;
        }
      }
      if (repaired) break;
      for (final seed in incident) {
        final normal = _normal(vertices, faces[seed]);
        final length = math.sqrt(_dot(normal, normal));
        if (length < 1e-9) continue;
        final n = Vec3(normal.x / length, normal.y / length, normal.z / length);
        final origin = vertices[faces[seed].v1];
        final group = <int>{}, seen = <int>{};
        final pending = [seed];
        while (pending.isNotEmpty) {
          final i = pending.removeLast();
          if (!seen.add(i)) continue;
          // Source float coordinates have ~1e-5 mm quantization. This tolerance
          // only identifies a sheet; the closed-volume test above still applies.
          if (_indices(faces[i]).any((j) {
            final p = vertices[j];
            return ((p.x - origin.x) * n.x +
                        (p.y - origin.y) * n.y +
                        (p.z - origin.z) * n.z)
                    .abs() >
                1e-4;
          })) {
            continue;
          }
          group.add(i);
          for (final e in _edges(faces[i])) {
            final neighbours = edgeFaces[e]!;
            if (neighbours.length == 2) pending.addAll(neighbours);
          }
        }
        final remap = closedSheet(group);
        if (remap == null) continue;
        removeSheet(group, remap);
        repaired = true;
        break;
      }
      if (repaired) break;
    }
    if (!repaired) break;
  }
  if (active.length == source.length) {
    return MeshRepairResult(source, const [], 0);
  }
  return MeshRepairResult(
    [for (final i in active) faces[i]],
    active.toList(),
    source.length - active.length,
  );
}
