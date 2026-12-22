import '../models/content_item.dart';

/// Release labels and container suffixes are different concepts.
class ReleaseSemantics {
  static bool capture(String text) {
    final withoutContainer =
        text.replaceAll(RegExp(r'\.ts(?=$|[\r\n/])', caseSensitive: false), '');
    return RegExp(
      r'枪版|抢先版|(?<![a-z0-9])(?:hdts|hdtc|hdcam|camrip|cam|tc|ts|telesync|telecine)(?![a-z0-9])',
      caseSensitive: false,
    ).hasMatch(withoutContainer);
  }

  static bool otherMedia(ContentItem target, String text) {
    var context = text;
    for (final title in [
      target.title,
      target.originalTitle,
      ...target.trustedAliases
    ].where((s) => s.isNotEmpty).toList()
      ..sort((a, b) => b.length.compareTo(a.length))) {
      context = context.replaceAll(
          RegExp(RegExp.escape(title), caseSensitive: false), '');
    }
    context = context.replaceAll(RegExp(r'根据[^\n]{0,30}小说改编|小说改编'), '');
    if (context.contains('赛车') &&
        !RegExp(r'电影|web[ ._-]*dl|bluray|1080p|2160p', caseSensitive: false)
            .hasMatch(context)) return true;
    return RegExp(
      r'有声小说|电子书|小说全集|小说资源|漫画全集|漫画资源|漫画版|壁纸|写真集|教程|软件|虚拟机|短剧|(?<![a-z])(?:epub|pdf|flac)(?![a-z])',
      caseSensitive: false,
    ).hasMatch(context);
  }

  static bool episode(String text) =>
      RegExp(r'(?<![a-z0-9])S\d{1,2}[ ._-]*E\d{1,3}(?![a-z0-9])|(?<![a-z0-9])Season[ ._-]*\d+[ ._-]*Episode[ ._-]*\d+(?![a-z0-9])|第\s*[0-9一二三四五六七八九十]+\s*集|\d+集全', caseSensitive: false)
          .hasMatch(text);
  static bool collection(String text) =>
      RegExp(r'合集|全集|三部曲|四部曲|collection|trilogy', caseSensitive: false)
          .hasMatch(text);
}
