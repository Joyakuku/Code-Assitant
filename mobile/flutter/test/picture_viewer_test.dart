import 'package:code_assistant/picture_viewer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final viewer = find.byType(InteractiveViewer);
  TransformationController controller(WidgetTester t) =>
      t.widget<InteractiveViewer>(viewer).transformationController!;
  Future<void> mount(WidgetTester t, [String key = 'atlas']) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 280,
              height: 340,
              child: PictureViewer(
                key: ValueKey(key),
                child: const SemanticsImage(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> twice(WidgetTester t, Offset local) async {
    final point = t.getTopLeft(viewer) + local;
    await t.tapAt(point);
    await t.pump(const Duration(milliseconds: 90));
    await t.tapAt(point);
    await t.pumpAndSettle();
  }

  for (final p in const [
    Offset(10, 10),
    Offset(248, 300),
    Offset(140, 170),
    Offset(195, 34),
  ]) {
    testWidgets(
      'double tap anchors at $p and restores from a different point',
      (t) async {
        await mount(t);
        await twice(t, p);
        expect(controller(t).value.getMaxScaleOnAxis(), 2);
        expect(controller(t).toScene(p), p);
        await twice(t, const Offset(90, 210));
        expect(controller(t).value, Matrix4.identity());
      },
    );
  }
  testWidgets('single tap and pan at fit do not zoom', (t) async {
    await mount(t);
    await t.tap(viewer);
    await t.pump(const Duration(milliseconds: 500));
    await t.drag(viewer, const Offset(50, 60));
    await t.pumpAndSettle();
    expect(controller(t).value.getMaxScaleOnAxis(), 1);
    expect(controller(t).toScene(Offset.zero).distance, lessThan(0.001));
  });
  testWidgets(
    'zoom permits pan, rebuild preserves view, replacing image resets it',
    (t) async {
      await mount(t);
      const p = Offset(140, 170);
      await twice(t, p);
      await t.drag(viewer, const Offset(-50, 0));
      await t.pumpAndSettle();
      expect(controller(t).toScene(p).dx, greaterThan(p.dx));
      final matrix = controller(t).value.clone();
      await mount(t);
      expect(controller(t).value, matrix);
      await mount(t, 'other');
      expect(controller(t).value, Matrix4.identity());
    },
  );
  testWidgets('TalkBack can zoom around center and return to fit', (t) async {
    await mount(t);
    final node = t.getSemantics(find.bySemanticsLabel('预览图'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    for (final factor in [2, 1]) {
      node.owner!.performAction(node.id, SemanticsAction.tap);
      await t.pumpAndSettle();
      expect(controller(t).value.getMaxScaleOnAxis(), factor);
      expect(
        controller(t).toScene(const Offset(140, 170)),
        const Offset(140, 170),
      );
    }
  });
}

class SemanticsImage extends StatelessWidget {
  const SemanticsImage({super.key});
  @override
  Widget build(BuildContext context) => Semantics(
    label: '预览图',
    image: true,
    child: const ColoredBox(color: Colors.blue),
  );
}
