import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/scope_creation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'final_resolver_test.dart' as f;

/// Lists [counts] rows on successive reads, then the last count forever.
class Growing extends QuarkShareResolver {
  final List<int> counts;
  int reads = 0;
  Growing(this.counts);
  @override
  Future<Map<String, dynamic>> archiveApi(String path, Cancellation t,
      {Map<String, dynamic>? body, Map<String, String> params = const {}}) async {
    final n = counts[reads.clamp(0, counts.length - 1)];
    reads++;
    return {'data': {'list': [for (var i = 0; i < n; i++) {'fid': 'f$i', 'dir': true, 'file_name': 'f$i', 'pdir_fid': 'p'}]}};
  }
}

void main() {
  test('a folder that appears between two reads settles instead of failing', () async {
    final api = Growing([11, 12, 12]);
    final listing = await ScopeCreation(api, f.Memory())
        .stableList('p', Cancellation(), settleReads: 2, settle: Duration.zero);
    expect(listing.rows.length, 12);
    expect(api.reads, 3);
  });
  test('without settling, a changed pair is unstable as before', () async {
    await expectLater(
        ScopeCreation(Growing([11, 12, 12]), f.Memory()).stableList('p', Cancellation()),
        throwsA(isA<PlaybackFailure>().having((e) => e.kind, 'kind', 'ARCHIVE_SCOPE_LIST_UNSTABLE')));
  });
  test('a listing that keeps changing is still unstable', () async {
    final api = Growing([1, 2, 3, 4, 5, 6]);
    await expectLater(
        ScopeCreation(api, f.Memory()).stableList('p', Cancellation(), settleReads: 2, settle: Duration.zero),
        throwsA(isA<PlaybackFailure>().having((e) => e.kind, 'kind', 'ARCHIVE_SCOPE_LIST_UNSTABLE')));
  });
}
