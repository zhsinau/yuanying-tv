import 'detail_information.dart';
import 'detail_panel.dart';
import 'ui_style.dart';
import 'serial_content_page.dart';
import '../playback/movie_watch_state.dart';
import '../playback/episode_binding.dart';
import '../playback/serial_content_identity.dart';
import 'movie_playback_actions.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../models/discovery_media.dart';
import '../providers/credential_pairing.dart';
import '../providers/discovery_service.dart';
import '../providers/personalization.dart';
import '../providers/poster_cache.dart';
import 'tv_tile.dart';
import 'poster_provider.dart';
import 'service_config_dialog.dart';

String homeText(BuildContext context, String zh, String en) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

class PosterImage extends StatefulWidget {
  final ContentItem media;
  const PosterImage({super.key, required this.media});
  @override
  State<PosterImage> createState() => _PosterImageState();
}

class _PosterImageState extends State<PosterImage> {
  // Candidates in order; a poster that fails to load or decode moves to the next.
  late List<Uri> _candidates;
  var _index = 0;

  List<Uri> _list() {
    final primary = widget.media.poster;
    return [
      if (primary != null) primary,
      ...widget.media.alternatePosters,
      if (primary != null)
        primary.replace(path: primary.path.replaceFirst('/w500/', '/w342/'))
    ].toSet().toList();
  }

  void _retry() {
    if (mounted) setState(() => _index = 0);
  }

  void _failed(Uri uri) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _index < _candidates.length && _candidates[_index] == uri)
        setState(() => _index++);
    });
  }

  @override
  void initState() {
    super.initState();
    PosterCache.instance.revision.addListener(_retry);
    _candidates = _list();
  }

  @override
  void dispose() {
    PosterCache.instance.revision.removeListener(_retry);
    super.dispose();
  }

  @override
  void didUpdateWidget(PosterImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.media.poster != widget.media.poster ||
        !listEquals(oldWidget.media.alternatePosters, widget.media.alternatePosters)) {
      _candidates = _list();
      _index = 0;
    }
  }

  int get _cap => widget.media.contentType == 'video' ? 720 : 360;

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
        color: const Color(0xFF20293B),
        child: const Center(
            child: Icon(Icons.movie_outlined, size: 40, color: Colors.white30)));
    final ratio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: _index >= _candidates.length
            ? placeholder
            : LayoutBuilder(builder: (context, box) {
                final uri = _candidates[_index];
                return Image(
                    image: PosterProvider(
                        uri, PosterProvider.widthFor(box.maxWidth, ratio, _cap)),
                    width: double.infinity,
                    height: double.infinity,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    frameBuilder: (_, child, frame, sync) =>
                        frame == null && !sync ? placeholder : child,
                    errorBuilder: (_, __, ___) {
                      _failed(uri);
                      return placeholder;
                    });
              }));
  }
}

class MediaDetails extends StatefulWidget {
  final ContentItem media;
  final Future<ContentItem> Function(ContentItem)? loadDetail;
  final String? recommendationReason;
  final Future<void> Function(bool watched)? feedback;
  const MediaDetails(
      {super.key,
      required this.media,
      this.loadDetail,
      this.recommendationReason,
      this.feedback});
  @override
  State<MediaDetails> createState() => _MediaDetailsState();
}

