import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../playback/frozen_movie_sources.dart';
import '../playback/playback_controller.dart';
import '../playback/quality_preference.dart';
import '../providers/apps_service.dart';
import '../providers/bilibili_recommendations.dart';
import '../providers/discovery_hub.dart';
import '../providers/discovery_service.dart';
import '../providers/personalization.dart';
import '../providers/settings_service.dart';
import 'candidate_policy_settings.dart';
import 'content_connections.dart';
import 'discovery_widgets.dart';
import 'dock_editor.dart';
import 'home_override_settings.dart';
import 'playback_settings.dart';
import 'provider_menu_editor.dart';
import 'quark_account_settings.dart';
import 'recommendation_profile.dart';
import 'relay_settings.dart';
import 'pansou_settings.dart';
import 'settings/accent_color_page.dart';
import 'settings/app_language_page.dart';
import 'settings/applications_panel_page.dart';
import 'settings/back_button_action_page.dart';
import 'settings/backup_restore_page.dart';
import 'settings/date_time_format_page.dart';
import 'settings/metadata_search_settings_page.dart';
import 'settings/notifications_settings_page.dart';
import 'settings/screensaver_clock_style_page.dart';
import 'settings/settings_panel.dart';
import 'open_source_page.dart';
import 'source_health_panel.dart';
import 'tv_tile.dart';
import 'ui_style.dart';

/// One row of a settings menu. [status] is what is set now.
class SettingsRow {
  final IconData icon;
  final String title;
  final String? detail, status;
  final Future<void> Function() open;
  const SettingsRow(this.icon, this.title, this.open, {this.detail, this.status});
}

/// Settings: six groups, each one level deep. Everything the user has to log
/// in to or fill in is in the first group.
class HomeSettings extends StatelessWidget {
  const HomeSettings({super.key});
  @override
  Widget build(BuildContext context) {
    String t(String zh, String en) => homeText(context, zh, en);
    Future<void> group(String title, List<SettingsRow> Function(BuildContext) rows) =>
        _dialog(context, SettingsMenu(title: title, rows: rows));
    final accounts = t('账号与服务', 'Accounts & services');
    final playback = t('播放与搜索', 'Playback & search');
    final content = t('首页内容', 'Home content');
    final apps = t('应用', 'Apps');
    final look = t('界面与语言', 'Appearance & language');
    final system = t('系统', 'System');
    return SettingsMenu(
        title: t('设置', 'Settings'),
        rows: (_) => [
              SettingsRow(Icons.person_outline, accounts,
                  () => _dialog(context, _AccountSettings(title: accounts)),
                  detail: t('夸克网盘、TMDB、Cloudflare 加速、PanSou 搜索',
                      'Quark, TMDB, Cloudflare, PanSou')),
              SettingsRow(Icons.play_circle_outline, playback,
                  () => group(playback, _playbackRows),
                  detail: t('画质、搜索来源、候选资源、搜索联想',
                      'Quality, search sources, candidates, suggestions')),
              SettingsRow(Icons.dashboard_customize_outlined, content,
                  () => group(content, _contentRows),
                  detail: t('B站、豆瓣栏目、推荐画像', 'Bilibili, Douban, recommendations')),
              SettingsRow(Icons.apps, apps, () => group(apps, _appRows),
                  detail: t('常用应用、隐藏应用', 'Favourites, hidden apps')),
              SettingsRow(Icons.palette_outlined, look, () => group(look, _lookRows),
                  detail: t('强调色、语言、时间格式、屏保', 'Accent, language, clock, screensaver')),
              SettingsRow(Icons.settings_outlined, system,
                  () => group(system, _systemRows),
                  detail: t('HOME 键、返回键、通知、备份、开源许可',
                      'HOME, Back, notifications, backup, licences')),
            ]);
  }
}

Future<void> _dialog(BuildContext context, Widget child) =>
    showDialog<void>(context: context, builder: (_) => child);
Future<void> _panel(BuildContext context, String route) =>
    _dialog(context, SettingsPanel(initialRoute: route));

List<SettingsRow> _playbackRows(BuildContext context) => [
      SettingsRow(Icons.high_quality_outlined,
          homeText(context, '画质与播放器', 'Quality & player'),
          () => _dialog(context, const PlaybackSettings()),
          status: QualityPreference.label[QualityPreference.mode]),
      SettingsRow(Icons.monitor_heart_outlined,
          homeText(context, '搜索来源状态', 'Search source health'),
          () => _dialog(context, const _SourceHealth())),
      SettingsRow(Icons.manage_search,
          homeText(context, '手动选源时显示的候选', 'Candidates shown when choosing'),
          () => _dialog(context, const CandidatePolicySettings())),
      SettingsRow(Icons.search,
          homeText(context, '搜索联想与本地索引', 'Suggestions & local index'),
          () => _panel(context, MetadataSearchSettingsPage.routeName)),
    ];

