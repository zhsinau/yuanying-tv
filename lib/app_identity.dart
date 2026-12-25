/// The app's name on screen. The launcher name and the names of its Android
/// services are in android/app/src/main/res/values/app_name.xml.
const appName = String.fromEnvironment('APP_NAME', defaultValue: '远映');
const appNameLatin = 'Yuanying';

/// The folder this app creates in the user's Quark drive for prepared episodes.
/// Changing it makes an installed app lose sight of what it already saved.
const cloudFolder =
    String.fromEnvironment('CLOUD_FOLDER', defaultValue: 'YUANYING');

/// Where the source of this app is published; shown on the licence page.
const appSource = 'https://github.com/zhsinau/yuanying-tv';
