import 'dart:convert';
import 'resource.dart';

/// Directory admission is deliberately distinct from a per-file video proof.
bool directoryMp3Candidate(ShareFile file,Set<String> eligible)=>
  eligible.contains(directoryMp3CandidateKey(file)) && directoryMp3Shape(file);
String directoryMp3CandidateKey(ShareFile file)=>jsonEncode([file.identity.id,file.share.checkKey,file.parentId]);
bool directoryMp3Shape(ShareFile file)=>!file.directory && !file.accountOwned &&
  file.id.isNotEmpty && file.share.shareId.isNotEmpty && file.parentId.isNotEmpty &&
  file.size>0 && file.name.toLowerCase().endsWith('.mp3');

/// Transient matching receipt observation; never a progress/proof authority.
class ConfirmedSerialPlayback {
  final String contextKey,resourceId;
  const ConfirmedSerialPlayback(this.contextKey,this.resourceId);
}
