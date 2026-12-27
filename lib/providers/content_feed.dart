import '../playback/playback_priority.dart';
import '../playback/pansou.dart';
import 'bounded_http.dart';
import 'daily_refresh_policy.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/content_item.dart';

class FeedRequest {
  final String column;
  final Map<String, String> filters;
  const FeedRequest(this.column, [this.filters = const {}]);
  String get key {
    final keys = filters.keys.toList()..sort();
    return jsonEncode([
      column,
      {for (final key in keys) key: filters[key]}
    ]);
  }
}

class FeedPage {
  final List<ContentItem> items;
  final bool hasMore;
  const FeedPage(this.items, this.hasMore);
}

abstract class ContentFeedApi {
  String get provider;
  Future<FeedPage> fetch(FeedRequest request, int page);
  Future<ContentItem> detail(ContentItem item) async => item;
}

abstract class FeedStorage {
  Future<Map<String, dynamic>?> read(String provider, String key);
  Future<void> write(String provider, String key, Map<String, dynamic> data);
}

/// Storage that takes list items already encoded, so saving one more page does
/// not encode or copy the pages before it again.
abstract class EncodedFeedStorage {
  Future<void> writeEncoded(String provider, String key,
      Map<String, dynamic> header, List<String> items);
}

class FileFeedStorage implements FeedStorage, EncodedFeedStorage {
  final Future<Directory> Function()? directory;
  FileFeedStorage({this.directory});
  Future<File> _file(String provider, String key) async {
    final root = directory != null
        ? await directory!()
        : await getApplicationSupportDirectory();
    final folder = await Directory('${root.path}/provider-feeds-v1/$provider')
        .create(recursive: true);
    // The key is deterministic, reversible and does not permit path traversal.
    final name = base64Url.encode(utf8.encode(key)).replaceAll('=', '');
    return File('${folder.path}/$name.json');
  }

  @override
  Future<Map<String, dynamic>?> read(String provider, String key) async {
    try {
      final file = await _file(provider, key);
      if (!await file.exists()) return null;
      // Long lists take long enough to parse to drop frames while scrolling.
      if (await file.length() > _offThreadBytes) {
        final path = file.path;
        return await Isolate.run(() => _decodeFile(path));
      }
      return Map<String, dynamic>.from(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(
      String provider, String key, Map<String, dynamic> data) async {
    await _writeFile((await _file(provider, key)).path, jsonEncode(data));
  }

  @override
  Future<void> writeEncoded(String provider, String key,
      Map<String, dynamic> header, List<String> items) async {
    await _writeOffThread((await _file(provider, key)).path, header, items);
  }

  static const _offThreadBytes = 16 * 1024;

  static Map<String, dynamic> _decodeFile(String path) =>
      Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()));

  // Static so the closure captures only what it sends. Strings are shared with
  // the other isolate, not copied.
  static Future<void> _writeOffThread(
          String path, Map<String, dynamic> header, List<String> items) =>
      Isolate.run(() {
        final head = jsonEncode(header);
        return _writeFile(path,
            '${head.substring(0, head.length - 1)},"items":[${items.join(',')}]}');
      });

  static Future<void> _writeFile(String path, String text) async {
    final file = File(path);
    final temporary = File('$path.tmp');
    await temporary.writeAsString(text, flush: true);
    await temporary.rename(path);
    // Bound disk growth when users explore many filter combinations.
    final files = await file.parent
        .list()
        .where((entry) => entry is File && entry.path.endsWith('.json'))
        .cast<File>()
        .toList();
    if (files.length <= 80) return;
    final dated = await Future.wait(files
        .map((entry) async => MapEntry(entry, (await entry.stat()).modified)));
    dated.sort((a, b) => a.value.compareTo(b.value));
    for (final entry in dated.take(dated.length - 80)) {
      if (entry.key.path != file.path) await entry.key.delete();
    }
  }
}

/// Each instance owns one provider. Network failures never escape into the home.
class ContentFeed extends ChangeNotifier {
  final ContentFeedApi api;
  final FeedStorage storage;
  final DateTime Function() clock;
  final Duration ttl;
  final bool daily;
  final bool brisbaneDaily;
  final bool localDaily;
  /// A new day replaces a long list from the top, page by page. The rest of
  /// yesterday's list stays in place until its page has arrived, so the wall
  /// neither shrinks to one page nor waits for each page again.
  final bool keepTail;
  final _admissionStop=Cancellation();
  bool get _calendarDaily=>brisbaneDaily||localDaily;
  String _calendarDay(DateTime d)=>localDaily?localDay(d):brisbaneDay(d);
  final bool queueForcedRefresh;
  final Duration requestTimeout;
  bool _queuedForce = false;
  FeedRequest request;
  List<ContentItem> items = [];
  bool enabled = true, loading = false, hasMore = false;
  String? error;
  int page = 0, _generation = 0, _failures = 0;
  DateTime? _retryAfter;
  DateTime? updatedAt;
  // Set while the list still ends with yesterday's pages, up to _tailPage.
  int? _fresh;
  int _tailPage = 0;
  /// How many items from the top belong to the pages loaded since the last
  /// refresh. Everything after them is yesterday's order.
  int get freshCount => (_fresh ?? items.length).clamp(0, items.length);
  bool _disposed = false;
  // Counts saves per stored list, so a feed knows whether another feed sharing
  // the list has changed it since this one last read or wrote it.
  static final _revisions = Expando<Map<String, int>>();
  String? _syncedKey;
  int _syncedRevision = 0;
  Map<String, int> get _saves => _revisions[storage] ??= {};
  String _listKey(FeedRequest value) => '${api.provider}|${value.key}';
  int _revision(FeedRequest value) => _saves[_listKey(value)] ?? 0;
  void _synced(FeedRequest value, {bool saved = false}) {
    if (saved) _saves[_listKey(value)] = _revision(value) + 1;
    _syncedKey = _listKey(value);
    _syncedRevision = _revision(value);
  }

