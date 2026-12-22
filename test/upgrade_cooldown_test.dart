import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';

void main() {
  test('failed copies cool down for 2, 6, then 24 hours', () {
    expect(SmartPreparationService.upgradeCooldown(0), Duration.zero);
    expect(SmartPreparationService.upgradeCooldown(1), const Duration(hours: 2));
    expect(SmartPreparationService.upgradeCooldown(2), const Duration(hours: 6));
    expect(SmartPreparationService.upgradeCooldown(3), const Duration(hours: 24));
    expect(SmartPreparationService.upgradeCooldown(9), const Duration(hours: 24));
  });
  test('failure times survive the plan round trip', () {
    final p = SmartPreparationPlan(id: 'x', account: 'a', content: 'c', target: 't');
    p.attempts['f'] = 2;
    p.failedAt['f'] = 1234;
    final back = SmartPreparationPlan.fromJson(p.toJson());
    expect(back.failedAt, {'f': 1234});
    expect(back.attempts, {'f': 2});
  });
}
