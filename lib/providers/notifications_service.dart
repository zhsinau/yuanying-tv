import 'package:flutter/widgets.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:shared_preferences/shared_preferences.dart';

class NotificationsService extends ChangeNotifier with WidgetsBindingObserver {
  final FLauncherChannel _channel;
  bool _hasPermission = false;
  bool _hasOverlayPermission = false;
  bool _systemPopupEnabled = false;
  bool _initialized = false;
  int _callCount = 0;
  SharedPreferences? _prefs;

  NotificationsService(this._channel) {
    _init();
    WidgetsBinding.instance.addObserver(this);
  }

  bool get hasPermission => _hasPermission;
  bool get hasOverlayPermission => _hasOverlayPermission;
  bool get systemPopupEnabled => _systemPopupEnabled;
  bool get initialized => _initialized;

  Future<void> _init() async {
    final localCallCount = ++_callCount;
    _prefs = await SharedPreferences.getInstance();
    if (localCallCount != _callCount) return;

    _systemPopupEnabled = _prefs?.getBool('system_notifications_popup') ?? false;

    final bool allowed = await _channel.checkNotificationListenerPermission();
    if (localCallCount != _callCount) return;

    _hasPermission = allowed;

    final bool overlayAllowed = await _channel.checkOverlayPermission();
    if (localCallCount != _callCount) return;

    _hasOverlayPermission = overlayAllowed;

    _initialized = true;
    notifyListeners();
  }

  Future<void> checkPermission() async {
    final localCallCount = ++_callCount;
    final bool allowed = await _channel.checkNotificationListenerPermission();
    if (localCallCount != _callCount) return;

    _hasPermission = allowed;

    notifyListeners();
  }

  Future<bool> requestPermission() async {
    return await _channel.requestNotificationListenerPermission();
  }

  Future<bool> openAppNotificationSettings() async {
    return await _channel.openAppNotificationSettings();
  }

  Future<void> checkOverlayPermission() async {
    final localCallCount = ++_callCount;
    final bool allowed = await _channel.checkOverlayPermission();
    if (localCallCount != _callCount) return;

    if (_hasOverlayPermission != allowed) {
      _hasOverlayPermission = allowed;
      notifyListeners();
    }
  }

  Future<bool> requestOverlayPermission() async {
    return await _channel.requestOverlayPermission();
  }

  Future<void> setSystemPopupEnabled(bool enabled) async {
    _systemPopupEnabled = enabled;
    await _prefs?.setBool('system_notifications_popup', enabled);
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      checkPermission();
      checkOverlayPermission();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
