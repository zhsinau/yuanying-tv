package com.leanbitlab.evidence;

import android.content.Context;
import android.os.SystemClock;
import android.util.AtomicFile;
import org.json.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicLong;
import java.util.zip.*;

/** Private, bounded, best-effort evidence. No account data, arbitrary messages or URIs. */
public final class FaultStore {
    private static final java.util.regex.Pattern SESSION_ID=java.util.regex.Pattern.compile("[a-f0-9]{16,64}"), FAULT_ID=java.util.regex.Pattern.compile("[a-f0-9]{32}"), EVENT_NAME=java.util.regex.Pattern.compile("[A-Za-z0-9_]{1,80}"), FIELD_NAME=java.util.regex.Pattern.compile("[A-Za-z][A-Za-z0-9_]{0,63}"), PRIVATE_FIELD=java.util.regex.Pattern.compile(".*(cookie|token|authorization|url|uri|password|filename|account).*"), ENUM_TEXT=java.util.regex.Pattern.compile("[A-Za-z0-9_.-]{1,80}"), FRAME_TEXT=java.util.regex.Pattern.compile("[A-Za-z0-9_.$<>:-]{1,180}"), CLASSIFICATION=java.util.regex.Pattern.compile("[A-Z0-9_]{1,80}");
    public static final int SEGMENT=512*1024, MAX_FAULTS=6, MAX_SESSIONS=4;
    private static FaultStore singleton;
    public static synchronized FaultStore get(Context context) {
        if(singleton==null) {
            String version="UNKNOWN";
            try {android.content.pm.PackageInfo i=context.getPackageManager().getPackageInfo(context.getPackageName(),0);version=i.versionName+":"+i.versionCode;}catch(Exception ignored){}
            singleton=new FaultStore(new File(context.getFilesDir(),"ltv-evidence"),context.getPackageName(),version);
        }
        return singleton;
    }
    public final File root;
    private final String owner, version, run=UUID.randomUUID().toString();
    private final long postMillis;
    private final ArrayBlockingQueue<Runnable> regular=new ArrayBlockingQueue<>(128), urgent=new ArrayBlockingQueue<>(8);
    private final Semaphore wake=new Semaphore(0);
    private final AtomicLong dropped=new AtomicLong(), criticalDropped=new AtomicLong(), writeFailures=new AtomicLong();
    private final Map<String,ScheduledFuture<?>> deadlines=new HashMap<>();
    private final ScheduledThreadPoolExecutor timer=newTimer();
    private static ScheduledThreadPoolExecutor newTimer(){ScheduledThreadPoolExecutor executor=new ScheduledThreadPoolExecutor(1,r->{Thread t=new Thread(r,"ltv-evidence-deadline");t.setDaemon(true);return t;});executor.setRemoveOnCancelPolicy(true);return executor;}
    private volatile boolean stopped;
    public FaultStore(File root,String owner,String version) {
        this(root,owner,version,60000);
    }
    FaultStore(File root,String owner,String version,long postMillis) {
        this.root=root;this.owner=owner;this.version=version;this.postMillis=postMillis;
        Thread t=new Thread(()->{while(!stopped){try{wake.acquire();Runnable r=urgent.poll();if(r==null)r=regular.poll();if(r!=null)r.run();}catch(Exception ignored){writeFailures.incrementAndGet();}}},"ltv-evidence-writer");t.setDaemon(true);t.setPriority(Thread.MIN_PRIORITY);t.start();
    }
    public static boolean validSession(String s){return s!=null&&SESSION_ID.matcher(s).matches();}
    public static boolean validFault(String s){return s!=null&&FAULT_ID.matcher(s).matches();}
    private void submit(Runnable r,boolean critical){if(!(critical?urgent:regular).offer(r)){(critical?criticalDropped:dropped).incrementAndGet();}else wake.release();}
    public void record(String session,JSONObject row){
        if(!validSession(session))return;
        final JSONObject snapshot=snapshot(row); if(snapshot==null)return;
        submit(()->{try {JSONObject safe=sanitize(snapshot);if(safe!=null)append(session,safe);}catch(Exception ignored){writeFailures.incrementAndGet();}},false);
    }
    /** Immutable bounded producer copy; validation and serialization stay on writer. */
    private static JSONObject snapshot(JSONObject row){
        JSONObject out=new JSONObject();try{String event=row.optString("event");if(event.isEmpty()||event.length()>80)return null;Iterator<String> keys=row.keys();int count=0;
            while(keys.hasNext()&&count++<80){String key=keys.next();if(key.length()>64)continue;Object value=row.opt(key);
                if(value instanceof Boolean||value instanceof Integer||value instanceof Long||value instanceof Short||value instanceof Byte||value instanceof Float||value instanceof Double)out.put(key,value);
                else if(value instanceof String&&((String)value).length()<=180)out.put(key,value);
                else if(key.equals("stackFrames")&&value instanceof JSONArray){JSONArray copy=new JSONArray();for(int i=0;i<Math.min(32,((JSONArray)value).length());i++){Object frame=((JSONArray)value).opt(i);if(frame instanceof String&&((String)frame).length()<=180)copy.put(frame);}out.put(key,copy);}
            }return out;
        }catch(Exception ignored){return null;}
    }
    public static JSONObject event(String event){JSONObject r=new JSONObject();try{r.put("event",event);r.put("time",System.currentTimeMillis());r.put("uptimeMs",SystemClock.elapsedRealtime());}catch(Exception ignored){}return r;}
    private static final Set<String> TEXT=new HashSet<>(Arrays.asList("event","session","state","reason","kind","phase","blockPhase","errorClass","classification","coverage","action"));
    public static JSONObject sanitize(JSONObject row){
        JSONObject out=new JSONObject();try {
            if(!EVENT_NAME.matcher(row.optString("event")).matches())return null;
            Iterator<String> keys=row.keys();int count=0;
            while(keys.hasNext()&&count++<80){String k=keys.next();Object v=row.opt(k);
                if(FIELD_NAME.matcher(k).matches() && !PRIVATE_FIELD.matcher(k.toLowerCase(Locale.ROOT)).matches()) {
                    if(v instanceof Number||v instanceof Boolean)out.put(k,v);
                    else if(TEXT.contains(k)&&v instanceof String&&ENUM_TEXT.matcher((String)v).matches())out.put(k,v);
                    else if(k.equals("stackFrames")&&v instanceof JSONArray){JSONArray frames=new JSONArray();for(int i=0;i<Math.min(32,((JSONArray)v).length());i++){String f=((JSONArray)v).optString(i);if(FRAME_TEXT.matcher(f).matches())frames.put(f);}out.put(k,frames);}
                }
            }
            if(!out.has("time"))out.put("time",System.currentTimeMillis());out.put("persistedUptimeMs",SystemClock.elapsedRealtime());
        }catch(Exception ignored){return null;}return out;
    }
    public static JSONObject exception(Throwable error){
        JSONObject result=new JSONObject();JSONArray chain=new JSONArray();Set<Throwable> visited=Collections.newSetFromMap(new IdentityHashMap<>());int depth=0;
        try {while(error!=null&&depth++<12&&visited.add(error)){JSONObject cause=new JSONObject();cause.put("class",error.getClass().getName());JSONArray stack=new JSONArray();StackTraceElement[] frames=error.getStackTrace();for(int i=0;i<Math.min(frames.length,48);i++){StackTraceElement f=frames[i];String name=f.getClassName()+"."+f.getMethodName()+":"+f.getLineNumber();stack.put(FRAME_TEXT.matcher(name).matches()?name:"FRAME_REDACTED");}cause.put("frames",stack);cause.put("framesTotal",frames.length);cause.put("framesTruncated",frames.length>48);cause.put("suppressedCount",error.getSuppressed().length);chain.put(cause);error=error.getCause();}result.put("chain",chain);result.put("chainTruncated",error!=null);result.put("messagesOmittedForPrivacy",true);result.put("suppressedChainsOmitted",true);}catch(Throwable ignored){try{result.put("captureFailed",true);}catch(Exception unused){}}
        return result;
    }
    private File session(String s){return new File(new File(root,"sessions"),s);}
    private File faults(){return new File(root,"faults");}
    private static byte[] bytes(String s){return s.getBytes(StandardCharsets.UTF_8);}
    private static void atomic(File file,String text)throws IOException{
        if(android.os.Build.VERSION.SDK_INT>=26){
            file.getParentFile().mkdirs();File temporary=new File(file.getPath()+".new");
            try(FileOutputStream out=new FileOutputStream(temporary)){out.write(bytes(text));out.getFD().sync();}
            try{java.nio.file.Files.move(temporary.toPath(),file.toPath(),java.nio.file.StandardCopyOption.REPLACE_EXISTING,java.nio.file.StandardCopyOption.ATOMIC_MOVE);}
            catch(java.nio.file.AtomicMoveNotSupportedException e){java.nio.file.Files.move(temporary.toPath(),file.toPath(),java.nio.file.StandardCopyOption.REPLACE_EXISTING);}
            return;
        }
        file.getParentFile().mkdirs();AtomicFile a=new AtomicFile(file);FileOutputStream out=null;
        try{out=a.startWrite();out.write(bytes(text));out.getFD().sync();a.finishWrite(out);}catch(IOException e){if(out!=null)a.failWrite(out);throw e;}
    }
    private static JSONObject readJson(File f){try{return new JSONObject(new String(read(f,256*1024),StandardCharsets.UTF_8));}catch(Exception e){return new JSONObject();}}
    private static byte[] read(File f,int max)throws IOException{try(InputStream in=new FileInputStream(f);ByteArrayOutputStream out=new ByteArrayOutputStream()){byte[] b=new byte[8192];int n;while((n=in.read(b))>0){if(out.size()+n>max)throw new IOException("bounded-file");out.write(b,0,n);}return out.toByteArray();}}
    private void append(String id,JSONObject row)throws Exception {
        File dir=session(id);dir.mkdirs();prune(new File(root,"sessions"),MAX_SESSIONS,dir.getName());
        JSONObject marker=readJson(new File(dir,"session.json"));if(!marker.has("session")){marker.put("session",id);marker.put("startedMs",row.getLong("time"));marker.put("owner",owner);marker.put("version",version);marker.put("run",run);marker.put("closed",false);}
        marker.put("lastMs",row.getLong("time"));marker.put("events",marker.optLong("events")+1);
        if(row.optString("event").matches("session_close|activity_finish"))marker.put("closed",true);
        marker.put("dropped",dropped.get());marker.put("criticalDropped",criticalDropped.get());marker.put("writeFailures",writeFailures.get());
        File current=new File(dir,"context-0.jsonl");byte[] b=bytes(row.toString()+"\n");
        if(b.length>16*1024){dropped.incrementAndGet();return;}
        if(current.length()+b.length>SEGMENT){File old=new File(dir,"context-1.jsonl");if(old.exists())old.delete();if(current.exists())current.renameTo(old);marker.put("rotations",marker.optLong("rotations")+1);}
        try(FileOutputStream out=new FileOutputStream(current,true)){out.write(b);out.getFD().sync();}
        atomic(new File(dir,"session.json"),marker.toString());
        File[] fs=faults().listFiles(File::isDirectory);if(fs!=null)for(File fault:fs){JSONObject meta=readJson(new File(fault,"fault.json"));if(!id.equals(meta.optString("session"))||!meta.optString("postState").equals("COLLECTING"))continue;
            long time=row.optLong("time");if(time<=meta.optLong("faultMs")+postMillis){File post=new File(fault,"after.jsonl");if(post.length()+b.length<=SEGMENT){try(FileOutputStream out=new FileOutputStream(post,true)){out.write(b);out.getFD().sync();}}else {meta.put("postTruncated",true);atomic(new File(fault,"fault.json"),meta.toString());}}
        }
    }
    public String fault(String session,JSONObject state,Throwable error,String classification,Runnable afterSaved){
        String id=UUID.randomUUID().toString().replace("-","");fault(session,id,state,exception(error),classification,afterSaved);return id;
    }
    public void fault(String session,String id,JSONObject state,JSONObject exception,String classification,Runnable afterSaved){
        if(!validSession(session)||!validFault(id))return;
        final long now=System.currentTimeMillis();final JSONObject safe=sanitize(state);
        submit(()->{try{freeze(session,id,now,safe==null?event("fault_state_missing"):safe,exception,classification);if(afterSaved!=null)afterSaved.run();}catch(Exception ignored){writeFailures.incrementAndGet();}},true);
    }
    private void freeze(String session,String id,long now,JSONObject state,JSONObject exception,String classification)throws Exception{
        File dir=new File(faults(),id);if(dir.exists())return;dir.mkdirs();prune(faults(),MAX_FAULTS,id);
        JSONObject meta=new JSONObject();meta.put("schema",1);meta.put("faultId",id);meta.put("session",session);meta.put("owner",owner);meta.put("version",version);meta.put("run",run);meta.put("faultMs",now);meta.put("windowStartMs",now-300000);meta.put("windowEndMs",now+postMillis);meta.put("classification",CLASSIFICATION.matcher(classification).matches()?classification:"UNKNOWN");meta.put("state",state);meta.put("exception",exception);meta.put("postState","COLLECTING");meta.put("dropped",dropped.get());meta.put("criticalDropped",criticalDropped.get());meta.put("writeFailures",writeFailures.get());meta.put("proxyBlockCoverage",owner.contains("justplayer")?"NOT_THIS_APP":"AGGREGATED_WITH_BOUNDED_SAMPLES");
        // Durable key exception first; a later snapshot failure must not erase it.
        atomic(new File(dir,"fault.json"),meta.toString());
        List<String> lines=new ArrayList<>();long first=now;int malformed=0,size=0;
        for(int n=1;n>=0;n--){File f=new File(session(session),"context-"+n+".jsonl");if(!f.exists())continue;try(BufferedReader in=new BufferedReader(new InputStreamReader(new FileInputStream(f),StandardCharsets.UTF_8))){String line;while((line=in.readLine())!=null){try{JSONObject r=new JSONObject(line);long t=r.optLong("time");if(t>=now-300000&&t<=now){int len=bytes(line+"\n").length;while(size+len>SEGMENT&&!lines.isEmpty())size-=bytes(lines.remove(0)+"\n").length;lines.add(line);size+=len;first=Math.min(first,t);}}catch(Exception ignored){malformed++;}}}}
        StringBuilder before=new StringBuilder();for(String line:lines)before.append(line).append('\n');
        atomic(new File(dir,"before.jsonl"),before.toString());atomic(new File(dir,"after.jsonl"),"");
        meta.put("preEvents",lines.size());meta.put("preFirstMs",lines.isEmpty()?JSONObject.NULL:new JSONObject(lines.get(0)).optLong("time"));meta.put("preMalformed",malformed);meta.put("preWindowTruncated",!lines.isEmpty()&&new JSONObject(lines.get(0)).optLong("time")>now-295000);meta.put("preWindowAvailableMs",lines.isEmpty()?0:now-new JSONObject(lines.get(0)).optLong("time"));atomic(new File(dir,"fault.json"),meta.toString());
        prune(faults(),MAX_FAULTS,id);
        Iterator<Map.Entry<String,ScheduledFuture<?>>> pending=deadlines.entrySet().iterator();while(pending.hasNext()){Map.Entry<String,ScheduledFuture<?>> d=pending.next();if(!new File(faults(),d.getKey()).exists()){d.getValue().cancel(false);pending.remove();}}
        deadlines.put(id,timer.schedule(()->submit(()->{try{JSONObject m=readJson(new File(dir,"fault.json"));if(!m.has("faultId"))return;m.put("postState","WINDOW_ELAPSED");m.put("postEndMs",System.currentTimeMillis());m.put("droppedAtEnd",dropped.get());m.put("writeFailuresAtEnd",writeFailures.get());atomic(new File(dir,"fault.json"),m.toString());deadlines.remove(id);}catch(Exception ignored){writeFailures.incrementAndGet();}},true),postMillis,TimeUnit.MILLISECONDS));
    }
    private static void prune(File parent,int limit,String keep){File[] ds=parent.listFiles(File::isDirectory);if(ds==null||ds.length<=limit)return;Arrays.sort(ds,Comparator.comparingLong(File::lastModified));int remaining=ds.length;for(File d:ds){if(remaining<=limit)break;if(!d.getName().equals(keep)){delete(d);remaining--;}}}
    private static void delete(File f){File[] cs=f.listFiles();if(cs!=null)for(File c:cs)delete(c);f.delete();}
    public void awaitIdle()throws Exception{for(int i=0;i<100;i++){CountDownLatch l=new CountDownLatch(1);Runnable barrier=new Runnable(){public void run(){if(!urgent.isEmpty()){submit(this,false);return;}l.countDown();}};submit(barrier,false);if(l.await(1,TimeUnit.SECONDS)&&regular.isEmpty()&&urgent.isEmpty())return;}throw new IOException("writer-not-idle");}
    public void stopForTest()throws Exception{awaitIdle();stopped=true;wake.release();timer.shutdownNow();}
    public synchronized void export(OutputStream destination)throws Exception {
        JSONObject manifest=new JSONObject();manifest.put("schema",1);manifest.put("owner",owner);manifest.put("version",version);manifest.put("exportMs",System.currentTimeMillis());manifest.put("droppedThisProcess",dropped.get());manifest.put("criticalDroppedThisProcess",criticalDropped.get());manifest.put("writeFailuresThisProcess",writeFailures.get());manifest.put("contextFormat","KEY_EVENTS_AND_AGGREGATED_BLOCKS");JSONArray files=new JSONArray(),sessions=new JSONArray();
        try(ZipOutputStream zip=new ZipOutputStream(destination)){
            for(String group:Arrays.asList("faults","sessions")){File[] dirs=new File(root,group).listFiles(File::isDirectory);if(dirs==null)continue;Arrays.sort(dirs,Comparator.comparing(File::getName));int count=0;for(File dir:dirs){if(count++>=(group.equals("faults")?MAX_FAULTS:MAX_SESSIONS))break;if(!validSession(dir.getName()))continue;
                List<String> names=group.equals("faults")?Arrays.asList("fault.json","before.jsonl","after.jsonl"):Arrays.asList("session.json","context-1.jsonl","context-0.jsonl");
                Map<String,byte[]> snapshot=new LinkedHashMap<>();for(String name:names){File f=new File(dir,name);if(!f.exists())continue;try{snapshot.put(name,read(f,SEGMENT+65536));}catch(Exception e){files.put(new JSONObject().put("path",group+"/"+dir.getName()+"/"+name).put("readFailed",true));}}
                for(Map.Entry<String,byte[]> entry:snapshot.entrySet()){
                    String name=entry.getKey();byte[] b=entry.getValue();
                    if(name.equals("fault.json")){JSONObject m=new JSONObject(new String(b,StandardCharsets.UTF_8));if(m.optString("postState").equals("COLLECTING")&&!run.equals(m.optString("run")))m.put("postState","INTERRUPTED_OR_PROCESS_RESTART");
                        JSONObject before=contextStats(snapshot.get("before.jsonl")),after=contextStats(snapshot.get("after.jsonl"));m.put("beforeCoverage",before);m.put("afterCoverage",after);m.put("exportEventCount",before.optLong("records")+after.optLong("records"));JSONArray missing=new JSONArray();for(String required:Arrays.asList("before.jsonl","after.jsonl"))if(!snapshot.containsKey(required))missing.put(required);m.put("missingFiles",missing);m.put("snapshotAtomic",false);b=bytes(m.toString());}
                    if(name.equals("session.json")){JSONObject m=new JSONObject(new String(b,StandardCharsets.UTF_8));m.put("status",m.optBoolean("closed")?"CLOSED":"NOT_CLOSED_UNKNOWN_CAUSE");sessions.put(m);}
                    String path=group+"/"+dir.getName()+"/"+name;zip.putNextEntry(new ZipEntry(path));zip.write(b);zip.closeEntry();files.put(new JSONObject().put("path",path).put("bytes",b.length).put("sha256",hex(MessageDigest.getInstance("SHA-256").digest(b))));
                }
            }}
            manifest.put("files",files);manifest.put("sessions",sessions);manifest.put("snapshotAtomic",false);manifest.put("missingEvidenceMustBeChecked",true);zip.putNextEntry(new ZipEntry("manifest.json"));zip.write(bytes(manifest.toString()));zip.closeEntry();
        }
    }
    private static JSONObject contextStats(byte[] bytes)throws Exception {
        JSONObject result=new JSONObject();if(bytes==null)return result.put("missing",true);
        int records=0,malformed=0;long first=Long.MAX_VALUE,last=0,relayDropped=0,sendFailures=0;
        for(String line:new String(bytes,StandardCharsets.UTF_8).split("\n")){if(line.isEmpty())continue;try{JSONObject row=new JSONObject(line);long t=row.getLong("time");records++;first=Math.min(first,t);last=Math.max(last,t);relayDropped=Math.max(relayDropped,row.optLong("relayDropped"));sendFailures=Math.max(sendFailures,row.optLong("relaySendFailures"));}catch(Exception ignored){malformed++;}}
        return result.put("records",records).put("malformedRecords",malformed).put("firstMs",records==0?JSONObject.NULL:first).put("lastMs",records==0?JSONObject.NULL:last).put("relayDropped",relayDropped).put("relaySendFailures",sendFailures);
    }
    private static String hex(byte[] data){StringBuilder out=new StringBuilder();for(byte b:data)out.append(String.format(Locale.ROOT,"%02x",b));return out.toString();}
}
