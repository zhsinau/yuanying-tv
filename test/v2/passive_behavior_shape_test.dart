import 'dart:io';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
class AwaitShape extends RecursiveAstVisitor<void>{
 final operations=<String>[];
 @override void visitAwaitExpression(AwaitExpression n){
  final e=n.expression;
  operations.add(e is MethodInvocation?'${e.target?.toSource()??''}.${e.methodName.name}':
    e is ParenthesizedExpression?'PAREN_ASSIGN':e.toSource());
  super.visitAwaitExpression(n);
 }
}
class ForShape extends RecursiveAstVisitor<void>{
 final loops=<String>[];
 @override void visitForStatement(ForStatement n){loops.add(n.toSource());super.visitForStatement(n);}
}
void main(){test('existing control methods retain count and order of await operation sites',(){
 final a=parseString(content:File('../../maintenance_8222/source/lib/playback/local_range_proxy.dart').readAsStringSync()).unit;
 final b=parseString(content:File('lib/playback/local_range_proxy.dart').readAsStringSync()).unit;
 ClassDeclaration type(CompilationUnit u)=>u.declarations.whereType<ClassDeclaration>().singleWhere((c)=>c.name.lexeme=='PlaybackSession');
 for(final name in ['_download','_block','serve','_serve','_close']){
  MethodDeclaration method(CompilationUnit u)=>type(u).members.whereType<MethodDeclaration>().singleWhere((m)=>m.name.lexeme==name);
  final av=AwaitShape(),bv=AwaitShape();method(a).accept(av);method(b).accept(bv);
  expect(bv.operations,av.operations,reason:'control await sites in $name');
 }
 expect(File('lib/playback/network_client.dart').readAsBytesSync(),File('../../maintenance_8222/source/lib/playback/network_client.dart').readAsBytesSync());
 expect(File('lib/playback/playback_budget.dart').readAsBytesSync(),File('../../maintenance_8222/source/lib/playback/playback_budget.dart').readAsBytesSync());
 final newLoops=ForShape();
 type(b).members.whereType<MethodDeclaration>().singleWhere((m)=>m.name.lexeme=='prefetchFrom').accept(newLoops);
 // Rollback's original for loop, including its batch wait, is retained intact.
 // Old source predates observer statements, so compare with reviewed 8225.
 final baseline=parseString(content:File('test/fixtures/local_range_proxy_8225.txt').readAsStringSync()).unit;
 final reviewed=ForShape();type(baseline).members.whereType<MethodDeclaration>().singleWhere((m)=>m.name.lexeme=='prefetchFrom').accept(reviewed);
 expect(newLoops.loops.first,reviewed.loops.first);
 for(final name in ['_download','_block','_evict','seek','_close']){
  String method(CompilationUnit u)=>type(u).members.whereType<MethodDeclaration>().singleWhere((m)=>m.name.lexeme==name).toSource();
  expect(method(b),method(baseline),reason:'unchanged protected implementation $name');
 }
});}
