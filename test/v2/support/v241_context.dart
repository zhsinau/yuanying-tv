import 'dart:convert';
import 'dart:math';
import 'package:flutter/services.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/resource.dart';

/// Android port of the frozen Phase8 context qualifier. Identity, main feature
/// and quality are separate; quality never repairs missing identity evidence.
import 'package:flauncher/playback/context_qualification.dart' show Qualification;

class V241Qualifier {
  static const confirmedIdentity=90, probableIdentity=70;
  static bool foreignTitleConflict(ContentItem target,ShareFile f) {
    if(titles(target).any((t)=>titleMatch(t,f.name))||phonetic(target.title,f.name)!=null)return false;
    final stem=f.name.replaceFirst(RegExp(r"\.[^.]+$"), "").replaceFirst(RegExp(r"-[A-Za-z0-9]+$"), "");
    final terms=RegExp(r"[a-z]{3,}",caseSensitive:false).allMatches(stem).map((m)=>m[0]!.toLowerCase()).where((t)=>!["web","remux","bluray","blu","ray","hdr","uhd","hevc","atmos","truehd","dolby","vision","dovi","audio","imax","extended","proper","repack","internal","hifi","fps","dts","ddp","sdr","chs","eng","hdr","hfr","aac","ma","webdl","avc","itunes","hkg","audios","vostfr","hdtv","aud","bit","hd","dl"].contains(t)).toList();
    return terms.length>=2 && !terms.every((t)=>_pinyin.values.contains(t));
  }
  static Map<String, dynamic> _pinyin = {};
  static Map<String,dynamic> _phrases = {};
  static Future<void>? _loading;
  static bool _ready=false;
  static Future<void> load() => _ready ? Future<void>.value() : _loading ??= () async {
    _pinyin = jsonDecode(await rootBundle.loadString('assets/resolver_pinyin.json'));
    _phrases = jsonDecode(await rootBundle.loadString('assets/resolver_pinyin_phrases.json'));
    _ready=true;
  }();
  static String clean(String s) => s.replaceAll(RegExp('<[^>]*>'), '')
      .replaceAll('&amp;', '&').replaceAll('&nbsp;', ' ');
  static String norm(String s) => clean(s).toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');
  static bool titleMatch(String title, String text) {
    final needle = norm(title), hay = norm(text);
    if (needle.isEmpty) return false;
    for (final m in RegExp(RegExp.escape(needle)).allMatches(hay)) {
      if (needle.length <= 3 && RegExp(r'^[\u4e00-\u9fff]+$').hasMatch(needle)
          && m.end < hay.length && RegExp(r'[\u4e00-\u9fff]').hasMatch(hay[m.end])) continue;
      return true;
    }
    return false;
  }
  static Set<int> years(String s) => RegExp(r'(?<!\d)(?:19|20)\d{2}(?!\d)')
      .allMatches(s).map((m) => int.parse(m[0]!)).toSet();
  static List<String> titles(ContentItem m) {
    final base = m.title.split(RegExp('[:：]')).first;
    return [m.title, m.originalTitle, ...m.trustedAliases, if (base != m.title && base.length >= 2) base]
        .where((v) => v.isNotEmpty).toList();
  }
  static List<String> _syllables(String s) {
    final text=clean(s).toLowerCase(), result=<String>[];
    for(var i=0;i<text.length;) {
      var matched=false;
      for(var length=min(16,text.length-i);length>=2;length--) {
        final phrase=_phrases[text.substring(i,i+length)];
        if(phrase is List){result.addAll(phrase.cast<String>());i+=length;matched=true;break;}
      }
      if(!matched){result.add((_pinyin[text[i]]??text[i]).toString());i++;}
    }
    return result;
  }
  static String? phonetic(String title, String text) {
    if (!RegExp(r'[\u4e00-\u9fff]').hasMatch(title)) return null;
    final syllables = _syllables(title);
    final pattern = syllables.map((s) => s.length > 1 && RegExp('[a-z]').hasMatch(s)
        ? '(?:${RegExp.escape(s)}|${RegExp.escape(s[0])})' : RegExp.escape(s)).join();
    final found = RegExp(pattern).allMatches(norm(_syllables(text).join())).toList();
    if (found.isEmpty) return null;
    if (found.any((m) => m[0] == norm(syllables.join()))) return 'FULL';
    return found.any((m) => m[0]!.length > syllables.length) ? 'MIXED' : 'INITIALS';
  }
  static Set<int> series(String s) {
    const map = {'一':1,'二':2,'三':3,'四':4,'五':5,'六':6,'七':7,'八':8,'九':9,'十':10,
      'i':1,'ii':2,'iii':3,'iv':4,'one':1,'two':2,'three':3};
    final rx = RegExp(r'第\s*([一二三四五六七八九十123456789])\s*部|\bpart[ ._-]*(one|two|three|iv|iii|ii|i|[1-9])\b|\b[A-Za-z]+[ ._-]+(iii|ii|iv|i)(?=[ .:：_-]|$)', caseSensitive:false);
    return {for (final m in rx.allMatches(s)) for (var i=1;i<=3;i++)
      if (m[i]!=null) map[m[i]!.toLowerCase()] ?? int.tryParse(m[i]!) ?? 0};
  }
  static bool descriptive(String name) {
    var stem = name.replaceFirst(RegExp(r'\.[^.]+$'), '').replaceFirst(RegExp(r'-[A-Za-z0-9]+$'), '');
    stem = stem.replaceAll(RegExp(r'公映|theatrical|\d+分钟',caseSensitive:false),'');
    stem = stem.replaceAll(RegExp('国语|日语|英语|粤语|国英|中英|中字|内嵌|内封|简中|繁中|字幕|双语|双字|硬字幕|高码率|原盘|蓝光'), '');
    stem = stem.replaceAll(RegExp(r'\b(?:\d+[a-z]*|web|dl|bluray|blu|ray|uhd|remux|hdr\d*|dv|dovi|dolby|vision|truehd|atmos|dts|hd|ma|avc|hevc|aac|ddp|dd|hkg|itunes|imax|audio\w*|x\d+|h\d+|bit|sdr|fps|hq|chs|eng)\b',caseSensitive:false),' ');
    return RegExp(r'[A-Za-z]{4,}|[\u4e00-\u9fff]{2,}').hasMatch(stem);
  }
  static final extras=RegExp(r'trailer|sample|interview|making[ ._-]*of|behind[ ._-]*the[ ._-]*scenes|featurette|deleted[ ._-]*scene|预告|花絮|幕后|采访|纪录片|解说|短剧|教程',caseSensitive:false);
  static final badSource=RegExp(r'短剧|有声|小说|漫画|壁纸|写真|教程|游戏|软件|赛车|音乐|FLAC|虚拟机',caseSensitive:false);
  static final badCapture=RegExp(r'枪版|抢先|\b(?:cam|hdcam|tc|telesync|telecine)\b|(?<![a-z])ts(?=[ ._-])',caseSensitive:false);
  static final version=RegExp(r'fan[ ._-]*edit|非官方|拼接|白星',caseSensitive:false);
  static Qualification qualify(ContentItem target, ShareFile f, List<ShareFile> siblings,{Iterable<double> corroboratingDurations=const []}) {
    final name=clean(f.name), path=clean(f.path), ancestors=path.split('/').where((p)=>p.isNotEmpty).toList();
    if (ancestors.isNotEmpty) ancestors.removeLast();
    final local=[name,...ancestors.reversed].join('\n'), variants=titles(target), source=clean(f.share.name);
    final year=int.tryParse(target.year)??0, reasons=<String>[];
    Set<int> nearest(Set<int> Function(String) get) {
      final first=get(name); if(first.isNotEmpty) return first;
      for(final p in ancestors.reversed) {final v=get(p); if(v.isNotEmpty) return v;} return {};
    }
    final localYears=nearest(years), childSeries=nearest(series), targetSeries=series('${target.title} ${target.originalTitle}');
    final conflict=(localYears.isNotEmpty&&!localYears.contains(year)) ||
        (targetSeries.isNotEmpty&&childSeries.isNotEmpty&&targetSeries.intersection(childSeries).isEmpty);
    final exact=variants.any((v)=>titleMatch(v,name));
    final parentExact=ancestors.any((p)=>variants.any((v)=>titleMatch(v,p)));
    var identity=0;
    if(exact) {identity=85;reasons.add('FILE_EXACT_TITLE');}
    else if(parentExact) {identity=70;reasons.add('ANCESTOR_EXACT_TITLE');}
    else {
      final matches=variants.map((v)=>(v,phonetic(v,local))).toList();
      final full=matches.where((v)=>v.$2=='FULL');
      if(full.isNotEmpty) identity=full.map((v)=>v.$1.length).reduce(max)>=4?65:55;
      else if(matches.any((v)=>v.$2=='MIXED')) identity=55;
      else if(matches.any((v)=>v.$2=='INITIALS')) identity=40;
    }
    if(identity>0&&variants.any((v)=>titleMatch(v,source))) identity+=20;
    if(localYears.contains(year)) identity+=15;
    else if(identity>0&&years(source).contains(year)) identity+=5;
    identity=min(identity,100);
    if(parentExact&&!exact&&phonetic(target.title,name)==null&&descriptive(name)) {identity=min(identity,80);reasons.add('DESCRIPTIVE_CHILD_IDENTITY_UNRESOLVED');}
    if(conflict||foreignTitleConflict(target,f)||badSource.hasMatch(source)) {identity=0;reasons.add('CHILD_YEAR_OR_SEQUEL_CONFLICT');}
    final near=path.split('/').where((p)=>p.isNotEmpty).toList().reversed.take(2).join('/');
    final theatrical=RegExp(r'公映|\btheatrical\b',caseSensitive:false).hasMatch(near);
    final versionConflict=version.hasMatch('$source $path')&&!(theatrical&&!version.hasMatch('$source $near'));
    final negative=extras.hasMatch(local)||RegExp(r'\bS\d{1,2}E\d{1,3}\b|第\s*\d+\s*集|\d+集全',caseSensitive:false).hasMatch(local)||badCapture.hasMatch(local)||versionConflict;
    var main=0;
    if(f.isVideo) {
      main=20+(f.duration>=3600?50:f.duration>=1800?20:0)+(f.size>=1000000000?15:0);
      final sizes=siblings.where((v)=>v.isVideo).map((v)=>v.size).toList();
      if(sizes.isNotEmpty&&f.size>=sizes.reduce(max)*.85) main+=15;
    }
    if(negative) {main=0;reasons.add('EXTRA_EPISODE_OR_UNOFFICIAL');}
    final referenceDurations=[...corroboratingDurations,if(target.runtimeMinutes!=null)target.runtimeMinutes!*60.0];
    final runtimeConsistent=referenceDurations.any((d)=>d>=3600&&(f.duration-d).abs()<=min(90,d*.015));
    final mixedLocal=variants.any((v)=>phonetic(v,local)=='MIXED');
    if(!conflict&&!foreignTitleConflict(target,f)&&!negative&&main>=85&&identity>=probableIdentity&&mixedLocal&&!RegExp('合集|全集|三部曲').hasMatch(local)&&runtimeConsistent&&variants.any((v)=>titleMatch(v,source))) {
      identity=max(identity,confirmedIdentity);reasons.add('MIXED_TITLE_SOURCE_RUNTIME_FUSION');
    }
    final confidence=conflict||foreignTitleConflict(target,f)||negative||!f.isVideo?'REJECT':identity>=confirmedIdentity&&main>=85?'CONFIRMED':identity>=probableIdentity&&main>=70?'PROBABLE':'AMBIGUOUS';
    bool has(String pattern,String text)=>RegExp(pattern,caseSensitive:false).hasMatch(text);
    int? res=has('2160p|4k',name)?2160:has('1080[pi]',name)?1080:has('2160p|4k',path)?2160:has('1080[pi]',path)?1080:null;
    final low=RegExp(r'(720|480)[pi]',caseSensitive:false).firstMatch(name);if(low!=null) res=int.parse(low[1]!);
    final bitrate=f.duration>0?f.size*8/f.duration/1e6:null;
    // Product integration policy: actual bitrate corroborates quality; no
    // absolute 20/40/60GB gate. Frozen identity/main thresholds are unchanged.
    final tier=res==2160&&bitrate!=null&&bitrate>=12?(has(r'hdr|\bdv\b|dovi|dolby[ ._-]*vision|blu[ ._-]?ray|remux|web[ ._-]*dl',path)?'HQ-A':'HQ-B'):
      res==1080&&bitrate!=null&&bitrate>=8?'HQ-B':res==null||bitrate==null?'UNKNOWN':res<1080?'LOW':'HQ-C';
    final tags=RegExp(r'hdr10\+?|hdr|dovi|dolby[ ._-]*vision|\bdv\b|atmos|truehd|dts[ ._-]*hd|dts[ .:_-]*x|bluray|blu[ ._-]*ray|remux|web[ ._-]*dl|hevc|h[ ._-]?265|av1',caseSensitive:false)
        .allMatches(name).map((m)=>m[0]!.toUpperCase()).toSet().toList();
    return Qualification(identity,main,confidence,tier,{'HQ-A':100,'HQ-B':80,'HQ-C':30,'LOW':10,'UNKNOWN':0}[tier]!,res,bitrate,tags,reasons);
  }
}
