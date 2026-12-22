import '../models/content_item.dart';
import 'episode_binding.dart';
import 'movie_watch_state.dart';

/// Read-only aliases for the account resource pool, not for personal progress.
/// A provider ID must prove the join; an identical title is never enough.
Set<(String, String)> familySerialRecords(ContentItem incoming,
    EpisodeBindingStore store, MovieWatchStateStore watch, String account) {
  const prefix = 'serial.bindings.v1:';
  Map<String, String> ids(String key, Map<String, String> metadata) => {
        ...metadata,
        if (key.startsWith('tmdb:tv:')) 'tmdb': key.substring(8),
        if (key.startsWith('douban:')) 'douban': key.substring(7),
      };
  final wanted = ids(incoming.key, incoming.providerIds);
  final result = <(String, String)>{};
  for (final key in store.prefs.getKeys().where((k) => k.startsWith(prefix))) {
    final remainder = key.substring(prefix.length), split = remainder.indexOf(':');
    if (split <= 0) continue;
    final profile = remainder.substring(0, split), content = remainder.substring(split + 1);
    List<EpisodeSourceBinding> bindings;
    try {
      bindings = EpisodeBindingStore(store.prefs, profile: profile).load(content);
    } on StateError {
      // An unrelated unreadable binding is not evidence for joining this work.
      continue;
    }
    if (!bindings.any((b) => b.confirmed && b.accountScope == account &&
        b.contentKey == content && b.kind == incoming.contentType)) continue;
    final recorded = watch.serialProgram(profile, content)?.item;
    final known = ids(content, recorded?.providerIds ?? {});
    const providers = ['tmdb', 'douban'];
    final conflict = providers.any((p) => (wanted[p] ?? '').isNotEmpty &&
        (known[p] ?? '').isNotEmpty && wanted[p] != known[p]);
    final match = providers.any((p) => (wanted[p] ?? '').isNotEmpty && wanted[p] == known[p]);
    if (!conflict && (content == incoming.key || match)) result.add((profile, content));
  }
  return result;
}

/// Resolve an entry point to an existing confirmed TV binding without moving
/// data. Metadata IDs must agree; titles, years and filenames never join shows.
ContentItem resolveBoundSerialContent(ContentItem incoming,
    EpisodeBindingStore store, MovieWatchStateStore watch) {
  if(incoming.contentType!='tv') return incoming;
  // An exact confirmed local binding is authoritative for a generic TV entry.
  // Never infer variety from a title or merge different work IDs.
  final direct=store.load(incoming.key).where((b)=>b.confirmed).toList();
  if(direct.any((b)=>b.kind=='variety')&&!direct.any((b)=>b.kind=='tv'))
    return ContentItem.fromJson({...incoming.toJson(),'type':'variety','isTv':true});

  final prefix='serial.bindings.v1:${store.profile}:';
  final matches=<String,ContentItem>{};
  try {
    for(final key in store.prefs.getKeys().where((k)=>k.startsWith(prefix))) {
      final contentKey=key.substring(prefix.length);
      // This runs in a card build: decide by cheap identity checks first and
      // parse a binding record only when it could actually match.
      if(contentKey==incoming.key) {
        // A directly bound entry keeps its own identity. Conflicting existing
        // bindings require explicit consolidation, never an automatic data merge.
        if(store.load(contentKey).any((b)=>b.kind=='tv' && b.confirmed)) return incoming;
        continue;
      }
      final recorded=watch.serialProgram(store.profile,contentKey)?.item;
      final ids=<String,String>{
        if(contentKey.startsWith('tmdb:tv:')) 'tmdb':contentKey.substring(8),
        if(contentKey.startsWith('douban:')) 'douban':contentKey.substring(7),
        ...?recorded?.providerIds,
      };
      const providers=['tmdb','douban'];
      final conflict=providers.any((p)=>(incoming.providerIds[p] ?? '').isNotEmpty &&
          (ids[p] ?? '').isNotEmpty && incoming.providerIds[p]!=ids[p]);
      final shared=providers.any((p)=>(incoming.providerIds[p] ?? '').isNotEmpty &&
          incoming.providerIds[p]==ids[p]);
      if(conflict || !shared) continue;
      if(!store.load(contentKey).any((b)=>b.kind=='tv' && b.confirmed)) continue;
      matches[contentKey]=ContentItem.fromJson({...incoming.toJson(),
        'contentId':contentKey,'providerIds':{...ids,...incoming.providerIds}});
    }
  } catch(_) {
    // Unreadable state must not create or overwrite a replacement binding.
    return incoming;
  }
  return matches.length==1 ? matches.values.single : incoming;
}
