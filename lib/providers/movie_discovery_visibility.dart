import '../models/content_item.dart';

/// Presentation-only policy. Identity/cache and Resolver aliases stay intact.
bool usableChineseMovieTitle(String value) =>
    RegExp(r'[\u4e00-\u9fff]').hasMatch(value) &&
    !RegExp(r'[\u3040-\u30ff\uac00-\ud7af]').hasMatch(value);
List<ContentItem> primaryMovieDiscoveryItems(Iterable<ContentItem> items) {
  final result = <ContentItem>[];
  for (final item in items) {
    if (item.contentType != 'movie' || item.originProvider != 'tmdb') {
      result.add(item);
      continue;
    }
    final names = [item.title, ...item.trustedAliases];
    final chinese = names.where(usableChineseMovieTitle).firstOrNull;
    if (chinese == null) continue;
    result.add(chinese == item.title
        ? item
        : ContentItem.fromJson({
            ...item.toJson(),
            'title': chinese,
            'trustedAliases': {...item.trustedAliases, item.title}.toList()
          }));
  }
  return result;
}
