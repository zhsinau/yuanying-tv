package com.leanbitlab.ltvL;

import android.accessibilityservice.AccessibilityService;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import android.view.KeyEvent;
import android.view.accessibility.AccessibilityEvent;

public class LauncherAccessibilityService extends AccessibilityService {
    private static final String WAKE_TAG = "LtvWakeHome";
    static final String STOCK_LAUNCHER = "com.google.android.apps.tv.launcherx";
    static final String STOCK_HOME = STOCK_LAUNCHER + ".home.HomeActivity";
    static final String STOCK_DISPATCH = STOCK_LAUNCHER + ".coreservices.bootmode.DispatchActivity";
    static final String VOICE_ASSISTANT = "com.google.android.katniss";
    static final long WAKE_WINDOW_MS = 60_000L;
    static final long WAKE_DELAY_MS = 800L;
    static final long REDIRECT_DELAY_MS = 150L;
    static final long VERIFY_DELAY_MS = 1_200L;
    static final int MAX_VERIFY_ATTEMPTS = 2;
    static final long VOICE_GRACE_MS = 5_000L;

    private static LauncherAccessibilityService connected;
    private static volatile boolean mainActivityResumed;
    private static final String PREFS = "home_override";
    public static boolean isRequested(Context context) {
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("enabled", true);
    }
    public static void setRequested(Context context, boolean enabled) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("enabled", enabled).apply();
        if (!enabled && connected != null && Build.VERSION.SDK_INT >= 24) connected.disableSelf();
    }
    /** Maintained by MainActivity.onResume/onPause. */
    public static void setMainActivityResumed(boolean resumed) { mainActivityResumed = resumed; }

    private final Handler handler = new Handler(Looper.getMainLooper());
    private BroadcastReceiver screenOnReceiver;
    /** Uptime until which a screen-on takeover may still happen; 0 = no window. */
    private long wakeWindowUntil;
    private long lastVoiceWindowAt = Long.MIN_VALUE / 2;
    /** Set when another app's activity shows up after a redirect; stops the follow-up checks. */
    private boolean otherAppSinceRedirect;
    private int verifyAttempts;
    private boolean wakePending;
    private boolean redirectPending;

    private final Runnable wakeTakeover = () -> {
        wakePending = false;
        if (!isRequested(this) || wakeWindowUntil == 0 || SystemClock.uptimeMillis() > wakeWindowUntil) return;
        wakeWindowUntil = 0;
        Log.i(WAKE_TAG, "screen on: opening launcher");
        openMainActivity(false);
    };
    private final Runnable verifyRedirect = new Runnable() {
        @Override public void run() {
            if (!isRequested(LauncherAccessibilityService.this)) return;
            if (mainActivityResumed || otherAppSinceRedirect) return;
            if (verifyAttempts >= MAX_VERIFY_ATTEMPTS) return;
            verifyAttempts++;
            Log.i(WAKE_TAG, "launcher not in front after redirect: retry " + verifyAttempts);
            if (openMainActivity(true) && verifyAttempts < MAX_VERIFY_ATTEMPTS) {
                handler.postDelayed(this, VERIFY_DELAY_MS);
            }
        }
    };
    private final Runnable stockHomeRedirect = () -> {
        redirectPending = false;
        if (!isRequested(this)) return;
        Log.i(WAKE_TAG, "stock home shown: redirecting");
        otherAppSinceRedirect = false;
        verifyAttempts = 0;
        handler.removeCallbacks(verifyRedirect);
        if (openMainActivity(true)) handler.postDelayed(verifyRedirect, VERIFY_DELAY_MS);
    };

    @Override protected void onServiceConnected() {
        connected = this;
        if (!isRequested(this) && Build.VERSION.SDK_INT >= 24) { disableSelf(); return; }
        if (screenOnReceiver == null) {
            screenOnReceiver = new BroadcastReceiver() {
                @Override public void onReceive(Context context, Intent intent) {
                    if (!Intent.ACTION_SCREEN_ON.equals(intent.getAction())) return;
                    if (!isRequested(LauncherAccessibilityService.this)) return;
                    Log.i(WAKE_TAG, "screen on: takeover window armed");
                    wakeWindowUntil = SystemClock.uptimeMillis() + WAKE_WINDOW_MS;
                    handler.removeCallbacks(wakeTakeover);
                    wakePending = true;
                    handler.postDelayed(wakeTakeover, WAKE_DELAY_MS);
                }
            };
            registerReceiver(screenOnReceiver, new IntentFilter(Intent.ACTION_SCREEN_ON));
        }
        Log.i(WAKE_TAG, "service connected");
    }
    @Override public void onDestroy() {
        if (screenOnReceiver != null) {
            try { unregisterReceiver(screenOnReceiver); } catch (IllegalArgumentException ignored) { }
            screenOnReceiver = null;
        }
        handler.removeCallbacksAndMessages(null);
        wakePending = false;
        redirectPending = false;
        if (connected == this) connected = null;
        super.onDestroy();
    }

    @Override
    public void onAccessibilityEvent(AccessibilityEvent event) {
        if (event == null || event.getEventType() != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return;
        if (!isRequested(this)) return;
        CharSequence pkgSeq = event.getPackageName();
        CharSequence clsSeq = event.getClassName();
        if (pkgSeq == null || clsSeq == null) return;
        String pkg = pkgSeq.toString();
        String cls = clsSeq.toString();
        long now = SystemClock.uptimeMillis();
        if (VOICE_ASSISTANT.equals(pkg)) lastVoiceWindowAt = now;
        if (STOCK_LAUNCHER.equals(pkg)) {
            if (!STOCK_HOME.equals(cls) && !STOCK_DISPATCH.equals(cls)) return;
            if (now - lastVoiceWindowAt < VOICE_GRACE_MS) {
                Log.i(WAKE_TAG, "stock home after voice search: left alone");
                return;
            }
            handler.removeCallbacks(stockHomeRedirect);
            redirectPending = true;
            handler.postDelayed(stockHomeRedirect, REDIRECT_DELAY_MS);
            return;
        }
        if (!isActivity(pkg, cls)) return;
        if (redirectPending) {
            Log.i(WAKE_TAG, "another app opened: redirect cancelled");
            redirectPending = false;
            handler.removeCallbacks(stockHomeRedirect);
        }
        boolean ourHome = getPackageName().equals(pkg) && MainActivity.class.getName().equals(cls);
        if (!ourHome) otherAppSinceRedirect = true;
    }

    private boolean isActivity(String pkg, String cls) {
        try {
            getPackageManager().getActivityInfo(new ComponentName(pkg, cls), 0);
            return true;
        } catch (PackageManager.NameNotFoundException | RuntimeException notActivity) {
            return false;
        }
    }

    /** Explicit intent to our own MainActivity, never ACTION_MAIN+CATEGORY_HOME. */
    private boolean openMainActivity(boolean closePlayer) {
        Intent intent = new Intent(this, MainActivity.class);
        intent.putExtra("ltv_home_navigation", true);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        try {
            if (closePlayer) com.nuvio.tv.ui.screens.player.LtvNuvioActivity.finishForHome();
            startActivity(intent);
            return true;
        } catch (RuntimeException error) {
            Log.w(WAKE_TAG, "opening launcher failed", error);
            return false;
        }
    }

    private void cancelWakeTakeover() {
        if (wakeWindowUntil == 0 && !wakePending) return;
        wakeWindowUntil = 0;
        wakePending = false;
        handler.removeCallbacks(wakeTakeover);
        Log.i(WAKE_TAG, "user key: takeover window closed");
    }

    @Override
    public void onInterrupt() {
        // Not used
    }

    @Override
    protected boolean onKeyEvent(KeyEvent event) {
        int code = event.getKeyCode();
        if (code != KeyEvent.KEYCODE_POWER && code != KeyEvent.KEYCODE_WAKEUP) cancelWakeTakeover();
        if (isRequested(this) && code == KeyEvent.KEYCODE_HOME) {
            if (event.getAction() == KeyEvent.ACTION_DOWN) {
                Intent intent = new Intent(this, MainActivity.class);
                intent.putExtra("ltv_home_navigation", true);
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
                try { com.nuvio.tv.ui.screens.player.LtvNuvioActivity.finishForHome(); startActivity(intent); }
                catch (RuntimeException error) {
                    Log.w("LtvHomeOverride", "HOME redirect failed", error);
                    return false;
                }
            }
            return true; // Consume Home key event
        }
        return super.onKeyEvent(event);
    }
}
