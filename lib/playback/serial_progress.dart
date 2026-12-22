import 'dart:convert';
import '../models/content_item.dart';
import 'episode_binding.dart';
import 'manual_episode_assignment.dart';
import 'episodic_parser.dart';
import 'resource.dart';

/// Captured playback intent, independent of URL, session and display localKey.
class SerialProgressContext {
  final String profile, contentKey, kind;
  final List<Object?> slot;
  final bool logical;
  /// Display snapshot only; excluded from the stable progress key.
  final ContentItem item;
  final String? bindingIdentity;
  const SerialProgressContext._(
      this.profile, this.contentKey, this.kind, this.slot, this.logical, this.item, {this.bindingIdentity});
  String get key => jsonEncode([profile, contentKey, kind, slot]);
  /// Identity-only extension. The caller must supply scoped, local evidence.
  /// Existing logical identities are never replaced and the key format is unchanged.
  SerialProgressContext associateEpisode({required String expectedLocalKey,
      required int season, required int episode}) {
    if (logical || kind != 'tv' || key != expectedLocalKey ||
        bindingIdentity == null || slot.length != 6 || slot.first != 'local' ||
        season < 1 || season > 99 || episode < 1 || episode > 999) return this;
    return SerialProgressContext._(profile,contentKey,kind,
        ['episode',season,episode,null,null],true,item,bindingIdentity:bindingIdentity);
  }
  /// The logical episode a smart-prepared series plays, whichever copy (the
  /// share before its save, the saved file after) is on screen.
  factory SerialProgressContext.smartEpisode(
      {required String profile, required ContentItem content,
      required int season, required int episode}) =>
    SerialProgressContext._(profile, content.key, 'tv',
        ['episode', season, episode, null, null], true, content);
  factory SerialProgressContext.forFile(
      {required String profile,
      required ContentItem content,
      required ShareFile file,
      EpisodeSourceBinding? binding,
      EpisodeUnit? unit,
      ManualEpisodeAssignment? assignment}) {
    final kind = content.contentType == 'variety' ? 'variety' : 'tv';
    final confirmed = binding?.confirmed == true &&
        binding?.contentKey == content.key &&
        binding?.kind == kind;
    EpisodeLocator? locator;
    final manual = assignment != null &&
        assignment.contentKey == content.key &&
        assignment.kind == kind &&
        assignment.file.identity.id == file.identity.id;
    if (manual) {
      locator = EpisodeLocator(
          confidence: EpisodeConfidence.high,
          scheme: kind == 'tv' ? 'episode' : 'issue',
          season: assignment.season,
          episodes: kind == 'tv' ? [assignment.episode] : const [],
          issue: kind == 'variety' ? '${assignment.episode}' : null);
    } else if (confirmed &&
        unit != null &&
        unit.resources.any((r) => r.file.identity.id == file.identity.id)) {
      locator = unit.locator;
    }
    List<Object?>? slot;
    if (locator != null && locator.structured) {
      if (locator.episodes.length == 1 && (locator.season != null || manual)) {
        slot = [
          'episode',
          locator.season,
          locator.episodes.single,
          locator.part,
          locator.variant
        ];
      } else if (kind == 'variety' &&
          locator.episodes.isEmpty &&
          locator.scheme == 'date' &&
          locator.date != null) {
        slot = [
          'date',
          locator.season,
          locator.date,
          locator.part,
          locator.variant
        ];
      } else if (kind == 'variety' &&
          locator.episodes.isEmpty &&
          locator.scheme == 'issue' &&
          locator.issue != null) {
        slot = [
          'issue',
          locator.season,
          locator.issue,
          locator.part,
          locator.variant
        ];
      }
    }
    // Raw or multi-episode files resume only the same stable resource version.
    return SerialProgressContext._(
        profile,
        content.key,
        kind,
        slot ??
            [
              'local',
              binding?.identity,
              file.identity.id,
              file.parentId,
              file.size,
              file.modified?.toIso8601String()
            ],
        slot != null, content, bindingIdentity:confirmed ? binding!.identity : null);
  }
}

/// A different cut has no exact timestamp correspondence: map only nearby durations, then leave an end margin.
int mapSerialResume(int resumeMs,int oldDurationMs,int newDurationMs,{required bool changedMedia}) {
 if(!changedMedia||newDurationMs<=0)return resumeMs;
 var mapped=resumeMs;
 if(oldDurationMs>0&&(newDurationMs-oldDurationMs).abs()<=120000&&newDurationMs/oldDurationMs>=.9&&newDurationMs/oldDurationMs<=1.1)
  mapped=(resumeMs*newDurationMs/oldDurationMs).round();
 return mapped.clamp(0,(newDurationMs-30000).clamp(0,newDurationMs));
}
