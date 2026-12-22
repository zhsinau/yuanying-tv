import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flauncher/database.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flauncher/models/category.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/wait.dart';

class _Channel extends FLauncherChannel {
  final apps = <Map<dynamic, dynamic>>[
    {
      'packageName': 'tv',
      'name': 'TV app',
      'version': '1',
      'sideloaded': false
    },
    {
      'packageName': 'mobile',
      'name': 'Mobile app',
      'version': '1',
      'sideloaded': true
    },
    {
      'packageName': 'hidden',
      'name': 'Hidden app',
      'version': '1',
      'sideloaded': true
    },
  ];
  final launches = <String>[];
  Completer<void>? launchGate;

  @override
  Future<List<Map<dynamic, dynamic>>> getApplications() async => apps;
  @override
  void addAppsChangedListener(void Function(Map<String, dynamic>) listener) {}
  @override
  Future<Uint8List> getApplicationIcon(String packageName) async =>
      Uint8List(0);
  @override
  Future<Uint8List> getApplicationBanner(String packageName) async =>
      Uint8List(0);
  @override
  Future<void> launchApp(String packageName) async {
    launches.add(packageName);
    await launchGate?.future;
  }
}

Future<AppsService> _start(FLauncherDatabase db, _Channel channel) async {
  final service = AppsService(channel, db);
  await Future.doWhile(() async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return !service.initialized;
  }).timeout(const Duration(seconds: 10));
  return service;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // SQLite is supplied once by flutter_test_config.dart, never a machine-relative override.

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('fresh install combines both app types and persists grid layout',
      () async {
    final db = FLauncherDatabase.inMemory();
    final service = await _start(db, _Channel());
    try {
      expect(service.categories.map((c) => c.name), ['All Apps', 'Favorites']);
      final all = service.categories.first;
      expect(all.applications.map((a) => a.packageName).toSet(),
          {'tv', 'mobile', 'hidden'});
      expect((await db.getCategories()).first.type, CategoryType.grid);
    } finally {
      service.dispose();
      await db.close();
    }
  });

  test(
      'upgrade merges sections once, keeps Favorites, hidden flags and ordering',
      () async {
    final dir = await Directory.systemTemp.createTemp('ltv-upgrade-');
    final file = File('${dir.path}/launcher.db');
    FLauncherDatabase database() => FLauncherDatabase(
          DatabaseConnection(NativeDatabase(file)),
        );
    final seed = database();
    await seed.persistApps([
      AppsCompanion.insert(packageName: 'tv', name: 'TV app', version: '1'),
      AppsCompanion.insert(
          packageName: 'mobile', name: 'Mobile app', version: '1'),
      AppsCompanion.insert(
          packageName: 'hidden',
          name: 'Hidden app',
          version: '1',
          hidden: const Value(true)),
    ]);
    final tvId = await seed.insertCategory(CategoriesCompanion.insert(
        name: 'TV Apps', order: 0, type: const Value(CategoryType.grid)));
    final mobileId = await seed.insertCategory(
        CategoriesCompanion.insert(name: 'Non-TV Apps', order: 1));
    final favId = await seed.insertCategory(
        CategoriesCompanion.insert(name: 'Favorites', order: 2));
    final customId = await seed
        .insertCategory(CategoriesCompanion.insert(name: 'My Apps', order: 3));
    await seed.insertAppsCategories([
      AppsCategoriesCompanion.insert(
          categoryId: tvId, appPackageName: 'tv', order: 0),
      AppsCategoriesCompanion.insert(
          categoryId: mobileId, appPackageName: 'mobile', order: 0),
      AppsCategoriesCompanion.insert(
          categoryId: mobileId, appPackageName: 'hidden', order: 1),
      AppsCategoriesCompanion.insert(
          categoryId: favId, appPackageName: 'mobile', order: 0),
      AppsCategoriesCompanion.insert(
          categoryId: customId, appPackageName: 'tv', order: 0),
    ]);
    await seed.close();
    try {
      for (var pass = 0; pass < 2; pass++) {
        final db = database();
        final service = await _start(db, _Channel());
        try {
          expect(service.categories.map((c) => c.name),
              ['All Apps', 'Favorites', 'My Apps']);
          expect(service.categories.first.id, tvId);
          expect(
              service.categories.first.applications.map((a) => a.packageName),
              ['tv', 'mobile']);
          expect(service.getApp('hidden')!.hidden, isTrue);
          expect(
              service.categories[1].applications.single.packageName, 'mobile');
          expect(service.categories[2].applications.single.packageName, 'tv');
          final memberships = await db.getAppsCategories();
          expect(memberships.any((row) => row.categoryId == mobileId), isFalse);
          expect(memberships.where((row) => row.categoryId == tvId).length, 3);
        } finally {
          service.dispose();
          await db.close();
        }
      }
    } finally {
      await deleteWhenReleased(dir);
    }
  });

  test('launch reaches platform before recording usage or notifying the UI',
      () async {
    final channel = _Channel()..launchGate = Completer<void>();
    final db = FLauncherDatabase.inMemory();
    final service = await _start(db, channel);
    var notifications = 0;
    service.addListener(() => notifications++);
    final app = service.getApp('tv')!;
    final pending = service.launchApp(app);
    expect(channel.launches, ['tv']);
    expect(app.lastLaunchedAt, isNull);
    expect(notifications, 0);
    channel.launchGate!.complete();
    await pending;
    final record = await db
        .customSelect(
          "SELECT last_launched_at FROM apps WHERE package_name = 'tv'",
        )
        .getSingle();
    expect(record.readNullable<int>('last_launched_at'), isNotNull);
    expect(notifications, 1);
    service.dispose();
    await db.close();
  });

  test(
      'new TV and ordinary apps both join All Apps after refresh without duplicates',
      () async {
    final db = FLauncherDatabase.inMemory();
    final channel = _Channel();
    final service = await _start(db, channel);
    try {
      channel.apps.addAll([
        {'packageName': 'new-tv', 'name': 'New TV', 'sideloaded': false},
        {'packageName': 'new-mobile', 'name': 'New mobile', 'sideloaded': true},
      ]);
      await service.refreshState();
      await service.refreshState();
      final packages = service.categories.first.applications
          .map((a) => a.packageName)
          .toList();
      expect(
          packages.toSet(), {'tv', 'mobile', 'hidden', 'new-tv', 'new-mobile'});
      expect(packages.length, 5);
      expect(service.categories.last.applications, isEmpty);
    } finally {
      service.dispose();
      await db.close();
    }
  });
}
