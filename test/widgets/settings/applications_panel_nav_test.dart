import 'package:flauncher/providers/apps_service.dart';
import 'package:flauncher/widgets/settings/applications_panel_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:provider/provider.dart';
import 'package:flauncher/l10n/app_localizations.dart';

import '../../mocks.dart';
import '../../mocks.mocks.dart';

void main() {
  setUpAll(() async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.window.physicalSizeTestValue = const Size(1280, 720);
    binding.window.devicePixelRatioTestValue = 1.0;
  });

  testWidgets("Left/Right arrow keys switch tabs in ApplicationsPanelPage", (tester) async {
    final appsService = MockAppsService();
    // Setup some fake apps to populate tabs
    when(appsService.applications).thenReturn([
      fakeApp(packageName: "pkg.tv", name: "TV App", sideloaded: false, hidden: false),
      fakeApp(packageName: "pkg.sideload", name: "Sideload App", sideloaded: true, hidden: false),
    ]);
    // Mock category for favorites (even if empty)
    when(appsService.categories).thenReturn([]); 

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppsService>.value(value: appsService),
        ],
        builder: (_, __) => MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: ApplicationsPanelPage()),
          onGenerateRoute: (settings) => MaterialPageRoute(builder: (_) => Container()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text("Applications"), findsOneWidget);
    expect(find.text("TV App"), findsOneWidget);
    expect(find.text("Sideload App"), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text("Favorite Apps"), findsOneWidget);
    expect(find.text("TV App"), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text("Applications"), findsOneWidget);
    expect(find.text("TV App"), findsOneWidget);

    // Left on the first tab stays there.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text("Applications"), findsOneWidget);
  });
}
