import 'episodic_parser.dart';

/// Season named in a work title: "现在就出发 第四季", or Douban's trailing
/// number ("五十公里桃花坞6", "喜人奇妙夜3"). A trailing 1 is not a season, and
/// a year or a numeric title ("披荆斩棘2026", "1917") is not either.
final _cnSeason = RegExp(r'第([一二三四五六七八九十0-9]+)季');
final _tailSeason = RegExp(r'(?<=[^\d\s])\s*(\d{1,2})$');
final _wordSeason = RegExp(r'(?:Season\s*|(?<![A-Za-z])S)(\d{1,2})\s*$', caseSensitive: false);

int? titleSeasonNumber(String title) {
  final t = title.trim();
  final m = _cnSeason.firstMatch(t);
  if (m != null) return EpisodicParser.number(m[1]!);
  final w = _wordSeason.firstMatch(t);
  if (w != null) return int.tryParse(w[1]!);
  final d = _tailSeason.firstMatch(t);
  final v = d == null ? null : int.tryParse(d[1]!);
  return v == null || v < 2 ? null : v;
}

/// Only the "第N季" form, for movies, whose titles end in sequel numbers
/// ("流浪地球2") that are not seasons.
int? cnSeasonNumber(String title) {
  final m = _cnSeason.firstMatch(title);
  return m == null ? null : EpisodicParser.number(m[1]!);
}

/// Title without its season marker, or null when it has none.
String? seasonBaseTitle(String title, {bool trailingNumber = true}) {
  var base = title.replaceAll(
      RegExp(r'\s*(?:第[一二三四五六七八九十0-9]+季|Season\s*\d+|S\d{1,2})\s*$', caseSensitive: false), '');
  if (trailingNumber) base = base.replaceAll(RegExp(r'(?<=[^\d\s])\s*\d{1,2}$'), '');
  base = base.trim();
  return base.isEmpty || base == title.trim() ? null : base;
}
