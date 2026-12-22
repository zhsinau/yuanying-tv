import '../models/content_item.dart';
import '../providers/personalization.dart' show logicalKey;

/// Dedupe only exact title/year/type and compatible provider identities.
/// Keep the preferred source's complete record; merge confirmed IDs only.
List<ContentItem> primarySourceItems(Iterable<ContentItem> candidates) {
  final result = <String, ContentItem>{};
  for (final item in candidates) {
    final key = logicalKey(item), old = result[key];
    if (old == null) {
      result[key] = item;
      continue;
    }
    final conflict = item.providerIds.entries.any((e) =>
        old.providerIds[e.key] != null && old.providerIds[e.key] != e.value);
    if (conflict) {
      result[item.key] = item;
      continue;
    }
    final language = item.popularity['originalLanguage'] ??
        old.popularity['originalLanguage'];
    final chinese = language != null && language.isNotEmpty
        ? ['zh', 'cmn', 'yue'].contains(language)
        : [...old.countries, ...item.countries]
            .any((c) => ['中国大陆', '中国香港', '中国台湾', 'CN', 'HK', 'TW'].contains(c));
    final provider =
        item.contentType == 'variety' || chinese ? 'douban' : 'tmdb';
    final primary = item.originProvider == provider ? item : old;
    result[key] = ContentItem.fromJson({
      ...primary.toJson(),
      'providerIds': {...old.providerIds, ...item.providerIds}
    });
  }
  return result.values.toList();
}
