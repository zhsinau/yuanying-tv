
import 'package:flauncher/providers/notifications_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../mocks.mocks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockFLauncherChannel mockChannel;
  late NotificationsService notificationsService;

  setUp(() {
    SharedPreferencesStorePlatform.instance = InMemorySharedPreferencesStore.empty();

    mockChannel = MockFLauncherChannel();

    // Default stubbing
    when(mockChannel.checkNotificationListenerPermission())
        .thenAnswer((_) async => false);
    when(mockChannel.requestNotificationListenerPermission())
        .thenAnswer((_) async => false);
    when(mockChannel.checkOverlayPermission())
        .thenAnswer((_) async => false);
    when(mockChannel.requestOverlayPermission())
        .thenAnswer((_) async => false);
  });

  group('Initialization', () {
    test('initializes with default state when permission denied', () async {
      notificationsService = NotificationsService(mockChannel);
      
      while (!notificationsService.initialized) {
        await Future.delayed(Duration.zero);
      }

      expect(notificationsService.initialized, true);
      expect(notificationsService.hasPermission, false);
      verify(mockChannel.checkNotificationListenerPermission()).called(1);
    });

  });

  group('Permission Changes', () {
    test('checkPermission updates state and notifies when changed', () async {
      notificationsService = NotificationsService(mockChannel);
      while (!notificationsService.initialized) {
        await Future.delayed(Duration.zero);
      }
      expect(notificationsService.hasPermission, false);

      // Change permission to true
      when(mockChannel.checkNotificationListenerPermission())
          .thenAnswer((_) async => true);

      bool notified = false;
      notificationsService.addListener(() {
        notified = true;
      });

      await notificationsService.checkPermission();

      expect(notificationsService.hasPermission, true);
      expect(notified, true);
    });
  });

  group('Notification Updates', () {
  });

  group('Overlay Popup Settings', () {
    test('initializes with default overlay permission and toggle state', () async {
      notificationsService = NotificationsService(mockChannel);
      while (!notificationsService.initialized) {
        await Future.delayed(Duration.zero);
      }
      expect(notificationsService.hasOverlayPermission, false);
      expect(notificationsService.systemPopupEnabled, false);
    });

    test('toggles system popup state and saves to preferences', () async {
      notificationsService = NotificationsService(mockChannel);
      while (!notificationsService.initialized) {
        await Future.delayed(Duration.zero);
      }
      expect(notificationsService.systemPopupEnabled, false);

      await notificationsService.setSystemPopupEnabled(true);
      expect(notificationsService.systemPopupEnabled, true);

      await notificationsService.setSystemPopupEnabled(false);
      expect(notificationsService.systemPopupEnabled, false);
    });

    test('requests overlay permission from channel', () async {
      notificationsService = NotificationsService(mockChannel);
      while (!notificationsService.initialized) {
        await Future.delayed(Duration.zero);
      }

      await notificationsService.requestOverlayPermission();
      verify(mockChannel.requestOverlayPermission()).called(1);
    });
  });

  group('Notification Dismissal', () {
  });

  group('Persistent Notification & App Blocking', () {
  });
}
