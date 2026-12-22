import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'discovery_service_test.dart'
    show FakeDiscoveryApi, MemoryDiscoveryStorage;

void main() {
  test('explicit disconnect stays disconnected with a bundled fallback',
      () async {
    final storage = MemoryDiscoveryStorage()..token = '';
    final service = DiscoveryService(api: FakeDiscoveryApi(), storage: storage);
    await service.initialize();
    expect(service.hasCredential, isFalse);
    service.dispose();
  });

  test('a missing local value uses the bundled fallback', () async {
    final storage = MemoryDiscoveryStorage();
    final service = DiscoveryService(api: FakeDiscoveryApi(), storage: storage);
    await service.initialize();
    expect(service.hasCredential,
        const String.fromEnvironment('TMDB_READ_TOKEN').isNotEmpty);
    expect(storage.token, isNull);
    service.dispose();
  });

  test('a configured local credential survives service recreation', () async {
    final storage = MemoryDiscoveryStorage();
    final service = DiscoveryService(api: FakeDiscoveryApi(), storage: storage);
    await service.setCredential('fixture-local-token');
    service.dispose();
    final restored =
        DiscoveryService(api: FakeDiscoveryApi(), storage: storage);
    await restored.initialize();
    expect(restored.hasCredential, isTrue);
    expect(storage.token, 'fixture-local-token');
    restored.dispose();
  });
}
