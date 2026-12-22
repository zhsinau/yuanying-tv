package com.leanbitlab.evidence;
import android.content.Context;
import org.json.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;

/** Fixed shell-read endpoint: explicit metadata projection, never cookies, URLs or arbitrary paths. */
final class SmartStateExport {
 static String hash(String v)throws Exception{byte[] b=MessageDigest.getInstance("SHA-256").digest(v.getBytes(StandardCharsets.UTF_8));StringBuilder s=new StringBuilder();for(byte x:b)s.append(String.format("%02x",x&255));return s.substring(0,20);}
 static JSONObject fields(JSONObject x,String...keys)throws Exception{
  JSONObject o=new JSONObject();if(x==null)return o;
  for(String k:keys)if(x.has(k)){Object v=x.get(k);if(v instanceof String){String t=(String)v;
   if(Arrays.asList("file","source","id","account","sourceIdentity","savedFid","scopeFid").contains(k))v=hash(t);else v=t.replaceAll("https?://[^\\s]+","[URL]").substring(0,Math.min(t.replaceAll("https?://[^\\s]+","[URL]").length(),500));}
   if(v instanceof Number||v instanceof Boolean||v instanceof String||v==JSONObject.NULL)o.put(k,v);
  }return o;
 }
 static JSONObject ids(JSONObject m)throws Exception{JSONObject o=new JSONObject();if(m!=null)for(Iterator<String> i=m.keys();i.hasNext();){String k=i.next();o.put(k,hash(m.optString(k)));}return o;}
 static JSONObject slots(JSONObject m)throws Exception{JSONObject o=new JSONObject();if(m!=null)for(Iterator<String> i=m.keys();i.hasNext();){String k=i.next();o.put(hash(k),m.optString(k));}return o;}
 static JSONObject file(JSONObject f)throws Exception{return fields(f,"id","name","size","videoWidth","videoHeight","duration","accountOwned");}
 static void export(Context context,OutputStream out)throws Exception{
  JSONObject result=new JSONObject();JSONArray plans=new JSONArray(),bindings=new JSONArray(),receipts=new JSONArray();int read=0;long bytes=0;boolean limited=false;
  File dir=new File(context.getFilesDir().getCanonicalFile(),"resource-discovery-v2");File[] files=dir.listFiles((d,n)->n.endsWith(".json"));
  if(files!=null){Arrays.sort(files,Comparator.comparingLong(File::lastModified).reversed());for(File f:files){
   if(++read>512||bytes+f.length()>32*1024*1024){limited=true;break;}if(f.length()>8*1024*1024)continue;bytes+=f.length();
   try {JSONObject d=new JSONObject(new String(FaultExportProvider.bounded(dir,f.getName(),8*1024*1024),StandardCharsets.UTF_8));if(d.has("movieKey")&&(d.has("saveTask")||d.has("unarchiveTask")))receipts.put(fields(d,"movieKey","sourceIdentity","savedFid","scopeFid","saveTask","unarchiveTask","state","recoveryState"));if(!d.has("plan")||!d.has("candidates"))continue;
    JSONObject p=d.getJSONObject("plan"),row=new JSONObject();row.put("plan",fields(p,"content","account","revision","target","cancelled"));row.put("watch",fields(p.optJSONObject("watch"),"activeMs","confirmed"));
    row.put("inputs",ids(p.optJSONObject("inputs")));row.put("mediaIds",ids(p.optJSONObject("media")));row.put("selected",ids(d.optJSONObject("chosen")));row.put("tasks",p.optJSONObject("tasks"));
    row.put("quarantine",d.optJSONObject("quarantine"));row.put("discovery",fields(d,"discoveryComplete","checked"));JSONArray candidates=new JSONArray();JSONArray cs=d.getJSONArray("candidates");
    for(int i=0;i<cs.length();i++)candidates.put(fields(cs.getJSONObject(i),"source","file","slot","label","bytes","width","seconds","codec","zip","complete","state","identityValid"));row.put("candidates",candidates);
    JSONObject media=new JSONObject(),ms=d.optJSONObject("media");if(ms!=null)for(Iterator<String> i=ms.keys();i.hasNext();){String k=i.next();media.put(k,file(ms.getJSONObject(k)));}row.put("media",media);plans.put(row);
   }catch(JSONException ignored){}
  }}
  for(Map.Entry<String,?> e:context.getSharedPreferences("FlutterSharedPreferences",0).getAll().entrySet())if(e.getKey().startsWith("flutter.serial.bindings.v1:")){
   try{JSONArray bs=new JSONArray(String.valueOf(e.getValue()));for(int i=0;i<bs.length();i++){JSONObject b=bs.getJSONObject(i),row=fields(b,"contentKey","kind","active","confirmed","accountScope");row.put("preparedSlots",slots(b.optJSONObject("preparedSlots")));JSONArray snapshot=new JSONArray(),ss=b.optJSONArray("snapshot");if(ss!=null)for(int j=0;j<ss.length();j++){JSONObject r=ss.getJSONObject(j);snapshot.put(file(r.optJSONObject("file")!=null?r.optJSONObject("file"):r));}row.put("snapshot",snapshot);bindings.put(row);}}catch(JSONException ignored){}
  }
  result.put("schema",1);result.put("snapshotAtomic",false);result.put("exportMs",System.currentTimeMillis());result.put("boundedPartial",limited);result.put("plans",plans);result.put("bindings",bindings);result.put("receipts",receipts);out.write(result.toString().getBytes(StandardCharsets.UTF_8));
 }
}
