/// Brisbane observes UTC+10 throughout the year. Host timezone is irrelevant.
String brisbaneDay(DateTime instant) {
  final local = instant.toUtc().add(const Duration(hours: 10));
  return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}

/// Home follows the device calendar, including its configured timezone/DST.
String localDay(DateTime instant) {
  final d=instant.toLocal();
  return '${d.year}-${d.month.toString().padLeft(2,'0')}-${d.day.toString().padLeft(2,'0')}';
}