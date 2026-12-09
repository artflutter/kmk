import 'dart:math' as math;
import 'dart:ui';

import 'assembly_blowout_builder.dart';
import 'mesh_builder.dart';
import 'mesh_repair.dart';
import 'threemf_exporter.dart';

typedef BorderClipper = Mesh3D Function(
  Mesh3D mesh, {
  required bool keepPositiveY,
  required String name,
  bool recenter,
});

typedef _BorderPlan = ({int count, double cost, List<double> joints});

class _FrameLocks {
  final double start, end;
  final List<(double, double)> fins;
  const _FrameLocks(this.start, this.end, this.fins);
}

// Project just the CAD material outside the flat frame edge. This captures the
// full width of every dovetail, including the flared tip, on either profile.
_FrameLocks _frameLocks(
  AssemblyBlowoutPlan assembly,
  BlowoutPiece piece,
  BlowoutSide side,
) {
  final horizontal = side == BlowoutSide.top || side == BlowoutSide.bottom;
  final edge = switch (side) {
    BlowoutSide.bottom => assembly.panelHeightMm,
    BlowoutSide.right => assembly.panelWidthMm,
    _ => 0.0,
  };
  final sign = side == BlowoutSide.top || side == BlowoutSide.left ? -1 : 1;
  final mesh = assembly.meshes[piece.meshKey]!;
  final slice = mesh.componentSlices
      .where((s) => s.componentIndex == piece.componentIndex)
      .firstOrNull;
  final faces = slice == null
      ? mesh.triangles
      : mesh.triangles.sublist(slice.triStart, slice.triStart + slice.triCount);
  final vertices = [
    for (final v in mesh.vertices)
      (() {
        final p = AssemblyBlowoutBuilder.meshPointInPanel(mesh, piece, v);
        return Vec3(
          horizontal ? p.dx : p.dy,
          sign * ((horizontal ? p.dy : p.dx) - edge),
          v.z,
        );
      })(),
  ];
  // Find the flat outer wall from its actual CAD area, rather than assuming a
  // pitch, thickness or template-specific offset for the fin roots.
  final wallAreas = <int, double>{};
  for (final face in faces) {
    final a = vertices[face.v1], b = vertices[face.v2], c = vertices[face.v3];
    if (a.y <= .05 || (a.y - b.y).abs() > .001 || (a.y - c.y).abs() > .001) {
      continue;
    }
    final area =
        ((b.x - a.x) * (c.z - a.z) - (c.x - a.x) * (b.z - a.z)).abs() / 2;
    final plane = (a.y * 1000).round();
    wallAreas[plane] = (wallAreas[plane] ?? 0) + area;
  }
  if (wallAreas.isEmpty) {
    throw StateError('No outer wall found on ${piece.title}.');
  }
  final rootPlane =
      wallAreas.entries.reduce((a, b) => a.value >= b.value ? a : b).key / 1000;
  final points = [for (final v in vertices) Offset(v.x, v.y - rootPlane - .01)];
  final intervals = <(double, double)>[];
  for (final face in faces) {
    final triangle = [points[face.v1], points[face.v2], points[face.v3]];
    final along = <double>[];
    for (var i = 0; i < 3; i++) {
      final a = triangle[i], b = triangle[(i + 1) % 3];
      if (a.dy >= 0) along.add(a.dx);
      if ((a.dy < 0) != (b.dy < 0)) {
        along.add(a.dx + (b.dx - a.dx) * (-a.dy / (b.dy - a.dy)));
      }
    }
    if (along.isNotEmpty) {
      intervals.add((along.reduce(math.min), along.reduce(math.max)));
    }
  }
  intervals.sort((a, b) => a.$1.compareTo(b.$1));
  final fins = <(double, double)>[];
  for (final interval in intervals) {
    if (fins.isNotEmpty && interval.$1 <= fins.last.$2 + .01) {
      fins[fins.length - 1] = (
        fins.last.$1,
        math.max(fins.last.$2, interval.$2),
      );
    } else {
      fins.add(interval);
    }
  }
  if (fins.isEmpty) {
    throw StateError('No locking fins found on ${piece.title}.');
  }
  final bounds = piece.assembledBoundsMm;
  return _FrameLocks(
    horizontal ? bounds.left : bounds.top,
    horizontal ? bounds.right : bounds.bottom,
    fins,
  );
}

