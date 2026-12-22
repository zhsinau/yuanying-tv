import '../models/content_item.dart';
import 'frozen_movie_sources.dart';
import 'pansou.dart';
import 'search_provider.dart';
import 'context_qualification.dart';
import 'resource.dart';

/// Independent manual-search adapters. No MovieSession or movie scheduler state.
class ManualResourceProvider implements SearchProvider, SearchDiscoveryEvidence {
  final FrozenMovieSources sources;
  final MovieSourceSpec spec;
  int _attempt = 0;
  @override bool get discoveryIncomplete=>sources.incomplete(spec.id);
  ManualResourceProvider(this.sources, this.spec);
  @override String get id => spec.id;
  @override Future<List<SearchResource>> search(SearchQuery q,
      {Cancellation? cancellation}) async {
    final token = cancellation ?? Cancellation();
    final target = ContentItem(id: 'manual:${q.keyword}', title: q.title ?? q.keyword,
        originalTitle: q.originalTitle ?? '', date: q.year ?? '', trustedAliases:q.trustedAliases,
        kind: q.mediaType ?? 'unknown', isTv: q.mediaType == 'tv', overview: '');
    final rows = await sources.searchManual(spec, target, token, 'manual:${spec.id}:${++_attempt}');
    token.check();
    final ranked=List.of(rows);
    int priority(ShareCandidate c) => (ContextQualifier.titleMatch(target.title,c.name)?100:0) +
      (RegExp(r'全集|全\d+集|完结|complete|S\d+',caseSensitive:false).hasMatch(c.name)?10:0);
    ranked.sort((a,b)=>priority(b).compareTo(priority(a)));
    return [for (final c in ranked) SearchResource(title: c.name,
        shareUrl: Uri.https('pan.quark.cn', '/s/${c.shareId}'),
        providerId: c.source, password: c.password)];
  }
}
