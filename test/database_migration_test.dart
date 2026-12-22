import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flauncher/database.dart';
import 'package:flauncher/models/category.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

/// The tables as each old version of the launcher created them.
void _create(Database db, int version) {
  db.execute('''
    CREATE TABLE apps (package_name TEXT NOT NULL, name TEXT NOT NULL,
      ${version == 1 ? 'class_name TEXT NOT NULL,' : ''}
      version TEXT NOT NULL,
      ${version < 6 ? 'banner BLOB, icon BLOB,' : ''}
      ${version >= 3 ? 'hidden INTEGER NOT NULL DEFAULT 0 CHECK (hidden IN (0, 1)),' : ''}
      ${version == 5 || version == 6 ? 'sideloaded INTEGER NOT NULL DEFAULT 0 CHECK (sideloaded IN (0, 1)),' : ''}
      PRIMARY KEY (package_name));
    CREATE TABLE categories (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL,
      ${version >= 4 ? 'sort INTEGER NOT NULL DEFAULT 0, type INTEGER NOT NULL DEFAULT 0, row_height INTEGER NOT NULL DEFAULT 110, columns_count INTEGER NOT NULL DEFAULT 6,' : ''}
      "order" INTEGER NOT NULL);
    CREATE TABLE apps_categories (
      category_id INTEGER REFERENCES categories(id) ON DELETE CASCADE,
      app_package_name TEXT REFERENCES apps(package_name) ON DELETE CASCADE,
      "order" INTEGER NOT NULL, PRIMARY KEY (category_id, app_package_name));
    ${version >= 7 ? 'CREATE TABLE launcher_spacers (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, height INTEGER NOT NULL, "order" INTEGER NOT NULL);' : ''}
    INSERT INTO apps (package_name, name, ${version == 1 ? 'class_name,' : ''} version)
      VALUES ('app.example', 'Example', ${version == 1 ? "'.MainActivity'," : ''} '0.0.1');
    INSERT INTO categories (id, name, ${version >= 4 ? 'type,' : ''} "order")
      VALUES (1, 'Applications', ${version >= 4 ? '1,' : ''} 0);
    INSERT INTO apps_categories VALUES (1, 'app.example', 0);
    PRAGMA user_version = $version;
  ''');
}

Future<Map<String, Set<String>>> _columns(FLauncherDatabase db) async => {
      for (final table in ['apps', 'categories', 'apps_categories', 'launcher_spacers'])
        table: {
          for (final row in await db.customSelect('PRAGMA table_info($table)').get())
            '${row.data['name']} ${row.data['type']} ${row.data['notnull']} ${row.data['pk']}'
        }
    };

void main() {
  for (var version = 1; version <= 7; version++) {
    test('upgrade from version $version keeps the data and ends on the current tables', () async {
      final fresh = FLauncherDatabase.inMemory();
      final expected = await _columns(fresh);
      await fresh.close();

      final db = FLauncherDatabase(DatabaseConnection(
          NativeDatabase.memory(setup: (raw) => _create(raw, version))));
      final app = (await db.getApplications()).single;
      expect(app.packageName, 'app.example');
      expect(app.name, 'Example');
      expect(app.version, '0.0.1');
      expect(app.hidden, false);
      expect(app.lastLaunchedAt, null);
      final category = (await db.getCategories()).single;
      expect(category.id, 1);
      expect(category.name, 'Applications');
      expect(category.order, 0);
      expect(category.sort, CategorySort.manual);
      expect(category.type, CategoryType.grid);
      expect(category.columnsCount, 6);
      expect(category.rowHeight, 110);
      final member = (await db.getAppsCategories()).single;
      expect(member.categoryId, 1);
      expect(member.appPackageName, 'app.example');
      expect(await db.getLauncherSpacers(), isEmpty);
      expect(db.wasCreated, false);
      expect(await _columns(db), expected);
      await db.close();
    });
  }
}
