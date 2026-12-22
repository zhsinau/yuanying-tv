import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'package:sqlite3/open.dart';
import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'support/fake_sites.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
  }
  final sqlite=Platform.environment['LTV_TEST_SQLITE_DLL'];
  if(Platform.isWindows && sqlite!=null){
    open.overrideFor(OperatingSystem.windows,()=>DynamicLibrary.open(sqlite));
  }
  registerFakeSites();
  FrozenMovieSources.panSou.configure([Uri.parse('http://pansou.example:8888')]);
  await testMain();
}