List<SettingsRow> _contentRows(BuildContext context) {
  final hub = context.read<DiscoveryHub>();
  final bilibili = hub.bilibiliVisible;
  return [
    SettingsRow(Icons.smart_display_outlined,
        homeText(context, 'B站栏目', 'Bilibili page'), () async {
      await hub.showBilibili(!bilibili);
      if (!context.mounted) return;
      final service = context.read<BilibiliRecommendations>()..enabled = !bilibili;
      service.refresh();
    },
        status: bilibili
            ? homeText(context, '已开启', 'On')
            : homeText(context, '已关闭', 'Off')),
    if (bilibili) ...[
      SettingsRow(Icons.view_list_outlined,
          homeText(context, 'B站显示哪些内容', 'Bilibili columns'),
          () => _dialog(context, ProviderMenuEditor(hub: hub, provider: 'bilibili'))),
      SettingsRow(Icons.link,
          homeText(context, 'B站电视推荐的读取权限', 'Bilibili recommendation access'),
          () => _dialog(context, const ContentConnections())),
    ],
    SettingsRow(Icons.movie_filter_outlined,
        homeText(context, '豆瓣显示哪些内容', 'Douban columns'),
        () => _dialog(context, ProviderMenuEditor(hub: hub, provider: 'douban'))),
    SettingsRow(Icons.recommend_outlined,
        homeText(context, '当前用户与推荐画像', 'User & recommendation profile'),
        () => _dialog(context, const RecommendationProfile()),
        status: context.read<Personalization>().active.name),
  ];
}

List<SettingsRow> _appRows(BuildContext context) => [
      SettingsRow(Icons.star_outline, homeText(context, '编辑常用应用', 'Edit favourites'),
          () => _dialog(context, const DockEditor())),
      SettingsRow(Icons.visibility_off_outlined,
          homeText(context, '全部应用与隐藏管理', 'All apps & hidden apps'),
          () => _panel(context, ApplicationsPanelPage.routeName)),
    ];

List<SettingsRow> _lookRows(BuildContext context) {
  final settings = context.read<SettingsService>();
  return [
    SettingsRow(Icons.palette_outlined, homeText(context, '强调色', 'Accent colour'),
        () => _panel(context, AccentColorPage.routeName)),
    SettingsRow(Icons.language, homeText(context, '语言', 'Language'),
        () => _panel(context, AppLanguagePage.routeName)),
    SettingsRow(Icons.date_range, homeText(context, '日期和时间格式', 'Date & time format'),
        () => _panel(context, DateTimeFormatPage.routeName)),
    SettingsRow(Icons.volume_up_outlined, homeText(context, '按键音', 'Key click'),
        () => settings.setAppKeyClickEnabled(!settings.appKeyClickEnabled),
        status: settings.appKeyClickEnabled
            ? homeText(context, '已开启', 'On')
            : homeText(context, '已关闭', 'Off')),
    SettingsRow(Icons.watch_later_outlined,
        homeText(context, '屏保时钟样式', 'Screensaver clock'),
        () => _panel(context, ScreensaverClockStylePage.routeName)),
    SettingsRow(Icons.screenshot_monitor,
        homeText(context, '电视的屏保设置', 'TV screensaver settings'),
        () => const MethodChannel('me.efesser.flauncher/method')
            .invokeMethod<void>('openScreensaverSettings')),
  ];
}

List<SettingsRow> _systemRows(BuildContext context) => [
      SettingsRow(Icons.home_outlined,
          homeText(context, 'HOME 键与默认桌面', 'HOME key & default launcher'),
          () => _dialog(context, const HomeOverrideSettings())),
      SettingsRow(Icons.arrow_back, homeText(context, '首页返回键', 'Back key on home'),
          () => _panel(context, BackButtonActionPage.routeName)),
      SettingsRow(Icons.notifications_active_outlined,
          homeText(context, '通知弹窗', 'Notifications'),
          () => _panel(context, NotificationsSettingsPage.routeName)),
      SettingsRow(Icons.settings_backup_restore,
          homeText(context, '备份与恢复', 'Backup & restore'),
          () => _panel(context, BackupRestorePage.routeName)),
      SettingsRow(Icons.tv_outlined, homeText(context, '电视系统设置', 'TV system settings'),
          () => context.read<AppsService>().openSettings()),
      SettingsRow(Icons.info_outline, homeText(context, '开源许可', 'Open-source licences'),
          () => _dialog(context, const OpenSourcePage())),
    ];

/// The one place for every login and service address.
class _AccountSettings extends StatefulWidget {
  final String title;
  const _AccountSettings({required this.title});
  @override
  State<_AccountSettings> createState() => _AccountSettingsState();
}

class _AccountSettingsState extends State<_AccountSettings> {
  bool? _quark;
  @override
  void initState() {
    super.initState();
    _readQuark();
  }

