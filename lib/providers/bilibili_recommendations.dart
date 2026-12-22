import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class PublishedProgram {
  final String id, title, packageName, intentUri;
  final Uri? artwork;
  const PublishedProgram(
      {required this.id,
      required this.title,
      required this.packageName,
      required this.intentUri,
      this.artwork});
  factory PublishedProgram.fromJson(Map data) => PublishedProgram(
      id: data['id'].toString(),
      title: data['title'] as String? ?? '',
      packageName: data['packageName'] as String? ?? '',
      intentUri: data['intentUri'] as String? ?? '',
      artwork: Uri.tryParse(data['artwork'] as String? ?? ''));
}

class PublishedChannel {
  final String id, title;
  final List<PublishedProgram> programs;
  const PublishedChannel(this.id, this.title, this.programs);
}

class BilibiliRecommendations extends ChangeNotifier
    with WidgetsBindingObserver {
  static const channel = MethodChannel('ltv/content');
  List<PublishedChannel> channels = [];
  String status = 'loading';
  /// The TV system has no recommendation store to read, whatever is granted.
  bool get systemUnsupported =>
      status == 'permission_unavailable' || status == 'unsupported';
  bool loading = false;
  /// Off while the B站 page is hidden: nothing reads the recommendations.
  bool enabled = true;
  bool requestingPermission = false;
  String? permissionMessage;
  Map<String, dynamic> diagnostics = {};
  Future<void>? _refreshing;
  bool _disposed = false;
  Timer? _timer;
  BilibiliRecommendations({bool observe = true}) {
    if (observe) {
      WidgetsBinding.instance.addObserver(this);
      _timer = Timer.periodic(const Duration(minutes: 5), (_) => refresh());
    }
  }
  List<PublishedProgram> get programs =>
      channels.expand((channel) => channel.programs).toList();
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Startup path: wait for the first frames before the network refresh.
  void refreshAfterStartup() {
    Future<void>.delayed(const Duration(seconds: 4), refresh);
  }

  Future<void> refresh() {
    if (_disposed || !enabled) return Future.value();
    return _refreshing ??= _refresh().whenComplete(() {
      _refreshing = null;
    });
  }

  Future<void> _refresh() async {
    loading = true;
    _notify();
    try {
      final data =
          await channel.invokeMapMethod<String, dynamic>('recommendations');
      if (_disposed) return;
      status = data?['status'] as String? ?? 'provider_unavailable';
      diagnostics = data ?? {};
      channels = (data?['channels'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => PublishedChannel(
              item['id'].toString(),
              item['title'] as String? ?? '',
              (item['programs'] as List? ?? const [])
                  .whereType<Map>()
                  .map(PublishedProgram.fromJson)
                  .toList()))
          .toList();
    } catch (_) {
      status = 'provider_unavailable';
      channels = [];
      diagnostics = {};
    } finally {
      loading = false;
      _notify();
    }
  }

  Future<void> requestPermission() async {
    if (requestingPermission || _disposed) return;
    requestingPermission = true;
    permissionMessage = '正在请求系统允许读取推荐…';
    _notify();
    try {
      if (_refreshing != null) await _refreshing;
      final result = await channel
          .invokeMethod('requestPermission')
          .timeout(const Duration(seconds: 35));
      if (_disposed) return;
      final outcome = result == true
          ? 'granted'
          : result == false
              ? 'denied'
              : result;
      if (_refreshing != null) await _refreshing;
      await refresh();
      if (_disposed) return;
      permissionMessage = switch (outcome) {
        'granted' => programs.isEmpty
            ? '读取权限已允许，但目前没有可显示的推荐。'
            : '读取权限已允许，已读取 ${programs.length} 条推荐。',
        'permission_unavailable' => '电视系统未提供这项读取权限，无法通过此按钮授权。',
        'permission_restricted' => '电视系统将这项权限设为受限权限，无法通过普通授权弹窗开启。',
        'request_timeout' => '未收到系统授权结果，请返回后重新检查连接状态。',
        'request_pending' => '系统授权请求仍在处理，请稍后重新检查。',
        'request_unavailable' => '电视系统无法打开授权请求，读取尚未允许。',
        _ => '系统未授予读取权限。如果没有弹窗，可能已被拒绝或受电视系统限制。',
      };
    } catch (_) {
      if (!_disposed) permissionMessage = '未能完成授权检查，请稍后重试。';
    } finally {
      requestingPermission = false;
      _notify();
    }
  }

  Future<bool> openPermissionSettings() async {
    try {
      return await channel.invokeMethod<bool>('openPermissionSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> open(PublishedProgram program) async {
    if (program.intentUri.isEmpty) return false;
    try {
      return await channel.invokeMethod<bool>('openRecommendation', {
            'packageName': program.packageName,
            'intentUri': program.intentUri
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
