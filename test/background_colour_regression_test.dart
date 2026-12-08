import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/panel_calculator.dart';
import 'package:kmk/engine/panel_image_renderer.dart';
import 'package:kmk/models/kumiko_project.dart';
import 'package:kmk/widgets/kumiko_panel_canvas.dart';

const green = Color(0xFF5CC585);
const darkGreen = Color(0xFF396B48);
const white = Color(0xFFF2F0E7);
const config = PanelConfig(
  widthTriangles: 6,
  heightTriangles: 6,
  frameColor: Color(0xFF202022),
  borderColor: Color(0xFF202022),
  defaultBgColor: Color(0xFF202022),
);
final cells = <String, TriangleCellDesign>{
  for (final key in [
    'c2_L1',
    'c2_R1',
    'c2_L2',
    'c2_R2',
    'c1_R2',
    'c3_L2',
    'c3_R3',
    'c3_L3',
    'c3_R4',
  ])
    key: TriangleCellDesign(
      patternId: 'asanoha',
      color: key.startsWith('c3') ? green : white,
      bgColor: key.startsWith('c3') ? darkGreen : green,
    ),
};

Future<Uint8List> pixels(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  codec.dispose();
  return data!.buffer.asUint8List();
}

int countColour(Uint8List rgba, Color colour) {
  final argb = colour.toARGB32();
  var count = 0;
  for (var i = 0; i < rgba.length; i += 4) {
    if (rgba[i] == ((argb >> 16) & 255) &&
        rgba[i + 1] == ((argb >> 8) & 255) &&
        rgba[i + 2] == (argb & 255) &&
        rgba[i + 3] == 255) {
      count++;
    }
  }
  return count;
}

void main() {
  testWidgets(
    'integration does not erase painted backgrounds from the design canvas',
    (tester) async {
      tester.view.physicalSize = const Size(800, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      final captureKey = GlobalKey();
      Future<Uint8List> render(bool integrated) async {
        final cfg = config.copyWith(integrateBackgroundTriangles: integrated);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: RepaintBoundary(
              key: captureKey,
              child: SizedBox.expand(
                child: KumikoPanelCanvas(
                  grid: KumikoGrid.fromConfig(cfg),
                  calc: PanelCalculator.calculate(cfg, cells),
                  cells: cells,
                  interactive: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        return (await tester.runAsync(() async {
          final boundary =
              captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          return bytes!.buffer.asUint8List();
        }))!;
      }

      final separate = await render(false);
      final integrated = await render(true);
      File('/tmp/kmk-design-separate-backgrounds.png')
          .writeAsBytesSync(separate);
      File('/tmp/kmk-design-integrated-backgrounds.png')
          .writeAsBytesSync(integrated);
      expect(
        listEquals(separate, integrated),
        isTrue,
        reason: 'Export geometry must not recolour the design canvas.',
      );
      final rgba = (await tester.runAsync(() => pixels(integrated)))!;
      expect(countColour(rgba, green), greaterThan(1000));
      expect(countColour(rgba, darkGreen), greaterThan(1000));
      expect(countColour(rgba, white), greaterThan(100));
    },
  );

  test(
    'saved design PNG retains per-cell colours with integration and backlight',
    () async {
      for (final backlight in [false, true]) {
        final separate = await KumikoPanelImageRenderer.renderPng(
          grid: KumikoGrid.fromConfig(config),
          cells: cells,
          backlightPreview: backlight,
          maxDimensionPx: 800,
        );
        final integrated = await KumikoPanelImageRenderer.renderPng(
          grid: KumikoGrid.fromConfig(
            config.copyWith(integrateBackgroundTriangles: true),
          ),
          cells: cells,
          backlightPreview: backlight,
          maxDimensionPx: 800,
        );
        expect(
          listEquals(separate, integrated),
          isTrue,
          reason: 'Saved design image changed when integration was enabled.',
        );
      }
    },
  );
}
