import 'dart:math' as math;
import 'dart:ui';

import 'mesh_builder.dart';

/// Additional material only: a bed-supported membrane and a raised seat.
/// Both closed shells meet the original comb at shared faces, with no overlapping
/// volume. They can therefore use a different filament within the same object.
class TriangleBacking {
  final Vec3 center;
  final bool isHalf;
  final Mesh3D addedMaterial;
  final List<Offset> footprint;
  const TriangleBacking({
    required this.center,
    required this.isHalf,
    required this.addedMaterial,
    required this.footprint,
  });
}

/// Closes the full and half triangular holes in the official 50 mm comb's rear ridge.
/// This is a boundary edit, not a collection of overlapping solids: the bottom
/// cap shares the original mesh edges and the inner walls start at the new
/// membrane. The perimeter is raised to the old background insert's seat.
/// Only enclosed CAD cavities are filled; joint geometry is untouched.
({Mesh3D mesh, int count, List<TriangleBacking> backings})
integrateTriangleBackings(
  Mesh3D source, {
  required double backgroundThicknessMm,
  bool Function(TriangleBacking)? shouldIntegrate,
  bool includeMaterials = false,
}) {
  if ((source.heightMm - 12).abs() > 0.01) {
    return (mesh: source, count: 0, backings: const []);
  }
  const ridgeHeight = 0.4;
  const membraneHeight = 0.4;
  const epsilon = 0.0001;
  final seatHeight = ridgeHeight + backgroundThicknessMm;
  if (!backgroundThicknessMm.isFinite ||
      backgroundThicknessMm < 0.2 ||
      backgroundThicknessMm > 2.0) {
    throw ArgumentError(
      'Integrated backing requires a background thickness of 0.2–2.0 mm.',
    );
  }
  final z0 = source.vertices.map((v) => v.z).reduce(math.min);
  bool atBottom(int i) => (source.vertices[i].z - z0).abs() < epsilon;
  bool atRidge(int i) =>
      (source.vertices[i].z - z0 - ridgeHeight).abs() < epsilon;
  List<int> indices(Tri3 t) => [t.v1, t.v2, t.v3];

  // The six inner wall facets of each cavity form an isolated connected
  // group between z=0 and z=0.4. Match its dimensions as well as its topology;
  // other bottom features (tabs, seams, outer contours) must not be filled.
  final sideFaces = <int>{};
  final facesAtVertex = <int, List<int>>{};
  final ridgeFacesAtVertex = <int, List<int>>{};
  for (var ti = 0; ti < source.triangles.length; ti++) {
    final ids = indices(source.triangles[ti]);
    if (ids.every(atRidge)) {
      for (final i in ids) {
        ridgeFacesAtVertex.putIfAbsent(i, () => []).add(ti);
      }
    }
    if (ids.every((i) => atBottom(i) || atRidge(i)) &&
        ids.any(atBottom) &&
        ids.any(atRidge)) {
      sideFaces.add(ti);
      for (final i in ids) {
        facesAtVertex.putIfAbsent(i, () => []).add(ti);
      }
    }
  }
  final vertices = List<Vec3>.of(source.vertices);
  final triangles = List<Tri3>.of(source.triangles);
  final raiseVertices = <int>{};
  var count = 0;
  final backings = <TriangleBacking>[];
  while (sideFaces.isNotEmpty) {
    final queue = [sideFaces.first];
    final group = <int>{};
    final groupVertices = <int>{};
    while (queue.isNotEmpty) {
      final ti = queue.removeLast();
      if (!sideFaces.remove(ti)) continue;
      group.add(ti);
      for (final i in indices(source.triangles[ti])) {
        groupVertices.add(i);
        queue.addAll(facesAtVertex[i] ?? const []);
      }
    }
    final bottom = groupVertices.where(atBottom).toList();
    final top = groupVertices.where(atRidge).toList();
    if (bottom.length < 3 ||
        top.length < 3 ||
        group.length != bottom.length + top.length) {
      continue;
    }
    final cx =
        top.map((i) => vertices[i].x).reduce((a, b) => a + b) / top.length;
    final cy =
        top.map((i) => vertices[i].y).reduce((a, b) => a + b) / top.length;
    int angleOrder(int a, int b) => math
        .atan2(vertices[a].y - cy, vertices[a].x - cx)
        .compareTo(math.atan2(vertices[b].y - cy, vertices[b].x - cx));
    bottom.sort(angleOrder);
    top.sort(angleOrder);
    final corners = List<int>.of(top);
    var removed = true;
    while (corners.length > 3 && removed) {
      removed = false;
      for (var j = 0; j < corners.length; j++) {
        final a = vertices[corners[(j + corners.length - 1) % corners.length]];
        final b = vertices[corners[j]];
        final c = vertices[corners[(j + 1) % corners.length]];
        final length = math.sqrt(
          math.pow(c.x - a.x, 2) + math.pow(c.y - a.y, 2),
        );
        if (length > epsilon &&
            ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)).abs() /
                    length <
                epsilon) {
          corners.removeAt(j);
          removed = true;
          break;
        }
      }
    }
    if (corners.length != 3) continue;
    final lengths = <double>[];
    for (var j = 0; j < 3; j++) {
      final a = vertices[corners[j]], b = vertices[corners[(j + 1) % 3]];
      lengths.add(math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.y - b.y, 2)));
    }
    lengths.sort();
    final isFull = lengths.every((v) => (v - 42.03256).abs() < 0.02);
    final isHalf =
        (lengths[0] - 20.21628).abs() < 0.02 &&
        (lengths[1] - 35.01564).abs() < 0.02 &&
        (lengths[2] - 40.43256).abs() < 0.02;
    if (!isFull && !isHalf) continue;
    // Some official cavities have a collinear extra vertex on the bottom edge.
    // Keep that vertex so capping does not create a T-junction in the mesh.
    bool onTopEdge(int i) {
      final p = vertices[i];
      for (var j = 0; j < 3; j++) {
        final a = vertices[corners[j]], b = vertices[corners[(j + 1) % 3]];
        final dx = b.x - a.x, dy = b.y - a.y;
        final t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / (dx * dx + dy * dy);
        if (t >= -epsilon &&
            t <= 1 + epsilon &&
            ((p.x - a.x) * dy - (p.y - a.y) * dx).abs() /
                    math.sqrt(dx * dx + dy * dy) <
                epsilon) {
          return true;
        }
      }
      return false;
    }

    if (!bottom.every(onTopEdge)) continue;

    // Find this cavity's complete horizontal annulus, including any extra CAD
    // triangulation vertices. Full and half annuli have distinct measured areas.
    final ringFaces = <int>{};
    final ringVertices = <int>{};
    final pending = [...top];
    while (pending.isNotEmpty) {
      final i = pending.removeLast();
      if (!ringVertices.add(i)) continue;
      for (final ti in ridgeFacesAtVertex[i] ?? const <int>[]) {
        if (ringFaces.add(ti)) pending.addAll(indices(source.triangles[ti]));
      }
    }
    var ringArea = 0.0;
    for (final ti in ringFaces) {
      final t = source.triangles[ti];
      final a = vertices[t.v1], b = vertices[t.v2], c = vertices[t.v3];
      ringArea += ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2;
    }
    if ((ringArea - (isFull ? 104.202 : 80.668)).abs() > 0.05) {
      throw StateError(
        'Unrecognized triangle support ridge; backing was not generated.',
      );
    }
    if (includeMaterials || shouldIntegrate != null) {
      final backing = _addedMaterial(
        source,
        bottom,
        ringFaces,
        ringVertices,
        Vec3(cx, cy, z0),
        seatHeight,
        isHalf,
      );
      if (shouldIntegrate != null && !shouldIntegrate(backing)) continue;
      backings.add(backing);
    }
    raiseVertices.addAll(ringVertices);

    final membrane = <int, int>{};
    for (final i in bottom) {
      final v = vertices[i];
      membrane[i] = vertices.length;
      vertices.add(Vec3(v.x, v.y, z0 + membraneHeight));
    }
    for (final ti in group) {
      final t = triangles[ti];
      triangles[ti] = Tri3(
        membrane[t.v1] ?? t.v1,
        membrane[t.v2] ?? t.v2,
        membrane[t.v3] ?? t.v3,
      );
    }
    final bottomCentre = vertices.length;
    vertices.add(Vec3(cx, cy, z0));
    final topCentre = vertices.length;
    vertices.add(Vec3(cx, cy, z0 + membraneHeight));
    for (var j = 0; j < bottom.length; j++) {
      final a = bottom[j], b = bottom[(j + 1) % bottom.length];
      triangles.add(Tri3(bottomCentre, b, a));
      triangles.add(Tri3(topCentre, membrane[a]!, membrane[b]!));
    }
    count++;
  }
  if (count == 0) return (mesh: source, count: 0, backings: const []);
  for (final i in raiseVertices) {
    final v = vertices[i];
    vertices[i] = Vec3(v.x, v.y, z0 + seatHeight);
  }
  return (
    mesh: Mesh3D(
      name: source.name,
      vertices: vertices,
      triangles: triangles,
      widthMm: source.widthMm,
      depthMm: source.depthMm,
      heightMm: source.heightMm,
    ),
    count: count,
    backings: backings,
  );
}

