package com.leanbitlab.ltvL;

import android.app.*;
import android.content.Intent;
import android.os.*;
import io.flutter.plugin.common.MethodChannel;

/** Retains the Dart engine and foreground execution while the player owns the screen.
 * Activity destruction does not end healthy playback; service/task teardown does.
 * Abrupt process death closes OS sockets; Dart startup sweeps only session bytes. */
public final class PlaybackKeepAliveService extends Service {
    static MethodChannel channel;
    private static final int NOTIFICATION=2202;
    private String ownedSession;
    @Override public int onStartCommand(Intent intent,int flags,int startId) {
        ownedSession=PlaybackIntegration.activeSession;
        String id="movie-playback-v2";
        if(Build.VERSION.SDK_INT>=26) ((NotificationManager)getSystemService(NOTIFICATION_SERVICE)).createNotificationChannel(new NotificationChannel(id,"电影播放",NotificationManager.IMPORTANCE_LOW));
        Notification.Builder builder=Build.VERSION.SDK_INT>=26?new Notification.Builder(this,id):new Notification.Builder(this);
        startForeground(NOTIFICATION,builder.setContentTitle("电影正在播放").setSmallIcon(android.R.drawable.ic_media_play).setOngoing(true).build());
        return START_NOT_STICKY;
    }
    @Override public IBinder onBind(Intent intent) { return null; }
    @Override public void onTaskRemoved(Intent root) { abort(); stopSelf(); }
    private void abort() {
        if(ownedSession==null || !java.util.Objects.equals(ownedSession,PlaybackIntegration.activeSession)) return;
        if(channel!=null) channel.invokeMethod("abortPlayback",ownedSession);
        PlaybackIntegration.activeSession=null;
        if(PlaybackIntegration.pending!=null) { PlaybackIntegration.pending.success(null); PlaybackIntegration.pending=null; }
    }
    @Override public void onDestroy() {
        abort(); stopForeground(true);
        if(!PlaybackIntegration.attached) new Handler(Looper.getMainLooper()).postDelayed(()-> {
            if(!PlaybackIntegration.attached && PlaybackIntegration.retainedEngine!=null) { PlaybackIntegration.retainedEngine.destroy(); PlaybackIntegration.retainedEngine=null; }
        },5000);
        super.onDestroy();
    }
}

