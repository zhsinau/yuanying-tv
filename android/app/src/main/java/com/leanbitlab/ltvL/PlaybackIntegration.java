package com.leanbitlab.ltvL;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import java.util.*;

/** The player sees only loopback media and public title/position. Account data stays private. */
public final class PlaybackIntegration {
    public static void networkPriority(String session,boolean ready,long bufferedMs,boolean disrupted,boolean paused,boolean terminal) {
        if(!Objects.equals(activeSession,session))return;
        MethodChannel ch=PlaybackKeepAliveService.channel;
        if(ch!=null){Map<String,Object> row=new HashMap<>();row.put("session",session);
            row.put("ready",ready);row.put("bufferedMs",bufferedMs);row.put("disrupted",disrupted);row.put("paused",paused);row.put("terminal",terminal);
            ch.invokeMethod("playbackPriority",row);}
    }
    public static void preparationWatch(String session,String epoch,long activeMs) {
        if(!java.util.Objects.equals(activeSession,session)) return;
        MethodChannel ch=PlaybackKeepAliveService.channel;
        if(ch!=null) {
            Map<String,Object> event=new java.util.HashMap<>();
            event.put("session",session);event.put("activeMs",activeMs);event.put("epoch",epoch);
            ch.invokeMethod("smartPreparationWatch",event);
        }
    }

