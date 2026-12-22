package com.leanbitlab.ltvL;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.PermissionInfo;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.media.tv.TvContract;
import java.util.*;
import java.util.concurrent.Executors;
import java.util.concurrent.ExecutorService;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/** Read-only integration with the public Android TV recommendation provider. */
final class ContentIntegration {
    private final Activity activity;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final Handler main = new Handler(Looper.getMainLooper());
    private MethodChannel.Result permissionResult;

    private static final String READ_LISTINGS = "android.permission.READ_TV_LISTINGS";
    ContentIntegration(Activity activity, BinaryMessenger messenger) {
        this.activity = activity;

        new MethodChannel(messenger, "ltv/content").setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "youtubeApiClientIdentity" -> {
                    try {
                        String name = activity.getPackageName();
                        android.content.pm.PackageInfo info = activity.getPackageManager().getPackageInfo(name,
                            Build.VERSION.SDK_INT >= 28 ? PackageManager.GET_SIGNING_CERTIFICATES : PackageManager.GET_SIGNATURES);
                        android.content.pm.Signature[] signatures = Build.VERSION.SDK_INT >= 28
                            ? info.signingInfo.getApkContentsSigners() : info.signatures;
                        byte[] digest = java.security.MessageDigest.getInstance("SHA-1").digest(signatures[0].toByteArray());
                        StringBuilder sha1 = new StringBuilder();
                        for (byte value : digest) sha1.append(String.format(java.util.Locale.ROOT, "%02X", value & 0xff));
                        Map<String, String> identity = new HashMap<>();
                        identity.put("package", name); identity.put("sha1", sha1.toString());
                        result.success(identity);
                    } catch (Exception unavailable) { result.error("identity_unavailable", "Cannot read public app identity", null); }
                }

                case "readArtwork" -> worker.execute(() -> {
                    byte[] bytes = null;
                    try {
                        Uri uri = Uri.parse((String) call.arguments);
                        if ("content".equals(uri.getScheme())) {
                            try (java.io.InputStream stream = activity.getContentResolver().openInputStream(uri)) {
                                if (stream != null) {
                                    java.io.ByteArrayOutputStream buffer = new java.io.ByteArrayOutputStream();
                                    byte[] chunk = new byte[8192]; int count;
                                    while ((count = stream.read(chunk)) != -1) {
                                        buffer.write(chunk, 0, count);
                                        if (buffer.size() > 5 * 1024 * 1024) throw new java.io.IOException("Artwork too large");
                                    }
                                    bytes = buffer.toByteArray();
                                }
                            }
                        }
                    } catch (Exception unavailable) { }
                    final byte[] value = bytes;
                    main.post(() -> result.success(value));
                });
                case "openYouTubeContent" -> result.success(openYouTube(call.argument("videoId"), call.argument("channelId"), call.argument("intentUri")));
                case "recommendations" -> worker.execute(() -> {
                    Map<String, Object> data = recommendations();
                    main.post(() -> result.success(data));
                });
                case "requestPermission" -> {
                    String permission = permissionState();
                    if (permission.equals("permission_required") && Build.VERSION.SDK_INT >= 23) {
                        if (permissionResult != null) { result.success("request_pending"); break; }
                        permissionResult = result;
                        try {
                            activity.requestPermissions(new String[]{READ_LISTINGS}, 1003);
                            main.postDelayed(() -> {
                                if (permissionResult == result) {
                                    permissionResult = null;
                                    result.success(hasPermission() ? "granted" : "request_timeout");
                                }
                            }, 30000);
                        } catch (Exception unavailable) {
                            permissionResult = null;
                            result.success("request_unavailable");
                        }
                    } else {
                        result.success(permission);
                    }
                }
                case "openBilibiliContent" -> {
                    result.success(openBilibiliContent(call.argument("uri")));
                }
                case "openRecommendation" -> {
                    String packageName = call.argument("packageName");
                    String uri = call.argument("intentUri");
                    result.success(open(packageName, uri));
                }
                case "openPermissionSettings" -> {
                    try {
                        activity.startActivity(new Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:" + activity.getPackageName())));
                        result.success(true);
                    } catch (Exception unavailable) { result.success(false); }
                }
                default -> result.notImplemented();
            }
        });
    }
    private Map<String, Object> openBilibiliContent(String value) {
        String status = "invalid_request";
        String kind = "unknown", ids = "";
        try {
            Uri uri = value == null ? null : Uri.parse(value);
            if (uri == null || !"yst".equals(uri.getScheme()) ||
                !"com.xiaodianshi.tv.yst".equals(uri.getAuthority()) ||
                (uri.getPath() != null && !uri.getPath().isEmpty()) || uri.getFragment() != null)
                return bilibiliResult(status, kind, ids);
            Set<String> allowed = new HashSet<>(Arrays.asList("type", "from", "stay", "progress", "isBangumi",
                "avId", "cId", "seasonId", "epId"));
            for (String key : uri.getQueryParameterNames()) {
                if (!allowed.contains(key) || uri.getQueryParameters(key).size() != 1)
                    return bilibiliResult(status, kind, ids);
            }
            if (!"3".equals(uri.getQueryParameter("type")) ||
                !"androidlauncher".equals(uri.getQueryParameter("from")) ||
                !"0".equals(uri.getQueryParameter("stay")) ||
                !"0".equals(uri.getQueryParameter("progress")))
                return bilibiliResult(status, kind, ids);
            if ("0".equals(uri.getQueryParameter("isBangumi"))) {
                kind = "ugc";
                String aid = bilibiliId(uri.getQueryParameter("avId"));
                String cid = bilibiliId(uri.getQueryParameter("cId"));
                if (aid == null || cid == null || uri.getQueryParameter("seasonId") != null ||
                    uri.getQueryParameter("epId") != null) return bilibiliResult(status, kind, ids);
                ids = " aid=" + aid + " cid=" + cid;
            } else if ("1".equals(uri.getQueryParameter("isBangumi"))) {
                kind = "pgc";
                String season = bilibiliId(uri.getQueryParameter("seasonId"));
                String episode = bilibiliId(uri.getQueryParameter("epId"));
                if (season == null || episode == null || uri.getQueryParameter("avId") != null ||
                    uri.getQueryParameter("cId") != null) return bilibiliResult(status, kind, ids);
                ids = " season=" + season + " episode=" + episode;
            } else return bilibiliResult(status, kind, ids);
            activity.getPackageManager().getPackageInfo("com.xiaodianshi.tv.yst", 0);
            Intent intent = new Intent(Intent.ACTION_VIEW, uri).setPackage("com.xiaodianshi.tv.yst")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            if (intent.resolveActivity(activity.getPackageManager()) == null) status = "unresolved";
            else { activity.startActivity(intent); status = "opened"; }
        } catch (PackageManager.NameNotFoundException missing) { status = "not_installed"; }
          catch (android.content.ActivityNotFoundException unavailable) { status = "activity_unavailable"; }
          catch (SecurityException denied) { status = "permission_denied"; }
          catch (Exception unavailable) { status = "launch_error"; }
        return bilibiliResult(status, kind, ids);
    }
    private static String bilibiliId(String value) {
        if (value == null || !value.matches("[1-9][0-9]{0,18}")) return null;
        try { return Long.parseLong(value) > 0 ? value : null; }
        catch (NumberFormatException invalid) { return null; }
    }
    private static Map<String, Object> bilibiliResult(String status, String kind, String ids) {
        // Deliberately log only public content IDs and status, never URI/extras/account data.
        android.util.Log.i("LtvBilibiliHandoff", "status=" + status + " kind=" + kind + ids);
        Map<String, Object> result = new HashMap<>();
        result.put("status", status); result.put("kind", kind); return result;
    }
    private boolean hasPermission() {
        return Build.VERSION.SDK_INT < 23 || activity.checkSelfPermission(READ_LISTINGS) == PackageManager.PERMISSION_GRANTED;
    }
    private String permissionState() {
        if (hasPermission()) return "granted";
        try {
            PermissionInfo info = activity.getPackageManager().getPermissionInfo(READ_LISTINGS, 0);
            if ((info.protectionLevel & PermissionInfo.PROTECTION_MASK_BASE) != PermissionInfo.PROTECTION_DANGEROUS) return "permission_restricted";
            return "permission_required";
        } catch (PackageManager.NameNotFoundException missing) {
            return "permission_unavailable";
        }
    }
    private List<String> packages() {
        List<String> names = new ArrayList<>();
        for (android.content.pm.ApplicationInfo info : activity.getPackageManager().getInstalledApplications(0)) {
            String label = activity.getPackageManager().getApplicationLabel(info).toString();
            if (info.packageName.equals("com.xiaodianshi.tv.yst") || info.packageName.equals("com.bilibili.tv") || label.contains("云视听小电视")) names.add(info.packageName);
        }
        return names;
    }
    private Map<String, Object> recommendations() {
        List<String> packages = packages();
        Map<String, Object> data = new HashMap<>();
        List<Map<String, Object>> channels = new ArrayList<>();
        data.put("channels", channels);
        data.put("sdk", Build.VERSION.SDK_INT);
        data.put("permission", permissionState());
        data.put("permissionGranted", hasPermission());
        data.put("providerPresent", activity.getPackageManager().resolveContentProvider(TvContract.AUTHORITY, 0) != null);
        data.put("publishedPrograms", 0);
        data.put("hiddenPrograms", 0);
        if (Build.VERSION.SDK_INT < 26) { data.put("status", "unsupported"); return data; }
        if (packages.isEmpty()) { data.put("status", "not_installed"); return data; }
        data.put("packages", packages);
        if (!hasPermission()) { data.put("status", permissionState()); return data; }
        int publishedPrograms = 0, hiddenPrograms = 0;
        try {
            for (String packageName : packages) {
                // Public TvProvider queries do not accept SQL selection without
                // privileged EPG access. Use public channel/program URIs and filter
                // returned public rows locally; never request privileged access.
                Uri channelUri = TvContract.Channels.CONTENT_URI;
                try (Cursor cursor = activity.getContentResolver().query(channelUri,
                    new String[]{"_id", "display_name", "package_name", "type"}, null, null, "_id ASC")) {
                    if (cursor == null) throw new IllegalStateException("No channel cursor");
                    while (cursor.moveToNext() && channels.size() < 10) {
                        if (!packageName.equals(cursor.getString(2)) || !TvContract.Channels.TYPE_PREVIEW.equals(cursor.getString(3))) continue;
                        long channelId = cursor.getLong(0);
                        Map<String, Object> channel = new HashMap<>();
                        channel.put("id", channelId); channel.put("title", cursor.getString(1));
                        channel.put("packageName", packageName);
                        List<Map<String, Object>> programs = new ArrayList<>();
                        Uri programUri = TvContract.buildPreviewProgramsUriForChannel(channelId);
                        boolean youtube = packageName.equals("com.google.android.youtube.tv");
                        String[] projection = youtube
                            ? new String[]{"_id", "title", "intent_uri", "poster_art_uri", "thumbnail_uri", "weight", "package_name", "browsable", "short_description", "long_description"}
                            : new String[]{"_id", "title", "intent_uri", "poster_art_uri", "thumbnail_uri", "weight", "package_name", "browsable"};
                        try (Cursor program = activity.getContentResolver().query(programUri,
                            projection,
                            null, null, "weight DESC, _id ASC")) {
                            if (program == null) throw new IllegalStateException("No program cursor");
                            while (program.moveToNext() && programs.size() < 200) {
                                if (!packageName.equals(program.getString(6))) continue;
                                publishedPrograms++;
                                if (!program.isNull(7) && program.getInt(7) == 0) { hiddenPrograms++; continue; }
                                Map<String, Object> item = new HashMap<>();
                                item.put("id", program.getLong(0)); item.put("title", program.getString(1));
                                item.put("intentUri", program.getString(2));
                                String artwork = program.getString(3);
                                if (artwork == null || artwork.isEmpty()) artwork = program.getString(4);
                                item.put("artwork", artwork); item.put("weight", program.getInt(5));
                                if (youtube) {
                                    String description = program.getString(8);
                                    if (description == null || description.isEmpty()) description = program.getString(9);
                                    item.put("description", description);
                                }
                                item.put("packageName", packageName); programs.add(item);
                            }
                        }
                        channel.put("programs", programs); channels.add(channel);
                    }
                }
            }
            boolean populated = channels.stream().anyMatch(channel -> !((List<?>)channel.get("programs")).isEmpty());
            data.put("status", populated ? "ready" : (hiddenPrograms > 0 ? "programs_hidden" : "no_programs"));
        } catch (SecurityException denied) { data.put("status", "permission_denied"); data.put("queryError", "SecurityException"); }
          catch (Exception unavailable) { data.put("status", "provider_unavailable"); data.put("queryError", unavailable.getClass().getSimpleName()); }
        data.put("publishedPrograms", publishedPrograms);
        data.put("hiddenPrograms", hiddenPrograms);
        return data;
    }
    private boolean open(String packageName, String uri) {
        if (packageName == null || uri == null || uri.isEmpty() || !packages().contains(packageName)) return false;
        try {
            Intent intent = Intent.parseUri(uri, Intent.URI_INTENT_SCHEME);
            intent.setSelector(null);
            if (intent.getComponent() != null && !intent.getComponent().getPackageName().equals(packageName)) return false;
            intent.setPackage(packageName);
            intent.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            if (intent.getAction() == null) intent.setAction(Intent.ACTION_VIEW);
            activity.startActivity(intent); return true;
        } catch (Exception invalid) { return false; }
    }
    private String openYouTube(String videoId, String channelId, String rawIntent) {
        if (videoId == null || !videoId.matches("[A-Za-z0-9_-]{11}")) return "invalid_request";
        Uri uri = Uri.parse("https://www.youtube.com/watch?v=" + videoId);
        for (String target : new String[]{"org.smarttube.stable", "com.google.android.youtube.tv", null}) {
            try {
                Intent intent = new Intent(Intent.ACTION_VIEW, uri);
                if (target != null) intent.setPackage(target);
                // Same rule as every other external launch here: SmartTube must run in its own
                // task, so an existing SmartTube task/player receives the video instead of a
                // second player instance being stacked into the HOME task.
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                if (intent.resolveActivity(activity.getPackageManager()) == null) continue;
                activity.startActivity(intent);
                return "opened";
            } catch (Exception ignored) { }
        }
        return "unresolved";
    }
    void onPermissionResult(int[] grantResults) {
        if (permissionResult != null) {
            permissionResult.success(hasPermission() ? "granted" : "denied");
            permissionResult = null;
        }
    }
    void close() {
        if (permissionResult != null) { permissionResult.success(false); permissionResult = null; }
        // The bounded foreground service owns playback observation, not this UI.
        worker.shutdownNow();
    }
}

