import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../providers/daily_refresh_policy.dart';

class SerialRefreshPolicy {
  final SharedPreferences prefs;
  final String profile, content, binding;
  final DateTime Function() clock;
  SerialRefreshPolicy(this.prefs,this.profile,this.content,this.binding,{DateTime Function()? clock}):clock=clock??DateTime.now;
  String get key=>'serial-refresh-v1:${jsonEncode([profile,content,binding])}';
  Map<String,dynamic> get data {
    final raw=prefs.getString(key);
    if(raw==null) return {};
    return Map<String,dynamic>.from(jsonDecode(raw));
  }
  String get mode=>data['mode'] as String? ?? 'auto';
  bool get due {
    final d=data,today=brisbaneDay(clock());
    if(mode!='auto' || d['successDay']==today) return false;
    if(d['attemptDay']!=today) return true;
    final retry=DateTime.tryParse(d['retryAt'] as String? ?? '');
    return (d['failures'] as int? ?? 0)<3 && (retry==null || !clock().toUtc().isBefore(retry));
  }
  Future<void> _save(Map<String,dynamic> value) async {
    if(!await prefs.setString(key,jsonEncode(value))) {await prefs.reload();throw StateError('Refresh state save failed');}
  }
  Future<void> setMode(String mode) {
    if(!['auto','paused','finished'].contains(mode)) throw ArgumentError.value(mode);
    return _save({...data,'mode':mode});
  }
  Future<void> result(bool complete) {
    final d=data,today=brisbaneDay(clock());
    final failures=(d['attemptDay']==today ? (d['failures'] as int? ?? 0):0)+1;
    return _save({...d,'attemptDay':today,'failures':complete?0:failures,
      if(complete) 'successDay':today,
      'retryAt':clock().toUtc().add(Duration(seconds:15*(1<<(failures.clamp(1,6)-1)))).toIso8601String()});
  }
}
