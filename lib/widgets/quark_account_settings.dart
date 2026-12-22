import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../playback/playback_controller.dart';
import '../playback/quark_login_flow.dart';
import '../playback/resource.dart';
import 'tv_tile.dart';
import 'ui_style.dart';

/// 账号与服务 > 夸克网盘: login by QR code.
class QuarkAccountSettings extends StatefulWidget {
  const QuarkAccountSettings({super.key});
  @override
  State<QuarkAccountSettings> createState() => _QuarkAccountSettingsState();
}

class _QuarkAccountSettingsState extends State<QuarkAccountSettings> {
  QuarkLoginFlow? _loginRound;
  int _loginRevision=0;
  String? _qr, _status;
  bool _busy = false, _logged = false;
  @override
  void initState() {
    super.initState();
    final service = context.read<PlaybackController>();
    service.quark.loggedIn().then((v) {
      if (mounted && !_busy && _loginRevision==0) setState(() => _logged = v);
    }).catchError((Object _) {});
  }

  Future<void> _login() async {
    if (_busy) return;
    final revision=++_loginRevision;
    final round=QuarkLoginFlow(context.read<PlaybackController>().quark);
    _loginRound=round;
    setState(() { _busy=true;_qr=null;_status='正在生成二维码'; });
    try {
      await round.run((phase,token){
        if(!mounted || revision!=_loginRevision)return;
        setState(() {
          _qr=token==null?null:'https://su.quark.cn/4_eMHBJ?uc_param_str=&token=$token&client_id=532';
          _status=const {'generating':'正在生成二维码','waiting':'等待手机扫码授权','network_retry':'网络暂时异常，正在自动恢复','ticket_received':'已获授权','exchanging':'正在确认授权','persisting':'正在保存登录凭据','complete':'已登录'}[phase]??'正在确认授权';
          if(phase=='complete')_logged=true;
        });
      });
    } catch(e) {
      if(mounted && revision==_loginRevision) setState(()=>_status=const {
        'LOGIN_EXPIRED':'二维码已过期，请重新扫码','LOGIN_DENIED':'授权未通过，请重新扫码',
        'CANCELLED':'已取消登录','LOGIN_EXCHANGE_UNKNOWN':'授权兑换结果未能确认，请重新扫码',
        'LOGIN_STORAGE_FAILED':'登录凭据保存失败，请重试',
        'LOGIN_STATUS_UNKNOWN':'授权状态未能识别，请重新扫码',
      }[e is PlaybackFailure?e.kind:'']??'网络暂时不可用，请稍后重试');
    } finally {
      if(mounted && revision==_loginRevision)setState((){_busy=false;_qr=null;});
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
      child: SizedBox(
          width: 480,
          child: SingleChildScrollView(
              child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('夸克网盘',
                            style: TextStyle(fontSize: UiStyle.settingsTitleSize)),
                        const SizedBox(height: 12),
                        Text(_logged ? '已登录' : '未登录',
                            style: UiStyle.settingsBody),
                        const Text('用夸克 App 扫码登录。登录信息只保存在这台设备上。',
                            style: UiStyle.settingsAuxiliary),
                        const SizedBox(height: 16),
                        if (_qr != null)
                          Center(
                              child: Container(
                                  color: Colors.white,
                                  padding: const EdgeInsets.all(12),
                                  child: QrImageView(data: _qr!, size: 200))),
                        if (_status != null)
                          Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Text(_status!)),
                        TvTile(
                            autofocus: true,
                            onPressed: () {
                              if (_busy) {
                                _loginRound?.cancel();
                                setState(() {
                                  _qr = null;
                                  _status = '已取消登录';
                                });
                              } else {
                                _login();
                              }
                            },
                            child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Center(
                                    child: Text(_busy
                                        ? '取消登录'
                                        : _logged
                                            ? '重新登录'
                                            : '扫码登录')))),
                        const SizedBox(height: 10),
                        TvTile(
                            onPressed: () => Navigator.pop(context),
                            child: const Padding(
                                padding: EdgeInsets.all(12),
                                child: Center(child: Text('返回')))),
                      ])))));

  @override
  void dispose() {
    _loginRevision++;
    _loginRound?.cancel();
    super.dispose();
  }
}
