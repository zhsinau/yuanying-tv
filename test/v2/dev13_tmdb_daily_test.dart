import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/discovery_media.dart';
import 'package:flauncher/providers/discovery_service.dart';
import '../discovery_service_test.dart' show DailyMemoryDiscoveryStorage,FakeDiscoveryApi;

void main(){
 test('failed TMDB quality refresh does not mark success; concurrent refresh shares work; restart and manual force remain correct',()async{
  final disk=DailyMemoryDiscoveryStorage()..token='fixture';final api=FakeDiscoveryApi();
  final service=DiscoveryService(api:api,storage:disk);await service.initialize();
  api.fail=true;await service.prepareQualityCandidates();expect(disk.days[DiscoveryCategory.topRated],isNull);
  api.fail=false;final held=Completer<List<ContentItem>>();api.pending[DiscoveryCategory.topRated]=held;
  final before=api.calls.length;
  final first=service.prepareQualityCandidates(),second=service.prepareQualityCandidates();
  await Future<void>.delayed(Duration.zero);expect(api.calls.length,before+1);
  expect(disk.days[DiscoveryCategory.topRated],isNull);
  held.complete([const ContentItem(id:'fixture',title:'fixture',overview:'',date:'2026',isTv:false)]);
  await Future.wait([first,second]);expect(disk.days[DiscoveryCategory.topRated],isNotNull);
  final restoredApi=FakeDiscoveryApi(),restored=DiscoveryService(api:FakeDiscoveryApi(),storage:disk);
  await restored.initialize();await restored.prepareQualityCandidates();expect(restored.qualityCurrentToday,true);
  // A separate caller with the same persisted cache does not hit top-rated again.
  final restart=DiscoveryService(api:restoredApi,storage:disk);await restart.initialize();await restart.prepareQualityCandidates();
  expect(restoredApi.calls.where((v)=>v==DiscoveryCategory.topRated),isEmpty);
  await restart.prepareQualityCandidates(force:true);
  expect(restoredApi.calls.where((v)=>v==DiscoveryCategory.topRated).length,1);
  service.dispose();restored.dispose();restart.dispose();
 });
}