class StaggeredBorderPiece {
  final BlowoutPiece owner;
  final List<Mesh3D> volumes;
  final BorderAssemblyPlacement placement;
  const StaggeredBorderPiece(this.owner, this.volumes, this.placement);
}

bool isOuterBorderRole(BlowoutPartRole role) => const {
  BlowoutPartRole.cornerBorder,
  BlowoutPartRole.horizBorder,
  BlowoutPartRole.vertBorder,
}.contains(role);

Mesh3D _mesh(String name, List<Vec3> vertices, List<Tri3> triangles) {
  if (vertices.isEmpty || triangles.isEmpty) {
    return Mesh3D(
      name: name,
      vertices: const [],
      triangles: const [],
      widthMm: 0,
      depthMm: 0,
      heightMm: 0,
    );
  }
  double span(double Function(Vec3) coord) =>
      vertices.map(coord).reduce(math.max) -
      vertices.map(coord).reduce(math.min);
  return Mesh3D(
    name: name,
    vertices: vertices,
    triangles: triangles,
    widthMm: span((v) => v.x),
    depthMm: span((v) => v.y),
    heightMm: span((v) => v.z),
  );
}

class _BorderSource {
  final BlowoutPiece owner;
  Mesh3D assembled;
  final Offset origin, xAxis, yAxis;
  _BorderSource(
    this.owner,
    this.assembled,
    this.origin,
    this.xAxis,
    this.yAxis,
  );
  Vec3 toPrint(Vec3 v) {
    final p = Offset(v.x, v.y) - origin;
    final det = xAxis.dx * yAxis.dy - xAxis.dy * yAxis.dx;
    return Vec3(
      (p.dx * yAxis.dy - p.dy * yAxis.dx) / det,
      (xAxis.dx * p.dy - xAxis.dy * p.dx) / det,
      v.z,
    );
  }
}