  bool _freshAt(DateTime saved) {
    String day(DateTime date) => '${date.year}-${date.month}-${date.day}';
    return _calendarDaily
        ? _calendarDay(saved) == _calendarDay(clock())
        : daily
            ? day(saved) == day(clock())
            : clock().difference(saved) < ttl;
  }

  /// The list in memory is today's and matches what is stored, so reading it
  /// again would only rebuild the page. Focus moves ask for this constantly.
  bool get _currentInMemory =>
      items.isNotEmpty &&
      error == null &&
      updatedAt != null &&
      _syncedKey == _listKey(request) &&
      _syncedRevision == _revision(request) &&
      _freshAt(updatedAt!);
  ContentFeed(this.api,
      {FeedStorage? storage,
      DateTime Function()? clock,
      this.ttl = const Duration(hours: 3),
      this.daily = false,
      this.brisbaneDaily = false,
      this.localDaily = false,
      this.keepTail = false,
      this.queueForcedRefresh = false,
      this.requestTimeout = const Duration(seconds: 18),
      this.request = const FeedRequest('popular')})
      : storage = storage ?? FileFeedStorage(),
        clock = clock ?? DateTime.now;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void setEnabled(bool value) {
    if (enabled == value) return;
    enabled = value;
    _generation++;
    loading = false;
    _notify();
  }

  /// [asked]: someone chose this and is waiting for it, so earlier failures do
  /// not hold it back the way they hold back automatic updates.
  Future<void> select(FeedRequest value, {bool asked = false}) async {
    if (value.key == request.key && items.isNotEmpty) {
      await refresh();
      return;
    }
    request = value;
    _queuedForce = false;
    _generation++;
    items = [];
    _fresh = null;
    page = 0;
    hasMore = false;
    loading = false;
    error = null;
    updatedAt = null;
    _notify();
    await _load(reset: true, asked: asked);
  }

  Future<void> refresh({bool force = false}) =>
      _load(reset: true, force: force);
  Future<void> loadMore() async {
    if (hasMore) await _load(reset: false);
  }

  /// Replaces the next page of yesterday's order with today's.
  Future<void> renewMore() async {
    if (_fresh != null) await _load(reset: false, renew: true);
  }

  static final _encoded = Expando<String>();
  Future<void> _save(FeedRequest value, Map<String, dynamic> header,
      List<ContentItem> list) async {
    final target = storage;
    if (target is! EncodedFeedStorage) {
      return target.write(api.provider, value.key,
          {...header, 'items': list.map((item) => item.toJson()).toList()});
    }
    final texts = <String>[];
    var fresh = 0;
    for (final item in list) {
      var text = _encoded[item];
      if (text == null) {
        // A long list read back from disk is encoded in slices between frames.
        if (++fresh % 20 == 0) await Future<void>.delayed(Duration.zero);
        text = _encoded[item] = jsonEncode(item.toJson());
      }
      texts.add(text);
    }
    await (target as EncodedFeedStorage)
        .writeEncoded(api.provider, value.key, header, texts);
  }