    static int nextPlayerRequest = 2201, activePlayerRequest = -1;
    static MethodChannel.Result pending;
    static String activeSession, activeUri;
    static FlutterEngine retainedEngine;
    static boolean attached;
    private final Activity activity;
    private final MethodChannel channel;
    private final BuildExtension extension;
    PlaybackIntegration(Activity activity, BinaryMessenger messenger, FlutterEngine engine) {
        this.activity=activity; retainedEngine=engine; attached=true;
        extension=new BuildExtension(activity);
        channel=new MethodChannel(messenger,"ltv/playback");
        channel.setMethodCallHandler((call,result)-> {
            try {
                switch(call.method) {
                    case "verifyMedia" -> com.nuvio.tv.ui.screens.player.LtvMediaVerifier.verify((Map<String,Object>)call.arguments,result);
                    case "dolbyVision" -> new Thread(() -> { Boolean can=com.nuvio.tv.ui.screens.player.LtvDolbyVisionCompatibility.Companion.deviceSupport();
                        activity.runOnUiThread(() -> result.success(can)); },"dolby-vision").start();
                    case "networkState" -> { long since=((Number)call.argument("since")).longValue(); Map<String,Object> row=new HashMap<>();
                        row.put("online",com.nuvio.tv.core.network.NetworkWatch.INSTANCE.getOnline());
                        row.put("disturbed",com.nuvio.tv.core.network.NetworkWatch.INSTANCE.disturbedSince(since)); result.success(row); }
                    case "forgetUnreachable" -> result.success(com.nuvio.tv.core.network.UnreachableAddresses.INSTANCE.forgetSince(((Number)call.argument("since")).longValue()));
                    case "cancelVerifyMedia" -> { com.nuvio.tv.ui.screens.player.LtvMediaVerifier.cancel(call.argument("requestId")); result.success(true); }
                    case "evidenceBatch" -> {
                        List<?> rows=(List<?>)call.arguments;
                        if(rows==null||rows.size()>100){result.success(false);break;}
                        com.leanbitlab.evidence.FaultStore store=com.leanbitlab.evidence.FaultStore.get(activity);
                        for(Object value:rows){if(value instanceof Map){org.json.JSONObject row=new org.json.JSONObject((Map<?,?>)value);String sid=row.optString("session");store.record(sid,row);
                            if("proxy_fault".equals(row.optString("event"))) {
                                org.json.JSONObject safe=com.leanbitlab.evidence.FaultStore.sanitize(row);
                                org.json.JSONObject cause=new org.json.JSONObject().put("class",safe.optString("errorClass","UNKNOWN")).put("frames",safe.optJSONArray("stackFrames")).put("causeChainUnavailable",true);
                                store.fault(sid,java.util.UUID.randomUUID().toString().replace("-",""),row,new org.json.JSONObject().put("chain",new org.json.JSONArray().put(cause)),"PROXY_ERROR",null);
                            }
                        }}
                        result.success(true);
                    }
                    case "readQuarkCookies" -> {
                        String raw=activity.getSharedPreferences("quark-account-v2",Context.MODE_PRIVATE).getString("cookies","[]");
                        org.json.JSONArray array=new org.json.JSONArray(raw);
                        List<String> values=new ArrayList<>(); for(int i=0;i<array.length();i++) values.add(array.getString(i)); result.success(values);
                    }
                    case "writeQuarkCookies" -> {
                        org.json.JSONArray array=new org.json.JSONArray((List<?>)call.arguments);
                        boolean saved=activity.getSharedPreferences("quark-account-v2",Context.MODE_PRIVATE).edit().putString("cookies",array.toString()).commit();
                        if(saved) result.success(true); else result.error("ACCOUNT_SAVE_FAILED","账户状态保存失败",null);
                    }
                    case "playVideo" -> {
                        Map<String,Object> nuvio=call.argument("nuvio");
                        String playerPackage=call.argument("playerPackage");
                        if(playerPackage==null) playerPackage="com.brouken.player";
                        if(!"com.brouken.player".equals(playerPackage) && !"com.leanbitlab.justplayer.ltv".equals(playerPackage)) {
                            result.error("INVALID_PLAYER","播放器选择无效",null); break;
                        }
                        String uri=call.argument("uri"), id=call.argument("sessionId");
                        Uri parsed=Uri.parse(uri);
                        if(nuvio!=null ? !("ltvnuvio".equals(parsed.getScheme()) && "session".equals(parsed.getHost()) && ("/"+id).equals(parsed.getPath())) :
                                (!"http".equals(parsed.getScheme()) || !"127.0.0.1".equals(parsed.getHost()) || !parsed.getPath().equals("/session/"+id+"/video"))) {
                            result.error("INVALID_SESSION","播放地址无效",null); break;
                        }
                        if(pending!=null) { pending.success(null); pending=null; }
                        activeSession=id; activeUri=uri; pending=result;
                        activePlayerRequest=nextPlayerRequest++;
                        if(nextPlayerRequest>65535) nextPlayerRequest=2201;
                        Intent service=new Intent(activity,PlaybackKeepAliveService.class);
                        if(Build.VERSION.SDK_INT>=26) activity.startForegroundService(service); else activity.startService(service);
                        Intent intent=new Intent(Intent.ACTION_VIEW,parsed).setPackage(playerPackage).setType("video/*");
                        if(nuvio!=null) {
                            com.nuvio.tv.ui.screens.player.LtvNuvioSession.begin(id,nuvio,channel);
                            intent=new Intent(activity,com.nuvio.tv.ui.screens.player.LtvNuvioActivity.class);
                            intent.putExtra("ltv_resume_ms",((Number)call.argument("position")).longValue());
                            Number duration=(Number)nuvio.get("durationMs");
                            intent.putExtra("ltv_file_duration_ms",duration==null?0:duration.longValue());
                            intent.putExtra("ltv_has_next",Boolean.TRUE.equals(call.argument("hasNext")));
                            intent.putExtra("ltv_can_switch",Boolean.TRUE.equals(call.argument("canSwitch")));
                            intent.putExtra("ltv_notice",(String)call.argument("notice"));
                            intent.putExtra("ltv_work",(String)call.argument("work"));
                            intent.putExtra("ltv_foreign",Boolean.TRUE.equals(call.argument("foreign")));
                        }
                        // setType resets data; restore both together.
                        intent.setDataAndType(parsed,"video/*");
                        intent.putExtra("title",(String)call.argument("title"));
                        intent.putExtra("return_result",true);
                        intent.putExtra("ltv_proxy_session",true);
                        intent.putExtra("ltv_session_id",id);
                        if(nuvio==null && "com.leanbitlab.justplayer.ltv".equals(playerPackage)) {
                            try {
                                com.leanbitlab.evidence.FaultStore.get(activity).record(id,com.leanbitlab.evidence.FaultStore.event("native_player_handoff"));
                                Intent signal=new Intent(activity,com.leanbitlab.evidence.FaultSignalReceiver.class).setData(Uri.parse("ltv-evidence:/"+id)).putExtra("session",id);
                                int flags=android.app.PendingIntent.FLAG_UPDATE_CURRENT;
                                if(Build.VERSION.SDK_INT>=31) flags|=android.app.PendingIntent.FLAG_MUTABLE;
                                intent.putExtra("ltv_fault_signal",android.app.PendingIntent.getBroadcast(activity,activePlayerRequest,signal,flags));
                            }catch(Exception ignored){ /* Evidence may never prevent handoff. */ }
                        }
                        Number position=call.argument("position");
                        if(nuvio==null) intent.putExtra("position",position==null?0:(int)Math.min(Integer.MAX_VALUE,position.longValue()));
                        try {
                            android.util.Log.i("LtvPlayback","T1_send_intent epochMs="+System.currentTimeMillis()+" session="+id);
                            activity.startActivityForResult(intent,activePlayerRequest);
                            observe("native_player_handoff",id,0);
                        }
                        catch(android.content.ActivityNotFoundException unavailable) { observe("native_player_unavailable",id,0); pending=null; activeSession=null; activeUri=null; activePlayerRequest=-1; result.error("PLAYER_UNAVAILABLE","请先安装 Just Player 播放器",null); activity.stopService(service); }
                    }
                    case "closePlayback" -> {
                        String id=call.argument("sessionId");
                        com.nuvio.tv.ui.screens.player.LtvNuvioSession.end(id);
                        if(Objects.equals(id,activeSession)) {
                            observe("native_release_requested",id,0);
                            activeSession=null; activeUri=null; activePlayerRequest=-1;
                            if(pending!=null) { pending.success(null);pending=null; }
                            activity.stopService(new Intent(activity,PlaybackKeepAliveService.class));
                        }
                        result.success(true);
                    }
                    default -> { if(!extension.handle(call,result)) result.notImplemented(); }
                }
            } catch(Exception failure) {
                if("playVideo".equals(call.method)) {
                    observe("native_initialization_failed",call.argument("sessionId"),0);
                    if(pending==result){pending=null;activeSession=null;activeUri=null;activePlayerRequest=-1;}
                    activity.stopService(new Intent(activity,PlaybackKeepAliveService.class));
                }
                result.error("RESOLVE_FAILED","播放服务暂时不可用",null);
            }
        });
        PlaybackKeepAliveService.channel=channel;
        com.nuvio.tv.core.network.NetworkWatch.INSTANCE.start(activity);
        com.nuvio.tv.core.network.NetworkWatch.INSTANCE.setOnRestored(()->{ channel.invokeMethod("networkRestored",null); return kotlin.Unit.INSTANCE; });
    }
    // Best-effort observation only. Never infer BACK/error from RESULT_CANCELED.
    private void observe(String event,String session,int resultCode) {
        try {
            Map<String,Object> row=new HashMap<>();
            row.put("event",event);row.put("session",session);
            row.put("nativeTimeMs",System.currentTimeMillis());row.put("resultCode",resultCode);
            channel.invokeMethod("playbackObservation",row);
        } catch(Exception ignored) { /* Diagnostics cannot affect playback. */ }
    }
    boolean onActivityResult(int requestCode,int resultCode,Intent data) {
        if(requestCode!=activePlayerRequest) return false;
        observe("native_activity_return",activeSession,resultCode);
        activePlayerRequest=-1;
        MethodChannel.Result callback=pending; pending=null;
        if(callback!=null) {
            Map<String,Object> result=new HashMap<>();
            // Just Player's official result has no data URI. Bind it to the
            // unique request/session that launched it, never to current UI.
            if(resultCode==Activity.RESULT_OK && data!=null &&
                    "com.mxtech.intent.result.VIEW".equals(data.getAction()) &&
                    (data.getData()==null || Objects.equals(data.getDataString(),activeUri))) {
                result.put("uri",activeUri);
                result.put("completed","playback_completion".equals(data.getStringExtra("end_by")));
                result.put("next",data.getBooleanExtra("ltv_next",false));
                result.put("broken",data.getBooleanExtra("ltv_broken",false));
                result.put("brokenFormat",data.getStringExtra("ltv_broken_format"));
                if(data.hasExtra("position") && data.hasExtra("duration")) {
                    // Official Just Player contract uses integer milliseconds.
                    if(data.getBooleanExtra("ltv_nuvio",false)) {
                        result.put("position",data.getLongExtra("position",-1L)); result.put("duration",data.getLongExtra("duration",-1L));
                    } else {
                        result.put("position",data.getIntExtra("position",-1)); result.put("duration",data.getIntExtra("duration",-1));
                    }
                }
            }
            callback.success(result);
        }
        return true;
    }
    void detach() {
        extension.close();
        attached=false;
        if(activeSession==null && retainedEngine!=null) { retainedEngine.destroy(); retainedEngine=null; }
    }
}