/// Transfer exact CAD portions between adjacent border pieces. No sockets are
/// scaled or translated in assembled space. The resulting material volumes are
/// closed, share end faces and print together as one object per border piece.
List<StaggeredBorderPiece> buildStaggeredBorders({
  required AssemblyBlowoutPlan assembly,
  required ThreeMfExportResult preview,
  required BorderClipper clipper,
}) {
  final cfg = assembly.grid.config;
  final borders = assembly.pieces
      .where((p) => !p.isRearPart && isOuterBorderRole(p.role))
      .toList();
  if (borders.isEmpty) return const [];
  final sources = <_BorderSource>[];
  for (final p in borders) {
    final mesh = preview.meshes[p.meshKey]!;
    final slice = mesh.componentSlices
        .where((s) => s.componentIndex == p.componentIndex)
        .firstOrNull;
    final faces = slice == null
        ? mesh.triangles
        : mesh.triangles.sublist(
            slice.triStart,
            slice.triStart + slice.triCount,
          );
    final origin = AssemblyBlowoutBuilder.meshPointInPanel(
      mesh,
      p,
      const Vec3(0, 0, 0),
    );
    final ax =
        AssemblyBlowoutBuilder.meshPointInPanel(mesh, p, const Vec3(1, 0, 0)) -
        origin;
    final ay =
        AssemblyBlowoutBuilder.meshPointInPanel(mesh, p, const Vec3(0, 1, 0)) -
        origin;
    if (ax.dx * ay.dy - ax.dy * ay.dx < 0.99) {
      throw StateError(
        'Outer border must retain its face-down print orientation.',
      );
    }
    final v = <Vec3>[], t = <Tri3>[], map = <int, int>{};
    int local(int i) => map.putIfAbsent(i, () {
      final q = mesh.vertices[i];
      final xy = origin + ax * q.x + ay * q.y;
      v.add(Vec3(xy.dx, xy.dy, q.z));
      return v.length - 1;
    });
    for (final f in faces) {
      t.add(Tri3(local(f.v1), local(f.v2), local(f.v3)));
    }
    sources.add(_BorderSource(p, _mesh(p.title, v, t), origin, ax, ay));
  }
  final limits = {
    for (final p in borders.where(
      (p) => p.role == BlowoutPartRole.cornerBorder,
    ))
      p.id: <double>[
        double.negativeInfinity,
        double.infinity,
        double.negativeInfinity,
        double.infinity,
      ],
  };
  final seamPlanes = <({int axis, double position})>[];
  for (final side in [
    BlowoutSide.top,
    BlowoutSide.bottom,
    BlowoutSide.left,
    BlowoutSide.right,
  ]) {
    final horizontal = side == BlowoutSide.top || side == BlowoutSide.bottom;
    final corners = switch (side) {
      BlowoutSide.top => {BlowoutSide.topLeft, BlowoutSide.topRight},
      BlowoutSide.bottom => {BlowoutSide.bottomLeft, BlowoutSide.bottomRight},
      BlowoutSide.left => {BlowoutSide.topLeft, BlowoutSide.bottomLeft},
      _ => {BlowoutSide.topRight, BlowoutSide.bottomRight},
    };
    double start(BlowoutPiece p) =>
        horizontal ? p.assembledBoundsMm.left : p.assembledBoundsMm.top;
    double end(BlowoutPiece p) =>
        horizontal ? p.assembledBoundsMm.right : p.assembledBoundsMm.bottom;
    List<BlowoutPiece> edge(bool border) => [
      for (final p in assembly.pieces)
        if ((p.role ==
                    (border
                        ? BlowoutPartRole.cornerBorder
                        : BlowoutPartRole.cornerFrame) &&
                corners.contains(p.side)) ||
            (p.role ==
                    (horizontal
                        ? (border
                              ? BlowoutPartRole.horizBorder
                              : BlowoutPartRole.horizFrame)
                        : (border
                              ? BlowoutPartRole.vertBorder
                              : BlowoutPartRole.vertFrame)) &&
                p.side == side))
          p,
    ]..sort((a, b) => start(a).compareTo(start(b)));
    final trim = edge(true), frame = edge(false);
    if (trim.length < 2) {
      throw StateError('Missing corner borders on ${side.name}.');
    }
    for (var i = 0; i + 1 < trim.length; i++) {
      if ((end(trim[i]) - start(trim[i + 1])).abs() > 0.01) {
        throw StateError(
          'Stock border layout is not continuous on ${side.name}.',
        );
      }
    }
    final joints = [
      for (var i = 0; i + 1 < frame.length; i++)
        (end(frame[i]) + start(frame[i + 1])) / 2,
    ];
    final original = [
      for (var i = 0; i + 1 < trim.length; i++)
        (end(trim[i]) + start(trim[i + 1])) / 2,
    ];
    for (final seam in original) {
      seamPlanes.add((axis: horizontal ? 0 : 1, position: seam));
    }
    final period = horizontal ? assembly.grid.colWidthMm / 2 : cfg.pitchMm / 2;
    final core = horizontal
        ? cfg.effectiveBorderWidthMm + cfg.gridThicknessMm / 2
        : cfg.effectiveBorderHeightMm + cfg.gridThicknessMm;
    final shifted = _staggerJoints(
      [for (final p in frame) _frameLocks(assembly, p, side)],
      joints,
      period,
      start(trim.first),
      end(trim.last),
      core + period,
      preview.bedSizeMm - 4,
    );
    // Keep the four corners, but only allocate as many straight pieces as the
    // optimised segmentation needs. Owners supply print orientation/metadata;
    // the geometry below can span any number of original CAD pieces.
    if (shifted.length >= trim.length) {
      throw StateError('Insufficient border owners for the planned edge.');
    }
    final selected = [
      trim.first,
      ...trim.skip(1).take(shifted.length - 1),
      trim.last,
    ];
    for (var i = 0; i < selected.length; i++) {
      final box = limits.putIfAbsent(
        selected[i].id,
        () => [
          double.negativeInfinity,
          double.infinity,
          double.negativeInfinity,
          double.infinity,
        ],
      );
      final axis = horizontal ? 0 : 2;
      if (i > 0) box[axis] = shifted[i - 1];
      if (i + 1 < selected.length) box[axis + 1] = shifted[i];
      if (selected[i].role != BlowoutPartRole.cornerBorder) {
        switch (side) {
          case BlowoutSide.top:
            box[3] = assembly.panelHeightMm / 2;
          case BlowoutSide.bottom:
            box[2] = assembly.panelHeightMm / 2;
          case BlowoutSide.left:
            box[1] = assembly.panelWidthMm / 2;
          case BlowoutSide.right:
            box[0] = assembly.panelWidthMm / 2;
          default:
            break;
        }
      }
    }
  }

  // Stock end coordinates differ by a few floating-point microns. Match the
  // shared end planes before joining their volumes into one printed object.
  for (final source in sources) {
    source.assembled = _mesh(source.assembled.name, [
      for (final p in source.assembled.vertices)
        (() {
          var x = p.x, y = p.y;
          for (final seam in seamPlanes) {
            if (seam.axis == 0 && (x - seam.position).abs() < 0.001) {
              x = seam.position;
            }
            if (seam.axis == 1 && (y - seam.position).abs() < 0.001) {
              y = seam.position;
            }
          }
          return Vec3(x, y, p.z);
        })(),
    ], source.assembled.triangles);
  }

  Mesh3D clip(Mesh3D mesh, int axis, double cut, bool positive) {
    if (!cut.isFinite || mesh.isEmpty) return mesh;
    final values = mesh.vertices.map((v) => axis == 0 ? v.x : v.y);
    final lo = values.reduce(math.min), hi = values.reduce(math.max);
    if (positive ? lo >= cut - 1e-5 : hi <= cut + 1e-5) return mesh;
    if (positive ? hi <= cut + 1e-5 : lo >= cut - 1e-5) {
      return _mesh(mesh.name, [], []);
    }
    final rotated = _mesh(mesh.name, [
      for (final v in mesh.vertices)
        axis == 0 ? Vec3(-v.y, v.x - cut, v.z) : Vec3(v.x, v.y - cut, v.z),
    ], mesh.triangles);
    final result = clipper(
      rotated,
      keepPositiveY: positive,
      name: mesh.name,
      recenter: false,
    );
    final restored = _mesh(mesh.name, [
      for (final v in result.vertices)
        axis == 0 ? Vec3(v.y + cut, -v.x, v.z) : Vec3(v.x, v.y + cut, v.z),
    ], result.triangles);
    if (!meshEdgeDiagnostics(restored.triangles).isClosedAndOriented) {
      throw StateError('Border cut did not produce a closed, oriented volume.');
    }
    return restored;
  }

  final out = <StaggeredBorderPiece>[];
  for (final target in sources) {
    final box = limits[target.owner.id];
    if (box == null) continue;
    final volumes = <Mesh3D>[], all = <Vec3>[];
    for (final source in sources) {
      final bounds = source.owner.assembledBoundsMm;
      if (bounds.right <= box[0] + 1e-5 ||
          bounds.left >= box[1] - 1e-5 ||
          bounds.bottom <= box[2] + 1e-5 ||
          bounds.top >= box[3] - 1e-5) {
        continue;
      }
      var part = source.assembled;
      for (var axis = 0; axis < 2; axis++) {
        part = clip(part, axis, box[axis * 2], true);
        part = clip(part, axis, box[axis * 2 + 1], false);
      }
      if (part.isEmpty) continue;
      all.addAll(part.vertices);
      volumes.add(
        _mesh(
          'Staggered ${target.owner.shortLabel}',
          part.vertices.map(target.toPrint).toList(),
          part.triangles,
        ),
      );
    }
    if (volumes.isEmpty) throw StateError('An outer border region is empty.');
    final bounds = Rect.fromLTRB(
      all.map((v) => v.x).reduce(math.min),
      all.map((v) => v.y).reduce(math.min),
      all.map((v) => v.x).reduce(math.max),
      all.map((v) => v.y).reduce(math.max),
    );
    out.add(
      StaggeredBorderPiece(
        target.owner,
        volumes,
        BorderAssemblyPlacement(
          role: target.owner.role.name,
          side: target.owner.side.name,
          bounds: bounds,
          rotationSteps: (target.owner.displayRotDeg / 90).round(),
          mirrorX: target.owner.mirrorX,
        ),
      ),
    );
  }
  return out;
}