TriangleBacking _addedMaterial(
  Mesh3D source,
  List<int> bottom,
  Set<int> ringFaces,
  Set<int> ringVertices,
  Vec3 center,
  double seatHeight,
  bool isHalf,
) {
  final vertices = <Vec3>[];
  final triangles = <Tri3>[];
  final n = bottom.length;
  for (final z in [center.z, center.z + 0.4]) {
    for (final i in bottom) {
      final v = source.vertices[i];
      vertices.add(Vec3(v.x, v.y, z));
    }
  }
  final bc = vertices.length;
  vertices.add(center);
  final tc = vertices.length;
  vertices.add(Vec3(center.x, center.y, center.z + 0.4));
  for (var j = 0; j < n; j++) {
    final k = (j + 1) % n;
    triangles.addAll([
      Tri3(bc, k, j),
      Tri3(tc, n + j, n + k),
      Tri3(j, k, n + k),
      Tri3(j, n + k, n + j),
    ]);
  }
  final low = <int, int>{}, high = <int, int>{};
  for (final i in ringVertices) {
    final v = source.vertices[i];
    low[i] = vertices.length;
    vertices.add(Vec3(v.x, v.y, center.z + 0.4));
    high[i] = vertices.length;
    vertices.add(Vec3(v.x, v.y, center.z + seatHeight));
  }
  final edges = <(int, int), ({int a, int b, int uses})>{};
  for (final ti in ringFaces) {
    final t = source.triangles[ti];
    triangles.add(Tri3(low[t.v1]!, low[t.v3]!, low[t.v2]!));
    triangles.add(Tri3(high[t.v1]!, high[t.v2]!, high[t.v3]!));
    for (final (a, b) in [(t.v1, t.v2), (t.v2, t.v3), (t.v3, t.v1)]) {
      final key = a < b ? (a, b) : (b, a);
      edges[key] = (a: a, b: b, uses: (edges[key]?.uses ?? 0) + 1);
    }
  }
  for (final e in edges.values.where((e) => e.uses == 1)) {
    triangles.add(Tri3(low[e.a]!, low[e.b]!, high[e.b]!));
    triangles.add(Tri3(low[e.a]!, high[e.b]!, high[e.a]!));
  }
  final points =
      ringVertices
          .map((i) => Offset(source.vertices[i].x, source.vertices[i].y))
          .toList()
        ..sort(
          (a, b) => a.dx == b.dx ? a.dy.compareTo(b.dy) : a.dx.compareTo(b.dx),
        );
  double cross(Offset a, Offset b, Offset c) =>
      (b.dx - a.dx) * (c.dy - a.dy) - (b.dy - a.dy) * (c.dx - a.dx);
  List<Offset> chain(Iterable<Offset> pts) {
    final out = <Offset>[];
    for (final p in pts) {
      while (out.length >= 2 &&
          cross(out[out.length - 2], out.last, p) <= 0.00001) {
        out.removeLast();
      }
      out.add(p);
    }
    return out;
  }

  final lower = chain(points), upper = chain(points.reversed);
  final footprint = [
    ...lower.take(lower.length - 1),
    ...upper.take(upper.length - 1),
  ];
  return TriangleBacking(
    center: center,
    isHalf: isHalf,
    footprint: footprint,
    addedMaterial: Mesh3D(
      name: 'Integrated background',
      vertices: vertices,
      triangles: triangles,
      widthMm: source.widthMm,
      depthMm: source.depthMm,
      heightMm: seatHeight,
    ),
  );
}