  Future<void> _readQuark() async {
    try {
      final value = await context.read<PlaybackController>().quark.loggedIn();
      if (mounted) setState(() => _quark = value);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final relay = context.read<PlaybackController>().quark.relay;
    return SettingsMenu(
        title: widget.title,
        rows: (context) => [
              SettingsRow(Icons.cloud_outlined, homeText(context, '夸克网盘', 'Quark drive'),
                  () async {
                await _dialog(context, const QuarkAccountSettings());
                await _readQuark();
              },
                  detail: homeText(context, '播放影视需要登录', 'Needed for playback'),
                  status: _quark == null
                      ? ''
                      : _quark!
                          ? homeText(context, '已登录', 'Logged in')
                          : homeText(context, '未登录', 'Not logged in')),
              SettingsRow(Icons.movie_filter_outlined,
                  homeText(context, 'TMDB 影视资料', 'TMDB'),
                  () => _dialog(context, const DiscoveryConfiguration()),
                  detail: homeText(context, '海报、简介、评分和播出日期',
                      'Posters, details, ratings and air dates'),
                  status: context.read<DiscoveryService>().hasCredential
                      ? homeText(context, '已配置', 'Set')
                      : homeText(context, '未配置', 'Not set')),
              SettingsRow(Icons.speed_outlined,
                  homeText(context, 'Cloudflare 加速', 'Cloudflare relay'),
                  () => _dialog(context, const RelaySettings()),
                  detail: homeText(context, '可选，不配置也能正常使用', 'Optional'),
                  status: !relay.configured
                      ? homeText(context, '未配置', 'Not set')
                      : relay.enabled
                          ? homeText(context, '已启用', 'On')
                          : homeText(context, '已关闭', 'Off')),
              SettingsRow(Icons.travel_explore,
                  homeText(context, 'PanSou 搜索服务器', 'PanSou search server'),
                  () => _dialog(context, const PanSouSettings()),
                  detail: FrozenMovieSources.hasExtra
                      ? homeText(context, '可选，增加搜索来源',
                          'Optional, more search sources')
                      : homeText(context, '搜索影视资源需要填写，可填多个',
                          'Needed for search; can be several'),
                  status: FrozenMovieSources.panSou.configured
                      ? homeText(
                          context,
                          '已配置 ${FrozenMovieSources.panSou.addresses.length} 个',
                          '${FrozenMovieSources.panSou.addresses.length} set')
                      : homeText(context, '未配置', 'Not set')),
            ]);
  }
}

class _SourceHealth extends StatelessWidget {
  const _SourceHealth();
  @override
  Widget build(BuildContext context) => Dialog(
      child: SizedBox(
          width: 640,
          child: SingleChildScrollView(
              child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SourceHealthPanel(),
                        const SizedBox(height: 12),
                        TvTile(
                            autofocus: true,
                            onPressed: () => Navigator.pop(context),
                            child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Center(
                                    child: Text(homeText(context, '返回', 'Back'))))),
                      ])))));
}

/// The shared look of every settings menu. Rows are read again after each
/// one closes, so a status always shows the new value.
class SettingsMenu extends StatefulWidget {
  final String title;
  final List<SettingsRow> Function(BuildContext) rows;
  final Widget? header;
  const SettingsMenu(
      {super.key, required this.title, required this.rows, this.header});
  @override
  State<SettingsMenu> createState() => _SettingsMenuState();
}

class _SettingsMenuState extends State<SettingsMenu> {
  Future<void> _open(SettingsRow row) async {
    try {
      await row.open();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(homeText(context, '操作未完成，原设置保留', 'Not changed'))));
    }
    if (mounted) setState(() {});
  }

  Widget _row(int index, SettingsRow row) => TvTile(
      key: ValueKey('home-setting-$index'),
      autofocus: index == 0,
      onPressed: () => _open(row),
      child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(children: [
            Icon(row.icon, size: 22),
            const SizedBox(width: 16),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(row.title, style: UiStyle.settingsBody),
                  if (row.detail != null)
                    Text(row.detail!, style: UiStyle.settingsAuxiliary),
                ])),
            if (row.status != null)
              Text(row.status!,
                  style: UiStyle.settingsAuxiliary.copyWith(color: UiStyle.accent))
            else
              const Icon(Icons.chevron_right, size: 20),
          ])));

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows(context);
    return Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: SizedBox(
            width: 460,
            child: SingleChildScrollView(
                child: Padding(
                    padding: const EdgeInsets.all(22),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(widget.title,
                              style: const TextStyle(
                                  fontSize: UiStyle.settingsTitleSize)),
                          const SizedBox(height: 14),
                          if (widget.header != null) ...[
                            widget.header!,
                            const SizedBox(height: 14),
                          ],
                          for (var i = 0; i < rows.length; i++) ...[
                            _row(i, rows[i]),
                            const SizedBox(height: 8),
                          ],
                          const SizedBox(height: 4),
                          TvTile(
                              onPressed: () => Navigator.pop(context),
                              child: Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Center(
                                      child: Text(
                                          homeText(context, '返回', 'Back'))))),
                        ])))));
  }
}
