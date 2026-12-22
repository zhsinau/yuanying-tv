import 'preflight_evidence.dart';
import 'pansou.dart';
import 'resource.dart';
import 'local_range_proxy.dart';
import 'quark_resolver.dart';
import 'media_readiness.dart';
import 'episode_binding.dart';
import 'search_trace.dart';

/// A show binding is identity evidence, never access or playback permission.
/// This independent manual path does not open or change a MovieSession.
class SerialPlaybackPreparation {
  final QuarkShareResolver quark;
  final MediaReadiness readiness;
  const SerialPlaybackPreparation(this.quark, this.readiness);

  Future<ResolvedMedia> prepare(ShareFile selected, Cancellation token) async {
    final clock=Stopwatch()..start();
    var phase='SERIAL_PREPARE';
    final accountBefore=await quark.workspaceAccount();
    try {
    token.check();
    if (!selected.isVideo) throw const PlaybackFailure('UNSUPPORTED_MEDIA');
    final path = selected.path.contains('/')
        ? selected.path.substring(0, selected.path.lastIndexOf('/'))
        : '';
    // A saved file's fid is already known: ask for its address straight away.
    // Only when that fails is the folder listed, to tell a removed file from
    // a network fault. Shares still list first, since their tokens change.
    if (selected.accountOwned) {
      try {
        phase='MEDIA_PREPARE';
        final media = await readiness.prepare(quark, selected, token, readdressOnNetwork: true);
        token.check();
        if(await quark.workspaceAccount()!=accountBefore)throw const PlaybackFailure('AUTH_REQUIRED');
        searchTrace('serialOwnedDirect', {'elapsedMs': clock.elapsedMilliseconds});
        return media;
      } on PlaybackFailure catch (e) {
        token.check();
        // Network faults would fail the listing too; only Quark refusing the
        // file is worth a listing, to tell a removed file apart.
        if (!const ['RESOLVE_FAILED', 'LINK_BAD'].contains(e.kind)) rethrow;
        searchTrace('serialOwnedDirectFallback', {'kind': e.kind, 'elapsedMs': clock.elapsedMilliseconds});
      }
    }
    final media = await readiness.prepare(quark, selected, token, readdressOnNetwork: true, directory: (child) async {
    phase='DIRECTORY';
    final listing = selected.accountOwned
        ? SerialDirectoryListing(await quark.listOwned(selected, child))
        : await quark.listSerialDirectory(selected.share, selected.parentId, path, child);
    child.check();
    final found = listing.files.where((f) => f.id == selected.id).firstOrNull;
    if (found == null) {
      throw SerialPlaybackFailure(
          listing.complete ? 'RESOURCE_GONE' : 'DIRECTORY_PARTIAL',
          listing.complete ? '文件暂不可用，请刷新或更换片源' : '当前目录列表不完整，请从原始目录重新选择');
    }
    if (!found.isVideo) throw const PlaybackFailure('UNSUPPORTED_MEDIA');
    phase='MEDIA_PREPARE';
    return found;
    });
    token.check();
    if(await quark.workspaceAccount()!=accountBefore)throw const PlaybackFailure('AUTH_REQUIRED');
    return media;
    } catch(e) { await recordPreflightFailure(selected.identity.id,phase,e,clock.elapsedMilliseconds); rethrow; }
  }
}

class SerialPlaybackFailure extends PlaybackFailure {
  @override
  final String message;
  const SerialPlaybackFailure(super.kind, this.message);
}
