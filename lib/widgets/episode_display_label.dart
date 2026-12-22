// Compiled once: this runs for every episode tile on every rebuild.
final _extension = RegExp(r'\.[a-zA-Z0-9]{1,5}$');
final _episodePatterns = <RegExp>[
  RegExp(r'(?:^|[^a-zA-Z0-9])s\d{1,2}[ ._-]*ep?[ ._-]*(\d{1,3})(?!\d)',
      caseSensitive: false),
  RegExp(r'(?:^|[^a-zA-Z0-9])episode[ ._-]*(\d{1,3})(?!\d)',
      caseSensitive: false),
  RegExp(r'(?:^|[^a-zA-Z0-9])ep?[ ._-]*(\d{1,3})(?!\d)',
      caseSensitive: false),
  RegExp(r'第\s*(\d{1,3})\s*集'),
  // A leading episode token must be separated from the remaining filename.
  // Never consume the first digits of 1080p, 2160p, a year, or an encoding.
  RegExp(r'^(0[1-9]|[1-9]\d)(?=[ ._-]+(?:[^\d]|4k|1080p|2160p))',
      caseSensitive: false),
  RegExp(r'^(\d{1,3})$'),
];

/// Presentation only. Never use this label as episode/season/file identity.
String tvEpisodeDisplayLabel(String filename, {List<int> episodes = const []}) {
  String number(int n) => n.toString().padLeft(2, '0');
  if (episodes.isNotEmpty) return episodes.map(number).join('–');
  final stem = filename.replaceFirst(_extension, '').trim();
  final patterns = _episodePatterns;
  for (final pattern in patterns) {
    final match = pattern.firstMatch(stem);
    if (match != null) {
      final number = int.parse(match.group(1)!);
      if (number > 0) return number.toString().padLeft(2, '0');
    }
  }
  return stem.isEmpty ? filename : stem;
}
