import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../providers/credential_pairing.dart';
import '../providers/discovery_service.dart';
import 'discovery_widgets.dart' show homeText;
import 'tv_tile.dart';
import 'ui_style.dart';

/// Enter the values one service needs, on a phone (QR code) or on the TV.
/// [save] checks and stores them; a [DiscoveryFailure] of kind `credentials`
/// means the values are wrong, anything else that the check did not finish.
class ServiceConfigDialog extends StatefulWidget {
  final String id, title, intro;
  final PairingForm form;
  final Future<void> Function(Map<String, String>) save;
  final Future<void> Function()? disconnect;
  final Widget? header, footer;
  const ServiceConfigDialog(
      {super.key,
      required this.id,
      required this.title,
      required this.intro,
      required this.form,
      required this.save,
      this.disconnect,
      this.header,
      this.footer});
  @override
  State<ServiceConfigDialog> createState() => _ServiceConfigDialogState();
}

class _ServiceConfigDialogState extends State<ServiceConfigDialog> {
  late final _inputs = [
    for (final _ in widget.form.fields) TextEditingController()
  ];
  late final List<FocusNode> _inputFocus = [
    for (var i = 0; i < widget.form.fields.length; i++)
      FocusNode(debugLabel: '${widget.id}-input-$i', onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.arrowUp && i > 0) {
          _inputFocus[i - 1].requestFocus();
        } else if (key == LogicalKeyboardKey.arrowDown) {
          _next(i);
        } else if (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack) {
          _leaveEditor();
        } else {
          return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      })
  ];
  late final _saveFocus = FocusNode(debugLabel: '${widget.id}-save');
  late final _closeFocus = FocusNode(debugLabel: '${widget.id}-close');
  late final _pairing = CredentialPairing(form: widget.form);
  String? _url;
  String? _message;
  bool _saving = false;
  @override
  void initState() {
    super.initState();
    _pairing.startForm(
      _store,
      () {
        if (mounted) Navigator.pop(context);
      },
      expired: () {
        if (mounted)
          setState(() {
            _url = null;
            _message = '配置页面已到期，请关闭后重新打开';
          });
      },
    ).then((url) {
      if (mounted) setState(() => _url = url);
    }).catchError((_) {
      if (mounted) setState(() => _message = '未找到可用局域网，可在下方直接输入');
    });
  }

  @override
  void dispose() {
    _pairing.close();
    for (final node in [..._inputFocus, _saveFocus, _closeFocus]) {
      node.dispose();
    }
    for (final input in _inputs) {
      input.dispose();
    }
    super.dispose();
  }

  void _leaveEditor() {
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    _saveFocus.requestFocus();
  }

  void _next(int i) =>
      i + 1 < _inputFocus.length ? _inputFocus[i + 1].requestFocus() : _leaveEditor();

  Future<void> _store(Map<String, String> values) async {
    if (!mounted) throw const DiscoveryFailure('cancelled');
    if (_saving) throw const DiscoveryFailure('busy');
    setState(() {
      _saving = true;
      _message = '正在验证，成功后保存到电视本机…';
    });
    try {
      await widget.save(values);
    } catch (failure) {
      if (mounted)
        setState(() => _message =
            failure is DiscoveryFailure && failure.kind == 'credentials'
                ? widget.form.invalid
                : homeText(context, '验证或保存未完成，请检查电视网络后重试',
                    'Not saved. Check the TV network and try again.'));
      rethrow;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final fields = widget.form.fields;
    final empty = _inputs.indexWhere((input) => input.text.trim().isEmpty);
    if (empty >= 0) {
      setState(() => _message = homeText(context,
          '尚未填写 ${fields[empty].label}', '${fields[empty].label} is empty'));
      return;
    }
    try {
      await _store({
        for (var i = 0; i < fields.length; i++) fields[i].name: _inputs[i].text.trim()
      });
      if (mounted) Navigator.pop(context);
    } catch (_) {/* _store has shown why. */}
  }

  Widget _button(String label, VoidCallback onPressed,
          {FocusNode? focusNode, bool autofocus = false}) =>
      Expanded(
          child: TvTile(
              focusNode: focusNode,
              autofocus: autofocus,
              onPressed: onPressed,
              child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Center(child: Text(label)))));

  @override
  Widget build(BuildContext context) => WillPopScope(
      onWillPop: () async {
        if (_inputFocus.any((node) => node.hasFocus)) {
          _leaveEditor();
          return false;
        }
        return true;
      },
      child: Dialog(
          insetPadding: const EdgeInsets.all(24),
          child: SizedBox(
              width: 740,
              child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: SingleChildScrollView(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(widget.title,
                            style: const TextStyle(
                                fontSize: UiStyle.settingsTitleSize,
                                fontWeight: FontWeight.w500)),
                        const SizedBox(height: 14),
                        if (widget.header != null) ...[
                          widget.header!,
                          const SizedBox(height: 14),
                        ],
                        Text(widget.intro,
                            style: const TextStyle(
                                fontSize: UiStyle.settingsBodySize,
                                color: Colors.white70)),
                        const SizedBox(height: 14),
                        if (_url != null)
                          Row(children: [
                            Container(
                                color: Colors.white,
                                child: QrImageView(data: _url!, size: 130)),
                            const SizedBox(width: 20),
                            Expanded(
                                child: Text(_url!,
                                    style: UiStyle.settingsBody, softWrap: true)),
                          ]),
                        const SizedBox(height: 14),
                        for (var i = 0; i < _inputs.length; i++)
                          TextField(
                              controller: _inputs[i],
                              focusNode: _inputFocus[i],
                              textInputAction: i + 1 < _inputs.length
                                  ? TextInputAction.next
                                  : TextInputAction.done,
                              onEditingComplete: () => _next(i),
                              obscureText: widget.form.fields[i].secret,
                              autocorrect: false,
                              enableSuggestions: false,
                              decoration: InputDecoration(
                                  labelText: widget.form.fields[i].label,
                                  helperText: i + 1 < _inputs.length
                                      ? null
                                      : '输入后按完成；或返回收起键盘，再按下选择保存',
                                  helperMaxLines: 2)),
                        if (_message != null)
                          Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Text(_message!,
                                  style: const TextStyle(color: Colors.amber))),
                        const SizedBox(height: 16),
                        Row(children: [
                          _button(
                              _saving
                                  ? homeText(context, '正在验证…', 'Validating…')
                                  : homeText(context, '验证并保存', 'Validate & save'),
                              _save,
                              focusNode: _saveFocus),
                          const SizedBox(width: 12),
                          _button(homeText(context, '关闭', 'Close'),
                              () => Navigator.pop(context),
                              focusNode: _closeFocus, autofocus: true),
                          if (widget.disconnect != null) ...[
                            const SizedBox(width: 12),
                            _button(homeText(context, '清除配置', 'Disconnect'),
                                () async {
                              await widget.disconnect!();
                              if (context.mounted) Navigator.pop(context);
                            }),
                          ],
                        ]),
                        if (widget.footer != null) ...[
                          const SizedBox(height: 18),
                          widget.footer!,
                        ],
                      ]))))));
}