  Future<void> _load({required bool reset, bool force = false, bool renew = false, bool asked = false}) async {
    if (_disposed || !enabled) return;
    if (loading) {
      if (force && queueForcedRefresh) _queuedForce = true;
      return;
    }
    if (reset && !force && _currentInMemory) return;
    final generation = _generation;
    final selected = request;
    bool current() => !_disposed && enabled && generation == _generation;
    loading = true;
    error = null;
    _notify();
    try {
      String day(DateTime date) => '${date.year}-${date.month}-${date.day}';
      final today = _calendarDaily ? _calendarDay(clock()) : day(clock());
      Map<String,dynamic>? dailyState;
      var cached = false;
      if (reset) {
        final cache = await storage.read(api.provider, selected.key);
        if (!current()) return;
        if (cache != null) {
          try {
            items = (cache['items'] as List)
                .map((entry) =>
                    ContentItem.fromJson(Map<String, dynamic>.from(entry)))
                .toList();
            page = (cache['page'] as num).toInt();
            // Only today's list still knows how far it was renewed.
            _fresh = keepTail && _freshAt(DateTime.tryParse('${cache['saved']}') ?? DateTime(0))
                ? (cache['fresh'] as num?)?.toInt() : null;
            if (_fresh != null) {
              _tailPage = page;
              page = (cache['freshPage'] as num).toInt();
            }
            hasMore = cache['hasMore'] == true;
            cached = items.isNotEmpty;
            _notify();
            final saved = DateTime.parse(cache['saved'] as String);
            updatedAt = saved;
            if (!force &&
                (_calendarDaily ? cache['successDay'] == today : (daily ? day(saved) == today : clock().difference(saved) < ttl))) {
              _synced(selected);
              return;
            }
          } catch (_) {/* Invalid cache does not prevent a live request. */}
        }
      }
      if (daily && !_calendarDaily && reset && !force && cached) {
        final attempt = await storage.read(api.provider, '_daily_attempt');
        if (!current()) return;
        if (attempt?['day'] == today) return;
      }
      if (daily && !_calendarDaily && reset && !force && !cached) {
        final attempt =
            await storage.read(api.provider, '_attempt:${selected.key}');
        if (!current()) return;
        if (attempt?['day'] == today && !asked) {
          error = '今日更新未成功，请手动重试';
          return;
        }
      }
      if (_calendarDaily && reset) {
        dailyState=await storage.read('${api.provider}-daily-state-v1', '_daily_state:${selected.key}');
        if(!current()) return;
        if(!force && !asked && dailyState?['day']==today) {
          final count=dailyState?['failures'] as int? ?? 0;
          final retry=DateTime.tryParse(dailyState?['retryAt'] as String? ?? '');
          if(count>=3 || (retry!=null && clock().toUtc().isBefore(retry))) {
            error='自动更新暂不可用，可手动刷新'; return;
          }
        }
      }
      if(_calendarDaily && dailyState?['day'] != today) {_retryAfter=null;_failures=0;}
      if (!force && !asked && _retryAfter != null && clock().isBefore(_retryAfter!)) {
        error = '稍后重试';
        return;
      }
      if (daily && !_calendarDaily && reset) {
        try {
          await storage.write(api.provider, '_daily_attempt', {'day': today});
          await storage
              .write(api.provider, '_attempt:${selected.key}', {'day': today});
        } catch (_) {
          /* Content remains available if preferences cannot be persisted. */
        }
      }
      final extend = !reset && !renew && _fresh != null;
      final next = reset ? 1 : (extend ? _tailPage : page) + 1;
      final releaseBackground=await PlaybackPriority.shared.inBackground(()=>PlaybackPriority.shared.admit(_admissionStop));
      FeedPage result;
      try {
        if(!current())return;
        result=await PlaybackPriority.shared.essential(()=>api.fetch(selected,next).timeout(requestTimeout));
      } finally {releaseBackground();}
      if (!current()) return;
      final merged = reset ? <ContentItem>[] : renew ? items.take(freshCount).toList() : [...items];
      final old = reset ? items : renew ? items.sublist(freshCount) : const <ContentItem>[];
      final seen = merged.map((item) => item.key).toSet();
      for (final item in result.items) {
        if (seen.add(item.key)) merged.add(item);
      }
      final arrived = merged.length;
      final more = result.hasMore && result.items.isNotEmpty;
      if (reset) {
        final pages = _fresh == null ? page : _tailPage;
        _fresh = null;
        if (keepTail && more && pages > 1 && old.length > arrived) {
          // Never longer than yesterday, or leftovers would pile up.
          merged.addAll(old.where((item) => seen.add(item.key)).take(old.length - arrived));
          _fresh = arrived;
          _tailPage = pages;
        }
        page = next;
        hasMore = more;
      } else if (renew) {
        merged.addAll(old.where((item) => seen.add(item.key)));
        page = next;
        _fresh = more && next < _tailPage ? arrived : null;
        if (!more) hasMore = false;
      } else {
        if (extend) {_tailPage = next;} else {page = next;}
        hasMore = more;
      }
      items = merged;
      if (reset || updatedAt == null) updatedAt = clock();
      _failures = 0;
      _retryAfter = null;
      try {
        // Show the page before saving it.
        _notify();
        await _save(selected, {
          'saved': updatedAt!.toIso8601String(),
          if(_calendarDaily) 'successDay': reset ? today : _calendarDay(updatedAt!),
          'page': _fresh == null ? page : _tailPage,
          'hasMore': hasMore,
          if (_fresh != null) ...{'fresh': _fresh, 'freshPage': page},
        }, items);
        if (current()) _synced(selected, saved: true);
        if(_calendarDaily && reset) await storage.write('${api.provider}-daily-state-v1','_daily_state:${selected.key}',{'day':today,'failures':0});
      } catch (_) {/* Read-only/full disks must not hide fetched content. */}
    } catch (_) {
      if (current()) {
        _failures = (_failures + 1).clamp(1, 6);
        _retryAfter =
            clock().add(Duration(seconds: 15 * (1 << (_failures - 1))));
        error = items.isEmpty ? '暂时无法获取内容，请稍后重试' : '新数据暂不可用 · 显示缓存内容';
        if(_calendarDaily && reset) {
          try {
            final day=_calendarDay(clock());
            final previous=await storage.read('${api.provider}-daily-state-v1','_daily_state:${selected.key}');
            if(current()) await storage.write('${api.provider}-daily-state-v1','_daily_state:${selected.key}', {
              'day':day,'failures': (previous?['day']==day ? (previous?['failures'] as int? ?? 0) : 0)+1,
              'retryAt':_retryAfter!.toUtc().toIso8601String()});
          } catch(_) {}
        }
      }
    } finally {
      if (current()) {
        loading = false;
        _notify();
        if (_queuedForce) {
          _queuedForce = false;
          await _load(reset: true, force: true);
        }
      }
    }
  }

