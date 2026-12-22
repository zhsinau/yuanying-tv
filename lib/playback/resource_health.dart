import 'discovery_storage.dart';

/// Resource failures are discovery evidence, never movie progress or byte cache.
class ResourceHealthStore {
  final ResourceDiscoveryStorage storage;
  final DateTime Function() clock;
  ResourceHealthStore(this.storage, {DateTime Function()? clock})
      : clock = clock ?? DateTime.now;
  Future<void> failure(String resourceId, String kind) async {
    if (kind == 'CANCELLED' ||
        kind == 'AUTH_REQUIRED' ||
        kind == 'PLAYER_UNAVAILABLE') return;
    final previous = await storage.read('health:$resourceId');
    await storage.write('health:$resourceId', {
      'failedAt': clock().toIso8601String(),
      'lastFailureKind': kind,
      'count': ((previous?['count'] as num?)?.toInt() ?? 0) + 1,
      'codecIncompatible':
          kind == 'CODEC_INCOMPATIBLE' || previous?['codecIncompatible'] == true
    });
  }

  Future<void> success(String resourceId) async {
    await storage
        .write('health:$resourceId', {'count': 0, 'codecIncompatible': false});
  }

  Future<double> penalty(String resourceId) async {
    final data = await storage.read('health:$resourceId');
    if (data?['codecIncompatible'] == true) return 1000;
    final date = DateTime.tryParse(data?['failedAt'] ?? '');
    if (date == null) return 0;
    final hours = clock().difference(date).inMinutes / 60;
    return ((data?['count'] as num?)?.toDouble() ?? 0).clamp(0, 3) *
        12 *
        (1 - hours / 72).clamp(0, 1);
  }
}
