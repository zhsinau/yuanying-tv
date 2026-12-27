import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'v3_memory_persistence_test.dart' show fixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<dynamic> saved(int count) async {
    final x = await fixture();
    await x.controller.preferences.setString('smart.prepare.index', jsonEncode({
      for (var i = 0; i < count; i++) 'k$i': {'profile': 'default', 'account': 'fixture-account',
        'content': ContentItem(id: 'work$i', title: '作品$i', date: '2026', overview: '', isTv: true).toJson()},
      'other': {'profile': 'default', 'account': 'someone-else',
        'content': ContentItem(id: 'x', title: '别的', date: '2026', overview: '', isTv: true).toJson()},
    }));
    return x.controller;
  }
  List<String> titles(dynamic c) => [for (final s in c.smartPreparations.values) s.target.title as String];

  test('only the plans that stay in memory are read back after the start', () async {
    final c = await saved(10);
    await c.restoreSmartPreparationPlans();
    expect(titles(c), ['作品6', '作品7', '作品8', '作品9']);
    c.dispose();
  });

  test('the new-episode check still goes through every plan', () async {
    final c = await saved(10);
    final seen = <String>[];
    await for (final (_, smart) in c.savedSmartPlans()) { seen.add(smart.target.title as String); }
    expect(seen, [for (var i = 0; i < 10; i++) '作品$i']);
    c.dispose();
  });

  test('nothing is read back while the remote is in use', () async {
    final c = await saved(3);
    await simulateKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await simulateKeyUpEvent(LogicalKeyboardKey.arrowDown);
    final done = c.restoreSmartPreparationPlans();
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(titles(c), isEmpty);
    await simulateKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await simulateKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(titles(c), isEmpty, reason: 'each press starts the pause again');
    await done;
    expect(titles(c).length, 3);
    c.dispose();
  });
}
