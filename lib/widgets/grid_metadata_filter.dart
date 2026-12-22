import '../models/content_item.dart';

/// View-only filtering of the current category; never expands a provider scope.
Set<String> gridFilterFields(List<ContentItem> items) => {
      if (items.any((i) => int.tryParse(i.year) != null)) 'era',
      if (items.any((i) => i.genres.isNotEmpty)) 'genre',
      if (items.any((i) => i.countries.isNotEmpty)) 'region',
      if (items.any((i) => i.nativeRating != null)) 'score',
    };
List<ContentItem> filterGridItems(
    List<ContentItem> items, Map<String, String> filters) {
  return items.where((item) {
    final era = filters['era'] ?? '',
        genre = filters['genre'] ?? '',
        region = filters['region'] ?? '';
    final score = double.tryParse(filters['score'] ?? '') ?? 0;
    final year = int.tryParse(item.year),
        decade = int.tryParse(era.replaceAll('年代', ''));
    if (era.isNotEmpty &&
        (year == null ||
            decade == null ||
            year < decade ||
            year >= decade + 10)) return false;
    if (genre.isNotEmpty && !item.genres.contains(genre)) return false;
    if (region.isNotEmpty && !item.countries.contains(region)) return false;
    if (score > 0 &&
        (item.nativeRating == null || item.nativeRating!.value < score))
      return false;
    return true;
  }).toList(); // Original order and identity are preserved.
}
