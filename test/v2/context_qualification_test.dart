import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/resource.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Android identity/main qualifier preserves saved Phase8 decisions',() async {
    await ContextQualifier.load();
    final rows=jsonDecode(File('test/v2/fixtures/phase8_qualification.json').readAsStringSync()) as List;
    final mismatches=<String>[];
    for(var ri=0;ri<rows.length;ri++) {
      final row=rows[ri] as Map, target=row['target'] as Map;
      final movie=ContentItem(id:'test:$ri',isTv:false,title:target['title'],originalTitle:target['original']??'',
        overview:'',date:'${target['year']}');
      final share=ShareCandidate(shareId:'test',name:row['source']);
      final files=<ShareFile>[for(final f in row['files'] as List)
        ShareFile(share:share,id:'${(row['files'] as List).indexOf(f)}',parentId:'0',name:f['file_name']??'',
          size:(f['size'] as num? ??0).toInt(),duration:(f['duration'] as num? ??0).toDouble(),
          path:f['path'],directory:f['dir']==true)];
      for(var fi=0;fi<files.length;fi++) {
        final q=ContextQualifier.qualify(movie,files[fi],files), expected=row['expected'][fi];
        // Phase9 added an explicit unofficial-version veto outside Phase8's
        // function; the Android integrated qualifier includes that same veto.
        if(ContextQualifier.version.hasMatch('${row['source']} ${files[fi].path}')&&!RegExp(r'公映|\btheatrical\b',caseSensitive:false).hasMatch(files[fi].path.split('/').reversed.take(2).join('/'))) {
          expect(q.confidence,'REJECT');continue;
        }
        // V2.41 explicit foreign-title evidence is a stricter exclusion,
        // never a permission to promote a historical negative.
        if(ContextQualifier.foreignTitleConflict(movie,files[fi])){expect(q.confirmed,false);expect(expected['confidence']!='CONFIRMED',true,reason:'lost previous confirmed identity $ri/$fi');continue;}
        if(q.identity!=expected['identity']||q.main!=expected['main']||q.confidence!=expected['confidence'])
          mismatches.add('$ri/$fi ${files[fi].name}: ${q.identity}/${q.main}/${q.confidence} vs $expected');
      }
    }
    expect(mismatches,isEmpty,reason:mismatches.take(20).join('\n'));
  });
}
