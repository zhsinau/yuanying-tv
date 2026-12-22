import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/playback/pansou_servers.dart';

/// Stand-ins for a build that registers sources of its own, so the scheduling
/// tests have several sources with different start times, and a deeper stage.
const fakeSites = [
  MovieSourceSpec('site1', 0, 2),
  MovieSourceSpec('site2', 0, 2),
  MovieSourceSpec('site3', 500, 2),
  MovieSourceSpec('site4', 500, 2),
  MovieSourceSpec('site5', 500, 2),
  MovieSourceSpec('site6', 1500, 2),
  MovieSourceSpec('site7', 2000, 2),
  MovieSourceSpec('site8', 2000, 2, main: true),
  MovieSourceSpec('site8', 0, 2, deep: true, main: true),
  MovieSourceSpec('site7', 0, 2, deep: true),
];

void registerFakeSites() => FrozenMovieSources.register(
    () => fakeSites, (id) => id.startsWith('site') ? FakeSite(id) : null);

/// Reads the PanSou format from `https://<id>.example`.
class FakeSite extends SearchSiteSource {
  final String id;
  FakeSite(this.id);
  @override
  Future<void> search(SiteSearch r) async {
    for (final row in await PanSouApi.search(
        r.client, Uri.parse('https://$id.example'), r.keyword,
        cancellation: r.token)) {
      r.add(row.title, row.url, password: row.password);
    }
  }
}