List<double> _staggerJoints(
  List<_FrameLocks> locks,
  List<double> frame,
  double period,
  double start,
  double end,
  double minimumCorner,
  double maximumLength,
) {
  // Keep the entire socket plus a wall on each side of a cut. A border must
  // capture a complete fin from EVERY frame it overlaps, so spanning a frame
  // join is a real locking connection rather than just a geometric overlap.
  const socketMargin = 1.5;
  bool locksFrames(double a, double b) => locks.every(
    (frame) =>
        math.min(b, frame.end) - math.max(a, frame.start) <= .01 ||
        frame.fins.any(
          (fin) => fin.$1 >= a + socketMargin && fin.$2 <= b - socketMargin,
        ),
  );
  bool safeCut(double joint) =>
      joint >= start + minimumCorner - .1 &&
      joint <= end - minimumCorner + .1 &&
      !frame.any((p) => (joint - p).abs() < period * .9) &&
      !locks.any(
        (f) => f.fins.any(
          (fin) =>
              joint > fin.$1 - socketMargin && joint < fin.$2 + socketMargin,
        ),
      );

  // Search straight sections between actual fins. A 1 mm grid plus exact safe
  // boundaries/midpoints allows small shifts around a fin without returning to
  // one cut per original CAD piece.
  final candidates = <double>[];
  for (
    var joint = start + minimumCorner;
    joint <= end - minimumCorner;
    joint += 1
  ) {
    if (safeCut(joint)) candidates.add(joint);
  }
  final fins = [for (final f in locks) ...f.fins]
    ..sort((a, b) => a.$1.compareTo(b.$1));
  for (var i = 0; i < fins.length; i++) {
    for (final joint in [
      fins[i].$1 - socketMargin,
      fins[i].$2 + socketMargin,
      if (i > 0) (fins[i - 1].$2 + fins[i].$1) / 2,
    ]) {
      if (safeCut(joint)) candidates.add(joint);
    }
  }
  candidates.sort();
  final cuts = <double>[];
  for (final candidate in candidates) {
    if (cuts.isEmpty || candidate - cuts.last > .001) cuts.add(candidate);
  }

  // Shortest path through printable intervals: piece count first, then balanced
  // lengths so an equally small inventory doesn't leave unnecessary short ends.
  bool better(_BorderPlan a, _BorderPlan? b) =>
      b == null ||
      a.count < b.count ||
      (a.count == b.count && a.cost < b.cost - 1e-6);
  final paths = <_BorderPlan?>[];
  for (var i = 0; i < cuts.length; i++) {
    final firstLength = cuts[i] - start;
    _BorderPlan? best =
        firstLength <= maximumLength + .1 && locksFrames(start, cuts[i])
        ? (count: 1, cost: firstLength * firstLength, joints: [cuts[i]])
        : null;
    for (var j = i - 1; j >= 0; j--) {
      final length = cuts[i] - cuts[j];
      if (length > maximumLength + .1) break;
      final previous = paths[j];
      if (previous == null ||
          length < period - .1 ||
          !locksFrames(cuts[j], cuts[i])) {
        continue;
      }
      final next = (
        count: previous.count + 1,
        cost: previous.cost + length * length,
        joints: [...previous.joints, cuts[i]],
      );
      if (better(next, best)) best = next;
    }
    paths.add(best);
  }
  _BorderPlan? result;
  for (var i = 0; i < cuts.length; i++) {
    final length = end - cuts[i], previous = paths[i];
    if (previous == null ||
        length > maximumLength + .1 ||
        !locksFrames(cuts[i], end)) {
      continue;
    }
    final next = (
      count: previous.count + 1,
      cost: previous.cost + length * length,
      joints: previous.joints,
    );
    if (better(next, result)) result = next;
  }
  if (result == null) {
    throw StateError(
      'No border layout fits this bed while retaining complete locking fins.',
    );
  }
  return result.joints;
}
