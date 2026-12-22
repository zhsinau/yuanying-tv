import 'resource.dart';

enum FileOrder { smart, newest, oldest, size }

int? episodeNumber(String name) {
  final m =
      RegExp(r'(?:EP|E|第)\s*([0-9零一二三四五六七八九十百]+)(?:集|话)?', caseSensitive: false)
          .firstMatch(name);
  final plain = RegExp(r'^\s*(\d{1,3})(?:[. _-]|$)').firstMatch(name);
  final value = m?.group(1) ?? plain?.group(1);
  if (value == null) return null;
  final numeric = int.tryParse(value);
  if (numeric != null) return numeric;
  const digits = {
    '零': 0,
    '一': 1,
    '二': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9
  };
  if (value.contains('百')) return null;
  if (value.contains('十')) {
    final parts = value.split('十');
    return (parts.first.isEmpty ? 1 : digits[parts.first] ?? 0) * 10 +
        (parts.last.isEmpty ? 0 : digits[parts.last] ?? 0);
  }
  return digits[value];
}

int? filenameDate(String name) {
  final full = RegExp(r'(?<!\d)(20\d{2})[-._]?([01]\d)[-._]?([0-3]\d)(?!\d)')
      .firstMatch(name);
  final short =
      RegExp(r'(?<!\d)([01]\d)[-._]?([0-3]\d)(?!\d)').firstMatch(name);
  final month = int.tryParse(full?.group(2) ?? short?.group(1) ?? ''),
      day = int.tryParse(full?.group(3) ?? short?.group(2) ?? '');
  if (month == null ||
      day == null ||
      month < 1 ||
      month > 12 ||
      day < 1 ||
      day > DateTime(2024, month + 1, 0).day) return null;
  return (int.tryParse(full?.group(1) ?? '') ?? 2000) * 10000 +
      month * 100 +
      day;
}

int naturalCompare(String a, String b) {
  final aa = RegExp(r'\d+|\D+')
      .allMatches(a.toLowerCase())
      .map((m) => m.group(0)!)
      .toList();
  final bb = RegExp(r'\d+|\D+')
      .allMatches(b.toLowerCase())
      .map((m) => m.group(0)!)
      .toList();
  for (var i = 0; i < aa.length && i < bb.length; i++) {
    final an = int.tryParse(aa[i]), bn = int.tryParse(bb[i]);
    final comparison =
        an != null && bn != null ? an.compareTo(bn) : aa[i].compareTo(bb[i]);
    if (comparison != 0) return comparison;
  }
  return aa.length.compareTo(bb.length);
}

List<ShareFile> sortFiles(List<ShareFile> files, FileOrder order) {
  final result = List<ShareFile>.of(files)
    ..sort((a, b) {
      if (a.directory != b.directory) return a.directory ? -1 : 1;
      if (order == FileOrder.size) return b.size.compareTo(a.size);
      if (order == FileOrder.smart) {
        final ea = episodeNumber(a.name), eb = episodeNumber(b.name);
        if (ea != null && eb != null && ea != eb) return ea.compareTo(eb);
      }
      final da = filenameDate(a.name), db = filenameDate(b.name);
      if (da != null && db != null && da != db)
        return order == FileOrder.newest ? db.compareTo(da) : da.compareTo(db);
      if (order == FileOrder.newest || order == FileOrder.oldest) {
        final ma = a.modified?.millisecondsSinceEpoch ?? 0,
            mb = b.modified?.millisecondsSinceEpoch ?? 0;
        if (ma != mb)
          return order == FileOrder.newest
              ? mb.compareTo(ma)
              : ma.compareTo(mb);
      }
      return naturalCompare(a.name, b.name);
    });
  return result;
}
