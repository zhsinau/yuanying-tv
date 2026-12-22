import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';

import 'discovery_service.dart';

/// One value the phone page asks for. All text is fixed in the app.
class PairingField {
  final String name, label;
  final bool secret;
  const PairingField(this.name, this.label, {this.secret = false});
}

/// What the phone page shows and how it explains an error.
class PairingForm {
  final String title, intro, invalid;
  final List<PairingField> fields;
  const PairingForm({required this.title, required this.intro,
    required this.invalid, required this.fields});
  static const tmdb = PairingForm(
      title: '连接 TMDB',
      intro: '粘贴 API Read Access Token，保存后电视会自动加载热门海报。',
      invalid: '凭据无效，请检查 API Read Access Token。',
      fields: [PairingField('token', 'API Read Access Token', secret: true)]);
}

/// Exists only while the user has the configuration dialog open.
class CredentialPairing {
  final PairingForm form;
  CredentialPairing({this.form = PairingForm.tmdb});
  HttpServer? _server;
  Timer? _expiry;
  bool _submitting = false;
  bool _closed = false;
  String? url;
  static String _newSecret() => List.generate(24, (_) => Random.secure().nextInt(256))
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  final String _secret = _newSecret(), _formSecret = _newSecret();
  int _diagnostics = 0;
  void _trace(String event) {
    if (const bool.fromEnvironment('LTV_NUVIO_TEST') && _diagnostics++ < 16) {
      debugPrint('LtvTmdbPair $event');
    }
  }
  bool _validForm(String value) {
    if (value.length != _formSecret.length) return false;
    var difference = 0;
    for (var i = 0; i < value.length; i++) {
      difference |= value.codeUnitAt(i) ^ _formSecret.codeUnitAt(i);
    }
    return difference == 0;
  }

  Future<String> start(
      Future<void> Function(String) save, void Function() saved,
      {void Function()? expired}) =>
      startForm((values) => save(values[form.fields.first.name]!), saved, expired: expired);

  Future<String> startForm(
      Future<void> Function(Map<String, String>) save, void Function() saved,
      {void Function()? expired}) async {
    final interfaces =
        await NetworkInterface.list(type: InternetAddressType.IPv4);
    final addresses =
        interfaces.expand((entry) => entry.addresses).where((address) {
      final parts = address.address.split('.');
      return parts[0] == '10' ||
          (parts[0] == '192' && parts[1] == '168') ||
          (parts[0] == '172' &&
              int.parse(parts[1]) >= 16 &&
              int.parse(parts[1]) <= 31);
    }).toList();
    if (addresses.isEmpty) throw const SocketException('No local network');
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      throw const SocketException('Closed');
    }
    _server = server;
    url = 'http://${addresses.first.address}:${server.port}/$_secret';
    _expiry = Timer(const Duration(minutes: 5), () {
      close();
      expired?.call();
    });
    server.listen((request) async {
      final response = request.response;
      void message(String text, {bool retry = true}) {
        response.headers.contentType = ContentType.html;
        response.write('<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
            '<title>${form.title}</title><style>body{font:18px sans-serif;padding:24px;line-height:1.6}</style><p>$text</p>');
        if (retry) response.write('<p><a href="">返回配置页面</a>，或重新扫描电视当前二维码。</p>');
      }
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      // no-referrer can make a legitimate form POST's Origin opaque.
      // Keep cross-origin privacy and require independent form proof below.
      response.headers.set('Referrer-Policy', 'same-origin');
      response.headers.set('X-Content-Type-Options', 'nosniff');
      response.headers.set('Content-Security-Policy',
          "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'");
      try {
        if (request.uri.path != '/$_secret') {
          response.statusCode = 404;
          message('配置链接无效或已过期，请重新扫描电视上的二维码。', retry: false);
          return;
        }
        if (request.method == 'GET') {
          response.headers.contentType = ContentType.html;
          response.write(
              '''<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${form.title}</title><style>body{background:#10141e;color:#fff;font:18px sans-serif;max-width:560px;margin:8vh auto;padding:24px}input,button{box-sizing:border-box;width:100%;padding:16px;margin:12px 0;font:inherit;border-radius:8px}button{background:#b6d4ff}small{color:#aab7cc}</style>
<h1>${form.title}</h1><p>${form.intro}</p>
<form method="post"><input type="hidden" name="csrf" value="$_formSecret">${form.fields.map((f) => '<input type="${f.secret ? 'password' : 'text'}" name="${f.name}" required autocomplete="off" autocapitalize="off" placeholder="${f.label}">').join()}<button>验证并保存</button></form>
<small>凭据仅保存在电视本机。本页面五分钟后关闭。</small>''');
          return;
        }
        final origin = request.headers.value('origin');
        final host = request.headers.value('host');
        final target = Uri.tryParse('http://$host');
        final source = origin == null || origin == 'null' ? null : Uri.tryParse(origin);
        final validTarget = target != null && target.port == server.port &&
            target.userInfo.isEmpty && target.path.isEmpty && !target.hasQuery && !target.hasFragment;
        final explicitForeignOrigin = origin != null && origin != 'null' &&
            (source == null || source.scheme != target?.scheme ||
              source.host != target?.host || source.port != target?.port);
        _trace(origin == 'null' ? 'post_opaque' : origin == null ? 'post_absent' :
            explicitForeignOrigin ? 'post_foreign' : 'post_same');
        if (request.method != 'POST' ||
            !validTarget || explicitForeignOrigin) {
          response.statusCode = 403;
          _trace('origin_rejected');
          message('请求来源与配置页面不一致，请重新扫描电视当前二维码。');
          return;
        }
        if (_submitting) {
          response.statusCode = 409;
          message('正在验证，请稍候。');
          return;
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in request.timeout(const Duration(seconds: 8))) {
          bytes.add(chunk);
          if (bytes.length > 8192) {
            response.statusCode = 413;
            message('提交内容过长，请只粘贴需要的内容。');
            return;
          }
        }
        final fields = Uri.splitQueryString(utf8.decode(bytes.takeBytes()));
        if (!_validForm(fields['csrf'] ?? '')) {
          response.statusCode = 403;
          _trace('form_rejected');
          message('配置页面已过期或校验失败，请重新扫码后提交。');
          return;
        }
        final values = {for (final f in form.fields) f.name: (fields[f.name] ?? '').trim()};
        final missing = form.fields.where((f) => values[f.name]!.isEmpty).firstOrNull;
        if (missing != null) {
          response.statusCode = 400;
          message('尚未填写 ${missing.label}，请返回后填写。');
          return;
        }
        if (_submitting) {
          response.statusCode = 409;
          message('正在验证，请稍候。');
          return;
        }
        _submitting = true;
        _trace('save_started');
        try {
          await save(values);
          _trace('saved');
          message('已连接并保存到电视。返回电视即可使用。', retry: false);
          await response.close();
          saved();
          await close();
        } catch (failure) {
          _trace(failure is DiscoveryFailure && failure.kind == 'credentials' ?
              'invalid_credential' : 'save_failed');
          response.statusCode = 400;
          message(failure is DiscoveryFailure && failure.kind == 'credentials'
              ? form.invalid
              : '验证或保存失败，请检查电视网络及存储后重试。');
        } finally {
          _submitting = false;
        }
      } catch (_) {
        response.statusCode = 400;
        message('提交内容无法识别，请重新打开配置页并重试。');
      } finally {
        try {
          await response.close();
        } catch (_) {}
      }
    });
    return url!;
  }

  Future<void> close() async {
    _closed = true;
    _expiry?.cancel();
    await _server?.close(force: true);
    _server = null;
  }
}