  @override
  void dispose() {
    _admissionStop.cancel();
    _disposed = true;
    _generation++;
    super.dispose();
  }
}

/// Anonymous requests only; no account/session scraping or proxy dependency.
class PublicJsonClient {
  final HttpClient client;
  PublicJsonClient({HttpClient? client}) : client = client ?? HttpClient() {
    this.client.connectionTimeout = const Duration(seconds: 8);
    this.client.maxConnectionsPerHost = 2;
    this.client.userAgent =
        'Mozilla/5.0 (Linux; Android 9) AppleWebKit/537.36 Chrome/120.0 Safari/537.36';
  }
  static Map<String, dynamic> _decode(Uint8List data) =>
      Map<String, dynamic>.from(jsonDecode(utf8.decode(data)));
  static Future<Map<String, dynamic>> _offThread(Uint8List data) =>
      Isolate.run(() => _decode(data));
  Future<Map<String, dynamic>> get(Uri uri, {required String referer}) async {
    final request = await openWithin(client, uri, const Duration(seconds: 10));
    request.headers.set('Referer', referer);
    request.headers.set('Accept', 'application/json');
    final response = await answerWithin(request, const Duration(seconds: 10));
    if (response.statusCode != 200) {
      await response.drain<void>();
      throw HttpException('HTTP ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 10))) {
      bytes.add(chunk);
      if (bytes.length > 4 * 1024 * 1024)
        throw const FormatException('Response too large');
    }
    final data = bytes.takeBytes();
    // A page of titles takes long enough to parse to drop frames while scrolling.
    return data.length > 16 * 1024 ? await _offThread(data) : _decode(data);
  }
}
