import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kmk/widgets/custom_color_button.dart';

void main() {
  testWidgets('hex input validates and only commits on confirmation', (
    tester,
  ) async {
    final picked = <Color>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomColorButton(
            color: const Color(0xFF123456),
            label: 'insert',
            onChanged: picked.add,
          ),
        ),
      ),
    );
    await tester.tap(find.byType(OutlinedButton));
    await tester.pumpAndSettle();
    expect(find.text('#123456'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '#xyz');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), '12abef');
    await tester.pump();
    expect(picked, isEmpty);
    await tester.tap(find.text('Use color'));
    await tester.pumpAndSettle();
    expect(picked, [const Color(0xFF12ABEF)]);

    await tester.tap(find.byType(OutlinedButton));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '#FFFFFF');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(picked, hasLength(1));
  });

  testWidgets('visual picker and hue slider work on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Color? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomColorButton(
            color: Colors.black,
            label: 'background',
            onChanged: (color) => picked = color,
          ),
        ),
      ),
    );
    await tester.tap(find.byType(OutlinedButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Slider).first);
    await tester.pump();
    final area = find.byKey(const ValueKey('color-picker-area'));
    await tester.tapAt(tester.getCenter(area));
    await tester.pump();
    expect(find.text('#408080'), findsOneWidget);
    await tester.dragFrom(tester.getCenter(area), const Offset(500, -500));
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '#00FFFF',
    );
    await tester.tap(find.text('Use color'));
    await tester.pumpAndSettle();
    expect(picked?.toARGB32(), 0xFF00FFFF);
    expect(tester.takeException(), isNull);
  });
}
