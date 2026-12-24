import 'movie_watch_state.dart';

/// An episode that was played to its end, or left near it for the next one.
class PlaybackEnd {
  /// The viewer asked for the next episode in the player.
  final bool nextAsked;
  const PlaybackEnd({this.nextAsked = false});

  /// Null when the player reports an end that is not near the end of the
  /// file: a broken file must not start the next episode.
  static PlaybackEnd? of(Map<String, dynamic> result) {
    if (result['next'] == true) return const PlaybackEnd(nextAsked: true);
    final position = result['position'], duration = result['duration'];
    if (position is! num || duration is! num || duration <= 0) return null;
    return watchedThrough(position.toInt().clamp(0, duration.toInt()), duration.toInt())
        ? const PlaybackEnd()
        : null;
  }
}
