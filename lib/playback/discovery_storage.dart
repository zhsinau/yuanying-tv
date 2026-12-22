import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

/// Discovery evidence has its own namespace and retention. Metadata remains in
/// provider-feeds-v1; temporary playback bytes belong only to their session.
class ResourceDiscoveryStorage {
  final Future<Directory> Function() directory;
  final Map<String, Future<void>> _writes = {};
  static const cacheEntryLimit=8*1024*1024, protectedEntryLimit=64*1024*1024;
  static const proposedCacheBudget=64*1024*1024;
  // Unknown keys are protected. Hash filenames cannot authorize safe eviction.
  static bool rebuildable(String key)=>key.startsWith('search:')||key.startsWith('share-check:');
  int cacheWrites=0,protectedWrites=0,skippedCacheWrites=0,writtenBytes=0;
  Future<Map<String,dynamic>> _decode(File file,String key) async {
    if(await file.length()>(rebuildable(key)?cacheEntryLimit:protectedEntryLimit))
      throw FileSystemException('RECORD_TOO_LARGE: protected records fail closed',file.path);
    return Map<String,dynamic>.from(jsonDecode(await file.readAsString()));
  }
  Future<Map<String,int>> usage() async {
    final root=await directory(),folder=Directory('${root.path}/resource-discovery-v2');
    var files=0,bytes=0;
    if(await folder.exists())await for(final entry in folder.list()) {
      if(entry is File){files++;bytes+=await entry.length();}
    }
    return {'files':files,'bytes':bytes,'pendingKeys':_writes.length,'cacheWrites':cacheWrites,
      'protectedWrites':protectedWrites,'skippedCacheWrites':skippedCacheWrites,'writtenBytes':writtenBytes};
  }

  ResourceDiscoveryStorage({Future<Directory> Function()? directory})
      : directory = directory ?? getApplicationSupportDirectory;
  Future<File> _file(String key) async {
    final root = await directory();
    final folder = await Directory('${root.path}/resource-discovery-v2')
        .create(recursive: true);
    return File('${folder.path}/${sha256.convert(utf8.encode(key))}.json');
  }

  Future<Map<String, dynamic>?> read(String key) async {
    try {
      await _writes[key]?.catchError((Object _) {});
      final file = await _file(key);
      if (await file.exists()) {
        return await _decode(file,key);
      }
      // Read preview-era evidence during migration; new writes use bounded names.
      final legacyName = base64Url.encode(utf8.encode(key)).replaceAll('=', '');
      if (legacyName.length > 200) return null;
      final root = await directory();
      final legacy =
          File('${root.path}/resource-discovery-v2/$legacyName.json');
      return await _decode(legacy,key);
    } catch (e) {
      if(!rebuildable(key) && e is FileSystemException && e.message.startsWith('RECORD_TOO_LARGE'))rethrow;
      return null;
    }
  }

  /// Missing is distinct from corruption/IO failure for submission journals.
  /// Never use a best-effort cache read to authorize a cloud write.
  Future<Map<String, dynamic>?> readCritical(String key) async {
    await _writes[key];
    final file = await _file(key);
    if (await file.exists()) {
      return await _decode(file,key);
    }
    final name = base64Url.encode(utf8.encode(key)).replaceAll('=', '');
    if (name.length > 200) return null;
    final root = await directory();
    final legacy = File('${root.path}/resource-discovery-v2/$name.json');
    if (!await legacy.exists()) return null;
    return await _decode(legacy,key);
  }

  Future<void> write(String key, Map<String, dynamic> value) {
    final snapshot = jsonEncode(value);
    final bytes=utf8.encode(snapshot).length;
    if(rebuildable(key) && bytes>cacheEntryLimit){skippedCacheWrites++;return Future<void>.value();}
    if(bytes>protectedEntryLimit)return Future<void>.error(const FileSystemException('RECORD_TOO_LARGE: protected write refused'));

    final next = (_writes[key] ?? Future.value())
        .catchError((Object _) {})
        .then((_) async {
      final file = await _file(key), tmp = await _file('$key.tmp');
      await tmp.writeAsString(snapshot, flush: true);
      await tmp.rename(file.path);
      writtenBytes+=bytes;
      if(rebuildable(key))cacheWrites++;else protectedWrites++;
    });
    _writes[key] = next;
    return next.whenComplete(() {
      if (identical(_writes[key], next)) _writes.remove(key);
    });
  }
}
