import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/app.dart';
import 'package:flauncher/widgets/app_presentation.dart';
import 'package:flauncher/widgets/navigation_commit.dart';
import 'package:flauncher/widgets/cover_flow.dart';

void main() {
  test('film library presentation applies to exactly the installed package',
      () {
    final actual = App(
        name: '影视',
        packageName: filmLibraryPackage,
        hidden: false,
        version: '1');
    expect(displayAppName(actual), '片库');
    expect(actual.name, '影视');
    expect(
        displayAppName(App(
            name: 'Original',
            packageName: '$filmLibraryPackage.clone',
            hidden: false,
            version: '1')),
        'Original');
  });
  testWidgets(
      'content commits after the frame and coalesces rapid menu changes',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final commit = NavigationCommit();
    var selected = -1;
    for (var i = 0; i < 5; i++) {
      final value = i;
      commit.schedule(() => selected = value);
    }
    expect(selected, -1);
    await tester.pump();
    expect(selected, 4);
    commit.schedule(() => selected = 99);
    commit.dispose();
    await tester.pump();
    expect(selected, 4);
  });
  testWidgets('short circular feeds repeat on both sides of their centre',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CoverFlow(
      position: const AlwaysStoppedAnimation(0),
      aspectRatio: 2 / 3,
      cards: [const ColoredBox(key: ValueKey('single'), color: Colors.blue)],
    ))));
    await tester.pumpAndSettle();
    final centres = find
        .byKey(const ValueKey('single'))
        .evaluate()
        .map((e) => tester.getCenter(find.byElementPredicate((x) => x == e)).dx)
        .toList();
    expect(centres.any((x) => x < 480), true);
    expect(centres.any((x) => x > 480), true);
    expect(centres.any((x) => (x - 480).abs() < 1), true);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });
}
