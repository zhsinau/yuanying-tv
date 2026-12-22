import 'content_feed.dart';
import 'discovery_service.dart';
import '../models/content_item.dart';

/// Opt-in adapter: does not change DiscoveryService's other callers.
class TmdbChannelFeed implements ContentFeedApi {
  final DiscoveryService service;
  TmdbChannelFeed(this.service);
  @override String get provider => 'tmdb-media-daily-v1';
  @override Future<ContentItem> detail(ContentItem item) async => item;
  @override Future<FeedPage> fetch(FeedRequest request, int page) async {
    final f=request.filters;
    final now=DateTime.now().toUtc().add(const Duration(hours:10));
    final years=int.tryParse(f['afterYears'] ?? '');
    final before=int.tryParse(f['beforeYears'] ?? '');
    if(!service.hasCredential) throw StateError('TMDB credential unavailable');
    final items=await service.channel(request.column,american:f['american']=='true',quality:f['quality']=='true',
      after:years==null ? null : DateTime(now.year-years,now.month,now.day),
      before:before==null ? null : DateTime(now.year-before,now.month,now.day));
    return FeedPage(items,false);
  }
}
