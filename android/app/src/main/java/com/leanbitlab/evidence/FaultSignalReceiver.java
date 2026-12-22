package com.leanbitlab.evidence;
import android.content.*;
import org.json.JSONObject;
/** Non-exported. Only the Launcher-issued explicit PendingIntent can cross apps. */
public final class FaultSignalReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context,Intent intent){
        String session=intent.getData()==null?null:intent.getData().getPath().replaceFirst("^/","");
        String id=intent.getStringExtra("faultId");
        if(!FaultStore.validSession(session)||!FaultStore.validFault(id))return;
        PendingResult result=goAsync();
        java.util.concurrent.atomic.AtomicBoolean finished=new java.util.concurrent.atomic.AtomicBoolean();
        Runnable finish=()->{if(finished.compareAndSet(false,true))result.finish();};
        FaultStore.get(context).fault(session,id,FaultStore.event("player_fault_signal"),new JSONObject(),"REMOTE_PLAYER_FAULT",finish);
        // Android bounds broadcast lifetime; do not keep a receiver alive for post capture.
        new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(finish,7000);
    }
}
