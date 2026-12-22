<p><img src="assets/banner.png" alt="远映 Yuanying" width="320"></p>

# 远映 Yuanying

远映是一款给电视用的影视桌面：在海报墙上选片，它去搜索夸克网盘里的资源，挑出能播的、画质最好的那个，然后直接用内置播放器播放。全程只用遥控器。

An Android TV launcher that finds films and series in Quark drive shares, checks which
ones really play, picks the best quality, and plays them in a built-in player tuned for very large files on slow international
connections. The interface is mainly in Chinese.

## 亮点

**跨国播放超大文件。** 这是做这个应用的起因。播放器用 16 路连接分段读取，边播边缓存；拖动进度时马上放弃旧请求，改读新位置；个别连接超时或断开时只重试那一路，尽量不影响画面。维护者平时就在跨国网络下看 80 GB 级别的原盘。

**先核对，再播放。** 分享链接经常失效，标题也常常和内容对不上。远映会先打开分享、找到真正的视频文件、实际读取一段，确认能播再列为可播放。主片源失效时，自动换到备用片源。

**自动选最好的画质。** 默认顺序是杜比视界、HDR、4K；能读到视频真实分辨率时以它为准，不只看标题。也可以限定为 1080p 高画质，或者适合流量网络的 1080p 省流。

**看这一集时准备下一集。** 电视剧和综艺会在后台把后面的内容转存到你自己的夸克网盘，准备好的点开就能播。综艺的上下集、加更和花絮会分开识别。

**压缩包也能用。** 遇到 zip 资源时，用夸克的在线解压处理，不用下载到电视。

**为遥控器设计。** 所有页面都用方向键操作。需要输入的地址和令牌，可以用手机扫码填写。可以设为电视主页，也可以只当普通应用使用。

## 使用前须知

- **本应用不提供、不存储任何影视内容，也不自带搜索网站。** 搜索来源、网盘账号和资料库令牌都由你自己填写。
- 目前只支持**夸克网盘**，播放需要登录你自己的夸克账号。播放速度和在线解压也受账号等级影响。
- 搜索需要你填写 **PanSou 服务器**的地址。[PanSou](https://github.com/fish2018/pansou) 是开源的网盘搜索程序，可以填自己搭建的，也可以填别人公开的，能填多个，搜索时会同时使用。只支持不需要登录的 PanSou 接口（`/api/search`），其他搜索网站的地址填了也不能用。
- 请遵守当地法律，只播放你有权观看的内容。本项目用于学习和技术研究。

## 已知限制

- 这是个人项目，只在一台 TCL 电视和一台小米盒子上长期使用过，其他设备没有测试。
- 需要 Android 7.0 以上，只支持 ARM 设备。
- 很大的影片第一次打开可能要等十几到二十秒。
- 分卷压缩包不支持。
- 能不能搜到、搜得快不快，取决于你填写的 PanSou 服务器。

## 下载和上手

1. 在 [Releases](https://github.com/zhsinau/yuanying-tv/releases) 下载安装包，装到电视或盒子上。目前是预发布版，欢迎在 [Issues](https://github.com/zhsinau/yuanying-tv/issues) 反馈问题。
2. 打开 **设置 → 账号与服务**，登录夸克，再填写至少一个 PanSou 地址。
3. 回到首页，选一部影片，按"立即播放"。

## 设置

所有需要填写的内容都在 **设置 → 账号与服务**，可以用手机扫码填写：

| 项目 | 是否必需 | 用途 |
| --- | --- | --- |
| 夸克网盘 | 必需 | 播放 |
| PanSou 搜索服务器 | 搜索时必需 | 查找资源 |
| TMDB | 建议 | 海报、简介、评分和播出日期，需要自己申请免费的读取令牌 |
| Cloudflare 加速 | 可选 | 用自己的 Worker 转发分享目录的读取，夸克登录信息不会经过它 |

## 自己编译

需要 Flutter 3.24.5、JDK 21、Android SDK 35。

```
flutter pub get
flutter build apk --release --dart-define=LTV_NUVIO_TEST=true
```

- `LTV_NUVIO_TEST=true` 启用内置播放器，不能省略。
- 没有设置签名时，安装包使用 Android 调试密钥签名。要用自己的密钥，请设置环境变量 `LTV_SMART_KEYSTORE`、`LTV_SMART_KEY_ALIAS` 和 `LTV_SMART_STORE_PASSWORD`。
- 应用名称在 `lib/app_identity.dart` 和 `android/app/src/main/res/values/app_name.xml`。
- 运行测试：`flutter test`。部分旧测试依赖没有公开的研究数据，会失败。
- 应用 ID 默认是 `app.yuanying.tv`，可以用环境变量 `LTV_APPLICATION_ID` 改成自己的。

## 来源与许可证

远映按 [GPL-3.0](LICENSE) 发布，不提供任何担保。它由本仓库的维护者在 2026 年修改自以下项目，与它们没有官方关系：

- [LTvLauncher](https://github.com/leanbitlab-org/LtvLauncher)（LeanBitLab），它又基于 [FLauncher](https://gitlab.com/flauncher/flauncher)（Étienne Fesser）和 [osrosal 的版本](https://github.com/osrosal/flauncher)
- [NuvioTV-Fork](https://github.com/ysosrs123/NuvioTV-Fork)（ysosrs123），播放器部分

主要改动：新的界面、影视资料和推荐、夸克网盘搜索与播放、剧集和综艺的自动准备、内置播放器的整合。

其他第三方组件见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

This product uses the TMDB API but is not endorsed or certified by TMDB.