class _MediaDetailsState extends State<MediaDetails> {
  final _posterFocus = FocusNode(debugLabel: 'Details poster trailer');
  final _primaryFocus = FocusNode(debugLabel: 'Details primary play');
  bool _dockHidden = false;
  final _infoFocus = FocusNode(debugLabel: 'Film details information');
  final _dislikeFocus = FocusNode(debugLabel: 'Not interested');
  final _watchedFocus = FocusNode(debugLabel: 'Already watched');
  final _trailerFocus = FocusNode(debugLabel: 'Details trailer');
  bool get _serial =>
      media.isTv || ['tv', 'variety'].contains(media.contentType);
  Future<void> Function(bool)? _feedback;
  final _infoScroll = ScrollController();
  ContentItem? _updatedMedia;
  ContentItem get media => _updatedMedia ?? widget.media;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _dockHidden = true;
        DetailVisibility.count.value++;
      }
    });
    _feedback = widget.feedback;
    if (_feedback == null) {
      try {
        final people = context.read<Personalization>(), owner = people.activeId;
        _feedback = (watched) =>
            people.feedback(media, watched: watched, profileId: owner);
      } on ProviderNotFoundException catch (_) {}
    }
    // Initial focus is the play/prepare action. A stray OK from opening the
    // page cannot press it: the action fires on key up only after its own key
    // down (FocusKeyboardListener).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_primaryFocus.context != null) _primaryFocus.requestFocus();
    });
    final loader = widget.loadDetail ??
        (widget.media.providerIds['tmdb'] != null
            ? context.read<DiscoveryService>().detail
            : context.read<DiscoveryService>().enrich);
    loader(widget.media).then((value) async {
        if (mounted) setState(() => _updatedMedia = value);
        if (!mounted || widget.loadDetail == null) return;
        try {
          final metadata = context.read<DiscoveryService>();
          // Native TV detail may contain only its Douban ID. Retain the IDs
          // produced by the existing conservative matcher, even without a
          // trailer, so binding recovery can compare the same trusted work.
          final enriched = value.contentType == 'tv'
              ? await metadata.enrich(value)
              : await metadata.trailerDetail(value);
          final withTrailer = value.contentType == 'tv' && enriched.contentType == 'tv'
              ? ContentItem.fromJson({...value.toJson(), 'providerIds': {
                  ...enriched.providerIds, ...value.providerIds}})
              : (value.contentType == 'tv' ? value : enriched);
          if (mounted) setState(() => _updatedMedia = withTrailer);
        } on ProviderNotFoundException catch (_) {}
      }).catchError((Object _) {});
  }

  @override
  void dispose() {
    if (_dockHidden)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        DetailVisibility.count.value--;
      });
    _posterFocus.dispose();
    _primaryFocus.dispose();
    _infoFocus.dispose();
    _dislikeFocus.dispose();
    _watchedFocus.dispose();
    _trailerFocus.dispose();
    _infoScroll.dispose();
    super.dispose();
  }

  KeyEventResult _scrollInfo(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent)
      return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.arrowDown &&
        event.logicalKey != LogicalKeyboardKey.arrowUp)
      return KeyEventResult.ignored;
    if (!_infoScroll.hasClients) return KeyEventResult.handled;
    final down = event.logicalKey == LogicalKeyboardKey.arrowDown;
    if (down &&
        _infoScroll.offset >= _infoScroll.position.maxScrollExtent - 1) {
      _primaryFocus.requestFocus();
    } else {
      _infoScroll.animateTo(
          (_infoScroll.offset + (down ? 100 : -100))
              .clamp(0.0, _infoScroll.position.maxScrollExtent),
          duration: const Duration(milliseconds: 80),
          curve: Curves.easeOut);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<DiscoveryService>();
    final latest = service.items.firstWhere(
        (item) => item.key == widget.media.key,
        orElse: () => media);
    _updatedMedia = (_updatedMedia ?? latest).fillMissing(latest);
    var serialMedia=media;
    if(media.contentType=='tv') {
      try {
        final watch=context.watch<MovieWatchStateStore>();
        serialMedia=resolveBoundSerialContent(media,EpisodeBindingStore(watch.preferences,
            profile:context.read<Personalization>().activeId),watch);
      } on ProviderNotFoundException catch(_) {}
    }
    final trailer = media.providerIds['youtubeTrailer'];
    if (trailer == null && _posterFocus.hasFocus)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _posterFocus.hasFocus) _primaryFocus.requestFocus();
      });
    Widget poster = ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: PosterImage(media: media));
    if (trailer != null)
      poster = TvTile(
          chrome: false,
          focusOutline: true,
          focusColor: UiStyle.accent,
          focusNode: _posterFocus,
          onDirection: (k) {
            if (k == LogicalKeyboardKey.arrowRight) {
              _primaryFocus.requestFocus();
              return KeyEventResult.handled;
            }
            if (k == LogicalKeyboardKey.arrowDown && _feedback != null) {
              _dislikeFocus.requestFocus();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          onPressed: () async {
            await const MethodChannel('ltv/content')
                .invokeMethod('openYouTubeContent', {'videoId': trailer});
            if (mounted) _posterFocus.requestFocus();
          },
          child: Stack(fit: StackFit.expand, children: [
            poster,
            Align(
                alignment: Alignment.bottomCenter,
                child: Container(
                    color: Colors.black54,
                    padding: const EdgeInsets.all(12),
                    child: const Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.play_circle_outline, size: 24),
                      SizedBox(width: 8),
                      Text('观看预告片')
                    ])))
          ]));
    return DetailPanel(
        backgroundMedia: media,
        serial: _serial,
        poster: poster,
        secondary: _feedback == null
            ? const SizedBox(height: 30)
            : Row(children: [
                Expanded(
                    child: _feedbackAction(false, _dislikeFocus,
                        Icons.thumb_down_outlined, '不感兴趣')),
                Expanded(
                    child: _feedbackAction(true, _watchedFocus,
                        Icons.check_circle_outline, '已经看过'))
              ]),
        information: DetailInformation(
            media: media,
            serial: _serial,
            scroll: _infoScroll,
            focusNode: _infoFocus,
            onKey: _scrollInfo),
        actions: _serial
            ? SerialContentPage(
                key: ValueKey('serial-detail:${serialMedia.key}'),
                content: serialMedia,
                embedded: true,
                detailPresentation: true,
                onBack: () => Navigator.pop(context),
                primaryFocus: _primaryFocus,
                aboveFocus: _infoFocus,
                leftFocus: trailer != null
                    ? _posterFocus
                    : _feedback != null
                        ? _watchedFocus
                        : _infoFocus)
            : MoviePlaybackActions(
                key: ValueKey('movie-playback:${media.key}'),
                movie: media,
                detailPresentation: true,
                primaryFocus: _primaryFocus,
                focusUp: () => _infoFocus.requestFocus(),
                focusLeft: () => (trailer != null
                        ? _posterFocus
                        : _feedback != null
                            ? _watchedFocus
                            : _infoFocus)
                    .requestFocus()));
  }

  Widget _feedbackAction(
          bool watched, FocusNode node, IconData icon, String label) =>
      SizedBox(
          width: 126,
          height: 30,
          child: TvTile(
              focusNode: node,
              chrome: false,
              focusOutline: true,
              focusColor: UiStyle.accent,
              onDirection: (key) {
                if ((key == LogicalKeyboardKey.arrowLeft ||
                    key == LogicalKeyboardKey.arrowRight)) {
                  if (key == LogicalKeyboardKey.arrowRight &&
                      node == _dislikeFocus)
                    _watchedFocus.requestFocus();
                  else if (key == LogicalKeyboardKey.arrowLeft &&
                      node == _watchedFocus)
                    _dislikeFocus.requestFocus();
                  else if (key == LogicalKeyboardKey.arrowRight &&
                      node == _watchedFocus) _primaryFocus.requestFocus();
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowUp) {
                  (media.providerIds['youtubeTrailer'] != null
                          ? _posterFocus
                          : _infoFocus)
                      .requestFocus();
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowDown) {
                  _primaryFocus.requestFocus();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              onPressed: () async {
                await _feedback!(watched);
                if (watched &&
                    mounted &&
                    MovieWatchStateStore.movieId(media) != null) {
                  final owner = context.read<Personalization?>()?.activeId;
                  if (owner != null)
                    await context
                        .read<MovieWatchStateStore?>()
                        ?.mark(owner, media, true);
                }
                if (mounted) Navigator.pop(context);
              },
              child:
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 18, color: Colors.white70),
                const SizedBox(width: 8),
                Text(label,
                    style: const TextStyle(
                        fontSize: 8.5, color: UiStyle.secondary))
              ])));
}

class TmdbAttribution extends StatelessWidget {
  const TmdbAttribution({super.key});
  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SvgPicture.asset('assets/tmdb-logo.svg', width: 96),
        const SizedBox(height: 8),
        const Text(
            'This product uses the TMDB API but is not endorsed or certified by TMDB.',
            style: TextStyle(fontSize: 12, color: Colors.white60)),
      ]);
}

class DiscoveryConfiguration extends StatelessWidget {
  const DiscoveryConfiguration({super.key});
  @override
  Widget build(BuildContext context) {
    final service = context.read<DiscoveryService>();
    return ServiceConfigDialog(
        id: 'tmdb',
        title: homeText(context, 'TMDB 影视资料', 'TMDB data source'),
        intro: homeText(
            context,
            '手机或电脑与电视连接同一 Wi-Fi，扫码或打开以下地址粘贴 TMDB 凭据。',
            'On the same local network, scan or open this address to paste your TMDB token.'),
        form: PairingForm.tmdb,
        save: (values) => service.setCredential(values['token']!),
        disconnect: service.hasCredential ? service.disconnect : null,
        footer: const TmdbAttribution());
  }
}
