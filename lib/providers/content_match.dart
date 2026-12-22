import '../models/content_item.dart';

Map? highConfidenceTmdbMatch(ContentItem item, Iterable<Map> candidates) {
  if (!RegExp(r'^\d{4}$').hasMatch(item.year) || item.title.isEmpty)
    return null;
  String normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[\s\p{P}]+', unicode: true), '');
  final type = item.isTv ? 'tv' : 'movie';
  final matches = candidates.where((entry) {
    if (entry['media_type'] != null && entry['media_type'] != type)
      return false;
    final date =
        '${entry[item.isTv ? 'first_air_date' : 'release_date'] ?? ''}';
    final names = [
      entry[item.isTv ? 'name' : 'title'],
      entry[item.isTv ? 'original_name' : 'original_title']
    ].whereType<String>();
    return date.startsWith('${item.year}-') &&
        names.any((name) =>
            normalize(name) == normalize(item.title) ||
            (item.originalTitle.isNotEmpty &&
                normalize(name) == normalize(item.originalTitle)));
  }).toList();
  return matches.length == 1 ? matches.single : null;
}
