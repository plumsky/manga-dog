import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manga_dog/widgets/reflected_widget.dart';

void main() {
  testWidgets('reflection fades and fits inside the recent-items list', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 120,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                ReflectedWidget(child: SizedBox(width: 50, height: 70)),
              ],
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(
      tester.widget<ShaderMask>(find.byType(ShaderMask)).blendMode,
      BlendMode.dstIn,
    );
    expect(
      tester
          .widget<Align>(
            find.descendant(
              of: find.byType(ShaderMask),
              matching: find.byType(Align),
            ),
          )
          .heightFactor,
      0.3,
    );
  });

  testWidgets('reflection flips within its clipped reflection area', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 120,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [ReflectedWidget(child: SizedBox(width: 50, height: 70))],
          ),
        ),
      ),
    );

    final transforms = tester
        .widgetList<Transform>(
          find.descendant(
            of: find.byType(ShaderMask),
            matching: find.byType(Transform),
          ),
        )
        .toList();
    expect(
      transforms.any(
        (transform) =>
            transform.alignment == Alignment.center &&
            transform.transform.storage[5] == -1,
      ),
      isTrue,
    );
    expect(
      transforms.any((transform) => transform.transform.storage[5] == 0.3),
      isTrue,
    );
  });
}
