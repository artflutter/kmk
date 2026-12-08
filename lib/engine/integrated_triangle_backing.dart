import 'dart:math' as math;

import 'mesh_builder.dart';

/// Closes the full and half triangular holes in the official 50 mm comb's rear ridge.
/// This is a boundary edit, not a collection of overlapping solids: the bottom
/// cap shares the original mesh edges and the inner walls start at the new
/// membrane. The perimeter is raised to the old background insert's seat.
/// Only enclosed CAD cavities are filled; joint geometry is untouched.
({Mesh3D mesh, int count}) integrateTriangleBackings(
  Mesh3D source, {
  required double backgroundThicknessMm,
}) {
  if ((source.heightMm - 12).abs() > 0.01) {
    return (mesh: source, count: 0);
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
  if (count == 0) return (mesh: source, count: 0);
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
  );
}
