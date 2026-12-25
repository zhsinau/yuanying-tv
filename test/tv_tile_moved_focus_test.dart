import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/widgets/tv_tile.dart';

void main() {
  testWidgets('only the tile that holds the moved focus node looks focused', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    Widget page(int holder) => MaterialApp(
        home: Scaffold(
            body: Row(children: [
      for (var i = 0; i < 3; i++)
        TvTile(
            key: ValueKey(i),
            enlarge: true,
            focusNode: i == holder ? node : null,
            onPressed: () {},
            child: Text('$i'))
    ])));
    List<int> focused() => [
          for (var i = 0; i < 3; i++)
            if (tester
                    .widget<AnimatedScale>(find.descendant(
                        of: find.byKey(ValueKey(i)), matching: find.byType(AnimatedScale)))
                    .scale >
                1)
              i
        ];
    await tester.pumpWidget(page(0));
    node.requestFocus();
    await tester.pumpAndSettle();
    expect(focused(), [0]);
    await tester.pumpWidget(page(1));
    node.requestFocus();
    await tester.pumpAndSettle();
    expect(focused(), [1]);
  });
}
