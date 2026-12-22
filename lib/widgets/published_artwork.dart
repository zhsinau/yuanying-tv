import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../providers/bilibili_recommendations.dart';

class PublishedArtwork extends StatefulWidget {
  final Uri? uri;
  const PublishedArtwork({super.key, this.uri});
  @override
  State<PublishedArtwork> createState() => _PublishedArtworkState();
}

class _PublishedArtworkState extends State<PublishedArtwork> {
  Future<Uint8List?>? _bytes;
  Uri? get _networkUri {
    final uri = widget.uri;
    if (uri?.scheme == 'https') return uri;
    if (uri?.scheme == 'http' &&
        (uri!.host == 'hdslb.com' || uri.host.endsWith('.hdslb.com'))) {
      return uri.replace(scheme: 'https');
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PublishedArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri) _load();
  }

  void _load() {
    _bytes = widget.uri?.scheme == 'content'
        ? BilibiliRecommendations.channel
            .invokeMethod<Uint8List>('readArtwork', widget.uri.toString())
            .catchError((_) => null)
        : null;
  }

  Widget _placeholder() => Container(
      color: const Color(0xFF20293B),
      child: const Center(
          child: Icon(Icons.smart_display_outlined, color: Colors.white38)));
  @override
  Widget build(BuildContext context) => ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: _networkUri != null
          ? Image.network(_networkUri.toString(),
              width: double.infinity,
              height: double.infinity,
              fit: BoxFit.cover,
              cacheWidth: 440,
              loadingBuilder: (_, image, progress) =>
                  progress == null ? image : _placeholder(),
              errorBuilder: (_, __, ___) => _placeholder())
          : _bytes != null
              ? FutureBuilder<Uint8List?>(
                  future: _bytes,
                  builder: (_, snapshot) => snapshot.hasData
                      ? Image.memory(snapshot.data!,
                          fit: BoxFit.cover,
                          width: double.infinity,
                          height: double.infinity,
                          cacheWidth: 440,
                          errorBuilder: (_, __, ___) => _placeholder())
                      : _placeholder())
              : _placeholder());
}
