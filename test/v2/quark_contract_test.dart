import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';

class FirstPageVideoTransport extends QuarkContractTransport {
  @override
  Future<Map<String, dynamic>> request(Uri uri,
      {Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      Cancellation? cancellation,
      void Function(List<String>)? cookies}) async {
    if (uri.path.endsWith('/detail')) {
      paths.add(uri.path);
      if (uri.queryParameters['pdir_fid'] != '0' ||
          uri.queryParameters['_page'] != '1') {
        throw StateError('Inspection read an unnecessary page or folder');
      }
      return {
        'status': 200,
        'code': 0,
        'data': {
          'list': [
            {
              'fid': 'film',
              'file_name': 'Interstellar.2014.1080p.mkv',
              'size': 1024,
              'dir': false
            },
            for (var i = 0; i < 49; i++)
              {'fid': 'folder$i', 'file_name': 'Unrelated folder', 'dir': true},
          ]
        }
      };
    }
    return super.request(uri,
        body: body,
        headers: headers,
        cancellation: cancellation,
        cookies: cookies);
  }
}

class QuarkContractTransport extends JsonTransport {
  final paths = <String>[];
  final bodies = <Map<String, dynamic>>[];
  int downloads = 0;
  @override
  Future<Map<String, dynamic>> request(Uri uri,
      {Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      Cancellation? cancellation,
      void Function(List<String>)? cookies}) async {
    cancellation?.check();
    paths.add(uri.path);
    if (body != null) bodies.add(body);
    if (uri.path.endsWith('/token'))
      return {
        'status': 200,
        'code': 0,
        'data': {'stoken': 'ephemeral-test-token'}
      };
    if (uri.path.endsWith('/detail')) {
      final parent = uri.queryParameters['pdir_fid'],
          page = uri.queryParameters['_page'];
      if (parent == '0')
        return {
          'status': 200,
          'code': 0,
          'data': {
            'list': [
              {'fid': 'folder', 'file_name': 'Movie folder', 'dir': true}
            ]
          }
        };
      if (page == '1')
        return {
          'status': 200,
          'code': 0,
          'data': {
            'list': List.generate(
                50,
                (i) => {
                      'fid': 'text$i',
                      'file_name': 'note$i.txt',
                      'dir': false,
                      'size': 10
                    })
          }
        };
      return {
        'status': 200,
        'code': 0,
        'data': {
          'list': [
            {
              'fid': 'target',
              'file_name': 'Interstellar.2014.mkv',
              'size': 12345678,
              'dir': false,
              'share_fid_token': 'fresh-file-token',
              'pdir_fid': 'not-the-share-parent'
            }
          ]
        }
      };
    }
    if (uri.path.endsWith('/file/download')) {
      downloads++;
      return {
        'status': 200,
        'code': 0,
        'data': [
          {
            'fid': 'target',
            'download_url':
                'https://cdn.example.test/video?signature=$downloads'
          }
        ]
      };
    }
    throw StateError('Unexpected API path');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(QuarkShareResolver.platform, (call) async {
      if (call.method == 'readQuarkCookies')
        return ['__pus=test-only; Domain=quark.cn; Path=/'];
      if (call.method == 'writeQuarkCookies') return true;
      return null;
    });
  });
  test('first useful page is available without scanning later pages or folders',
      () async {
    final transport = FirstPageVideoTransport();
    final quark = QuarkShareResolver(transport: transport);
    final batch = await quark
        .videoBatches(const ShareCandidate(shareId: 'streaming', name: 'film'),
            Cancellation())
        .first;
    expect(batch.single.id, 'film');
    expect(transport.paths, [
      '/1/clouddrive/share/sharepage/token',
      '/1/clouddrive/share/sharepage/detail'
    ]);
  });
  test('fresh inspected identity signs once without repeating share traversal',
      () async {
    final transport = QuarkContractTransport();
    final actual = QuarkShareResolver(transport: transport);
    final files = await actual.inspectMovie(
        const ShareCandidate(shareId: 'abc', name: 'Interstellar'),
        Cancellation(),
        (_) => 0,
        stopWhen: (f) => f.any((x) => x.id == 'target'));
    final file = files.singleWhere((x) => x.id == 'target');
    final before = transport.paths.length;
    await actual.resolveShare(file, Cancellation());
    expect(
        transport.paths.skip(before).toList(), ['/1/clouddrive/file/download']);
    expect(file.parentId, 'folder');
  });
  test(
      'account-owned extracted file signs with own fid and refresh preserves provenance',
      () async {
    final transport = QuarkContractTransport(),
        quark = QuarkShareResolver(transport: transport);
    const p = ResourceProvenance(
        movieKey: 'movie',
        movieYear: '2026',
        shareId: 'abc',
        sourceTitle: 'movie',
        movieParent: '/movie/',
        originalArchiveFid: 'archive',
        savedArchiveFid: 'saved',
        saveTaskId: 'save',
        unarchiveTaskId: 'extract',
        scopeFid: 'scope',
        generatedFid: 'generated');
    const f = ShareFile(
        share: ShareCandidate(shareId: 'abc', name: 'movie'),
        id: 'owned-film',
        parentId: 'generated',
        name: 'movie.mkv',
        size: 12345678,
        duration: 7200,
        path: '/movie/movie.mkv',
        accountOwned: true,
        provenance: p,
        ancestorFids: ['generated']);
    final first = await quark.resolveShare(f, Cancellation()),
        second = await first.refresh(Cancellation());
    expect(transport.paths.every((s) => s.endsWith('/file/download')), true);
    expect(transport.bodies, [
      {
        'fids': ['owned-film']
      },
      {
        'fids': ['owned-film']
      }
    ]);
    expect(second.file.accountOwned, true);
    expect(second.file.provenance?.continuous, true);
    expect(second.file.identity.id, f.identity.id);
    expect(second.file.path, f.path);
    expect(second.file.ancestorFids, ['generated']);
  });
  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(QuarkShareResolver.platform, null));
  test(
      'independent no-save adapter consumes pages/subfolders and refreshes the same share/file',
      () async {
    final transport = QuarkContractTransport(),
        quark = QuarkShareResolver(transport: transport);
    const share =
        ShareCandidate(shareId: 'abc', name: 'Interstellar', password: '1234');
    final files = await quark.videos(share, Cancellation());
    expect(files.single.parentId, 'folder');
    expect(files.single.id, 'target');
    final first = await quark.resolveShare(files.single, Cancellation());
    final refreshed = await first.refresh(Cancellation());
    expect(refreshed.file.identity.id, first.file.identity.id);
    expect(refreshed.upstream, isNot(first.upstream));
    final downloadBodies =
        transport.bodies.where((b) => b.containsKey('fids')).toList();
    expect(
        downloadBodies.every((b) =>
            b['pwd_id'] == 'abc' &&
            (b['fids'] as List).single == 'target' &&
            b['stoken'] == 'ephemeral-test-token' &&
            (b['fids_token'] as List).single == 'fresh-file-token'),
        true);
    expect(transport.paths.any((p) => RegExp(r'save|copy|delete').hasMatch(p)),
        false);
    expect(
        transport.bodies
            .where((b) => b.containsKey('passcode'))
            .every((b) => b['passcode'] == '1234'),
        true);
  });
}
