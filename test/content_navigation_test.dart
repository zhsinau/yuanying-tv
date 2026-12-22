import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flauncher/widgets/navigation_row.dart';
import 'package:flauncher/widgets/tv_tile.dart';

List<ContentItem> items(String prefix, {String? kind, int count = 10}) =>
    List.generate(
        count,
        (i) => ContentItem(
            id: '$prefix-$i',
            isTv: false,
            kind: kind,
            title: '$prefix $i',
            overview: '',
            date: '2026'));
void main() {
  testWidgets('Focused-title carousel shows only the focused carousel title',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    final grid = GlobalKey<ContentGridState>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ContentGrid(
      key: grid,
      items: items('video', kind: 'video'),
      onOpen: (_) async {},
      focusedTitleOnly: true,
      artwork: (_) => const ColoredBox(color: Colors.blue),
    ))));
    grid.currentState!.focusContent();
    await tester.pumpAndSettle();
    AnimatedOpacity title(int i) =>
        tester.widget<AnimatedOpacity>(find.descendant(
            of: find.byKey(ValueKey('video-$i')),
            matching: find.byType(AnimatedOpacity)));
    expect(title(0).opacity, 1);
    expect(title(1).opacity, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(title(0).opacity, 0);
    expect(title(1).opacity, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });
  testWidgets('circular left boundary and rapid input retarget immediately',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    final grid = GlobalKey<ContentGridState>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ContentGrid(
      key: grid,
      items: items('loop'),
      onOpen: (_) async {},
      onMore: () {},
      artwork: (_) => const ColoredBox(color: Colors.blue),
    ))));
    grid.currentState!.focusContent();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content more');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content loop-9');
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    }
    // No animation frames were pumped between the six key presses.
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content loop-2');
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.byKey(const ValueKey('loop-2'))).dx,
        closeTo(480, 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  }, skip: true /* Superseded by style B (round 3): left rail, flat shelf, no home atmosphere */);
  testWidgets(
      'zero-width transition does not create invalid content constraints',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: SizedBox(
                    width: 0,
                    height: 300,
                    child: ContentGrid(
                        items: items('transition'),
                        onOpen: (_) async {},
                        onMore: () {},
                        artwork: (_) =>
                            const ColoredBox(color: Colors.blue)))))));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'menu stays focused through asynchronous content changes; down enters each new profile',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    final menu = List.generate(3, (i) => FocusNode(debugLabel: 'Profile $i'));
    final grid = GlobalKey<ContentGridState>();
    final data = ValueNotifier(items('dad'));
    var selected = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Column(children: [
      NavigationRow(
          onUp: () {},
          onDown: () => grid.currentState!.focusContent(),
          child: Row(children: [
            for (var i = 0; i < 3; i++)
              SizedBox(
                  width: 130,
                  height: 40,
                  child: TvTile(
                      focusNode: menu[i],
                      autofocus: i == 0,
                      onPressed: () {},
                      onFocusChanged: (focused) {
                        if (focused) selected = i;
                      },
                      child: Text('Profile $i')))
          ])),
      Expanded(
          child: ValueListenableBuilder<List<ContentItem>>(
              valueListenable: data,
              builder: (_, current, __) => ContentGrid(
                  key: grid,
                  items: current,
                  sceneId: 'profile-$selected',
                  onOpen: (_) async {},
                  onMore: () {},
                  onUp: () => menu[selected].requestFocus(),
                  artwork: (_) => const ColoredBox(color: Colors.blue))))
    ]))));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      if (i > 0) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
      }
      data.value = [];
      await tester.pumpAndSettle();
      expect(menu[i].hasPrimaryFocus, true);
      data.value = items('profile-$i');
      await tester.pumpAndSettle();
      expect(menu[i].hasPrimaryFocus, true,
          reason: 'a load must never perform Down for the user');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus!.debugLabel,
          contains('profile-$i-0'));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(menu[i].hasPrimaryFocus, true);
      grid.currentState!.focusMore();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox());
    for (final n in menu) {
      n.dispose();
    }
    data.dispose();
    await tester.binding.setSurfaceSize(null);
  });
  testWidgets(
      'first and last More card centre; entering More restores its focus',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    final grid = GlobalKey<ContentGridState>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => ContentGrid(
                    key: grid,
                    items: items('film', count: 25),
                    onOpen: (_) async {},
                    artwork: (_) => const ColoredBox(color: Colors.blue),
                    onMore: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => Scaffold(
                                body: Center(
                                    child: TextButton(
                                        onPressed: () => Navigator.pop(context),
                                        child: const Text('返回列表')))))))))));
    await tester.pumpAndSettle();
    grid.currentState!.focusContent();
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.byKey(const ValueKey('film-0'))).dx,
        closeTo(480, 1));
    grid.currentState!.focusMore();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content more');
    expect(tester.getCenter(find.byKey(const ValueKey('content-more'))).dx,
        closeTo(480, 1));
    expect(find.text('film 10'), findsNothing,
        reason: 'home capacity is bounded');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('返回列表'));
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content more');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  }, skip: true /* Superseded by style B (round 3): left rail, flat shelf, no home atmosphere */);
  testWidgets('hidden provider focus cannot receive navigation or autofocus',
      (tester) async {
    final visible = FocusNode(), hidden = FocusNode();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: IndexedStack(index: 0, children: [
      ExcludeFocus(
          excluding: false,
          child: TvTile(
              focusNode: visible,
              autofocus: true,
              onPressed: () {},
              child: const Text('visible'))),
      ExcludeFocus(
          excluding: true,
          child: TvTile(
              focusNode: hidden,
              autofocus: true,
              onPressed: () {},
              child: const Text('hidden'))),
    ]))));
    await tester.pumpAndSettle();
    hidden.requestFocus();
    await tester.pumpAndSettle();
    expect(hidden.hasFocus, false);
    expect(visible.hasPrimaryFocus, true);
    await tester.pumpWidget(const SizedBox());
    visible.dispose();
    hidden.dispose();
  });
}
