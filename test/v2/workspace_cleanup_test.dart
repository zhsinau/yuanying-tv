import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'final_resolver_test.dart' as f;

/// The user's drive: folder id to (parent, name).
class Drive extends QuarkShareResolver {
  final rows = <String, (String, String)>{'root': ('0', 'YUANYING')};
  final deleted = <String>[];
  var made = 0;
  @override
  Future<String?> workspaceAccount() async => 'me';
  @override
  Future<Map<String, dynamic>> archiveApi(String path, Cancellation t,
      {Map<String, dynamic>? body, Map<String, String> params = const {}}) async {
    t.check();
    if (path == 'file') {
      final parts = (body!['dir_path'] as String).split('/').where((s) => s.isNotEmpty).toList();
      final parent = parts.length == 1 ? '0' : rows.entries.firstWhere((e) => e.value.$2 == parts[parts.length - 2]).key;
      final id = 'made${++made}';
      rows[id] = (parent, parts.last);
      return {'data': {'fid': id, 'pdir_fid': parent}};
    }
    if (path != 'file/sort') throw StateError(path);
    return {'data': {'list': [
      for (final e in rows.entries)
        if (e.value.$1 == params['pdir_fid']) {'fid': e.key, 'pdir_fid': e.value.$1, 'file_name': e.value.$2, 'dir': true}
    ]}};
  }
  @override
  Future<void> deleteEmptyWork({required String account, required String rootFid, required String workFid,
      required String workName, required Cancellation cancellation}) async {
    expect(rows[workFid], (rootFid, workName));
    expect(rows.values.any((r) => r.$1 == workFid), isFalse);
    rows.remove(workFid);
    deleted.add(workName);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Drive drive;
  late f.Memory memory;
  late QuarkWorkspace workspace;
  const key = '${QuarkWorkspace.registryKey}:me';
  Map works() => memory.data[key]!['works'] as Map;
  void age() {
    for (final row in works().values) (row as Map)['usedAt'] = DateTime.now().subtract(const Duration(hours: 1)).toIso8601String();
  }
  setUp(() {
    drive = Drive();
    memory = f.Memory();
    workspace = QuarkWorkspace(drive, memory);
  });

  test('empty show folders made by this app go; everything else stays', () async {
    await workspace.ensureWork('a', '甲', '2026', Cancellation());
    await workspace.ensureWork('b', '乙', '2026', Cancellation());
    drive.rows['mine'] = ('root', '丙 (2026)'); // made by the user or another device
    // Just made: a save is about to use it.
    await workspace.collectOne(Cancellation());
    expect(drive.deleted, isEmpty);
    age();
    drive.rows['note'] = ('made1', '自己放的文件夹');
    for (var i = 0; i < 4; i++) await workspace.collectOne(Cancellation());
    expect(drive.deleted, ['乙 (2026)']);
    expect(works().keys, ['a']);
    expect(drive.rows.keys, containsAll(['mine', 'note', 'made1']));
  });

  test('a folder with saved files on record is not looked at', () async {
    await workspace.ensureWork('a', '甲', '2026', Cancellation());
    age();
    memory.data[key]!['jobs'] = {'j': {'fid': 'j', 'rootFid': 'made1', 'movieKey': 'a', 'state': 'ACTIVE', 'createdByLauncher': true}};
    await workspace.collectOne(Cancellation());
    expect(drive.deleted, isEmpty);
  });

  test('folders deleted by hand are made again for the next save', () async {
    await workspace.ensureWork('a', '甲', '2026', Cancellation());
    drive.rows.remove('made1');
    await workspace.ensureWork('a', '甲', '2026', Cancellation());
    expect(drive.rows['made2'], ('root', '甲 (2026)'));
    // The whole folder of the app as well.
    drive.rows.clear();
    await workspace.ensureWork('a', '甲', '2026', Cancellation());
    expect(drive.rows.values.map((r) => r.$2), ['YUANYING', '甲 (2026)']);
    drive.rows.clear();
    await workspace.ensureWork('a', '甲', '2026', Cancellation());
    expect(drive.rows.values.map((r) => r.$2), ['YUANYING', '甲 (2026)']);
  });
}
