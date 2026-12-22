import '../models/content_item.dart';
import 'context_qualification.dart';
class SearchIdentity {
 static List<String> queries(ContentItem movie){
  final seen=<String>{};final result=<String>[];
  void add(String value){value=value.trim();if(value.isNotEmpty&&seen.add(ContextQualifier.norm(value)))result.add(value);}
  add(movie.title);
  for(final title in movie.trustedAliases.where((t)=>RegExp(r'[\u4e00-\u9fff]').hasMatch(t)).take(6)){add(title);if(result.length>=3)break;}
  add(movie.originalTitle);
  for(final title in movie.trustedAliases.where((t)=>RegExp('[a-zA-Z]').hasMatch(t)).take(2)){add(title);if(result.length>=5)break;}
  return result.take(5).toList();
 }
}
