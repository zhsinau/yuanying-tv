package com.leanbitlab.evidence;
import android.content.*;
import android.database.Cursor;
import android.net.Uri;
import android.os.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.zip.*;
import org.json.*;
/** Shell-only, application-authorized export. No arbitrary paths or writes. */
public final class FaultExportProvider extends ContentProvider {
    private static final java.util.concurrent.atomic.AtomicBoolean busy=new java.util.concurrent.atomic.AtomicBoolean();
    @Override public boolean onCreate(){ try { NuvioDiagnosticExport.startup(getContext().getFilesDir(), getContext().getPackageManager().getPackageInfo(getContext().getPackageName(),0).versionCode); } catch(Exception ignored) {} return true;}
    static boolean sessionExport(String path) { return path!=null && path.startsWith("/nuvio-export/") && NuvioDiagnosticExport.safeSession(path.substring("/nuvio-export/".length())); }
    static void checkParts(int uid,String mode,String path,String query){if(uid!=2000||!"r".equals(mode)||!("/smart-state".equals(path)||"/nuvio-export".equals(path)||sessionExport(path)||"/export".equals(path)||"/passive-export".equals(path)||"/passive-export/1".equals(path)||"/passive-export/2".equals(path))||query!=null)throw new SecurityException("shell-read-only");}
    static void check(int uid,String mode,Uri uri){checkParts(uid,mode,uri.getPath(),uri.getQuery());if(uri.getFragment()!=null)throw new SecurityException("shell-read-only");}
    static byte[] bounded(File root,String name,int limit)throws Exception{
        File file=new File(root,name);
        if(!file.getCanonicalFile().equals(file.getAbsoluteFile())||!file.isFile()||file.length()>limit)throw new IOException("passive-file-unavailable");
        try(InputStream in=new FileInputStream(file);ByteArrayOutputStream out=new ByteArrayOutputStream()){
            byte[] buf=new byte[8192];int n;while((n=in.read(buf))!=-1){if(out.size()+n>limit)throw new IOException("passive-file-limit");out.write(buf,0,n);}return out.toByteArray();
        }
    }
    static String hash(byte[] data)throws Exception{
        byte[] h=MessageDigest.getInstance("SHA-256").digest(data);StringBuilder s=new StringBuilder();for(byte b:h)s.append(String.format(java.util.Locale.ROOT,"%02x",b&255));return s.toString();
    }
    static void exportPassive(File filesDir,OutputStream out)throws Exception{
        exportPassive(filesDir,out,1);
    }
    static void exportPassive(File filesDir,OutputStream out,int capture)throws Exception{
        if(capture!=1&&capture!=2)throw new IOException("passive-capture");
        // Android may expose /data/user/0 through the legitimate /data/data
        // alias. Trust the canonical app root, but reject substituted children.
        File expected=new File(filesDir.getCanonicalFile(),"playback-diagnostic-v1/passive-stage-8227/capture-"+capture);
        File requested=new File(filesDir,"playback-diagnostic-v1/passive-stage-8227/capture-"+capture);
        if(!requested.getCanonicalFile().equals(expected.getAbsoluteFile()))throw new IOException("passive-path");
        File root=expected;
        byte[] seal=bounded(root,"seal.json",16384),data=bounded(root,"data.jsonl",2097152);
        JSONObject m=new JSONObject(new String(seal,StandardCharsets.UTF_8));
        if(m.length()!=8||m.getInt("capture")!=capture)throw new IOException("passive-seal-fields");
        if(m.getInt("schema")!=1||!"SEALED".equals(m.getString("state"))||m.getInt("rejected")!=0||
           !m.getString("session").matches("[a-f0-9]{48}")||m.getLong("bytes")!=data.length||!hash(data).equals(m.getString("sha256")))throw new IOException("passive-seal-invalid");
        int rows=0;JSONObject last=null;
        for(String line:new String(data,StandardCharsets.UTF_8).split("\n")){
            if(line.length()>16384)throw new IOException("passive-row-limit");
            JSONObject row=new JSONObject(line);
            if(row.length()>71||row.getLong("sequence")!=rows||!m.getString("session").equals(row.getString("session"))||!row.getString("event").matches("passive_[a-z_]+"))throw new IOException("passive-row");
            for(java.util.Iterator<String> keys=row.keys();keys.hasNext();){String k=keys.next();Object v=row.get(k);
                if(!k.matches("[A-Za-z][A-Za-z0-9_]{0,62}")||k.toLowerCase(java.util.Locale.ROOT).matches(".*(cookie|token|account|url|uri|password|filename|fid).*"))throw new IOException("passive-field");
                boolean str=v instanceof String&&java.util.Arrays.asList("event","session","kind","phase","reason","coverage","media").contains(k)&&((String)v).matches("[A-Za-z0-9_-]{1,80}");
                if(k.equals("media")&&(!(v instanceof String)||!((String)v).matches("[a-f0-9]{24}")))throw new IOException("passive-media");
                if(!(v instanceof Integer||v instanceof Long||v instanceof Boolean||str))throw new IOException("passive-value");
            }
            if(rows==0&&!"passive_begin".equals(row.getString("event")))throw new IOException("passive-begin");rows++;last=row;
        }
        if(rows!=m.getInt("rows")||last==null||!"passive_stop".equals(last.getString("event"))||last.getLong("outputRows")!=rows-1)throw new IOException("passive-end");
        // Export only bounded immutable snapshots; partial/concurrent seals fail.
        if(!java.util.Arrays.equals(seal,bounded(root,"seal.json",16384))||!java.util.Arrays.equals(data,bounded(root,"data.jsonl",2097152)))throw new IOException("passive-changed");
        JSONArray listed=new JSONArray();String[] names={"data.jsonl","seal.json"};byte[][] contents={data,seal};
        for(int i=0;i<2;i++)listed.put(new JSONObject().put("path",names[i]).put("bytes",contents[i].length).put("sha256",hash(contents[i])));
        byte[] manifest=new JSONObject().put("schema",1).put("kind","PASSIVE_ISOLATED_V1").put("capture",capture).put("files",listed).toString().getBytes(StandardCharsets.UTF_8);
        ZipOutputStream zip=new ZipOutputStream(out);
        for(int i=0;i<3;i++){zip.putNextEntry(new ZipEntry(i<2?names[i]:"manifest.json"));zip.write(i<2?contents[i]:manifest);zip.closeEntry();}zip.finish();zip.flush();
    }
    @Override public ParcelFileDescriptor openFile(Uri uri,String mode)throws FileNotFoundException{
        check(Binder.getCallingUid(),mode,uri);
        if(!busy.compareAndSet(false,true))throw new FileNotFoundException("export-busy");
        final boolean passive=uri.getPath().startsWith("/passive-export");final int capture="/passive-export/2".equals(uri.getPath())?2:1;
        try{ParcelFileDescriptor[] pipe=ParcelFileDescriptor.createReliablePipe();new Thread(()->{try(OutputStream out=new ParcelFileDescriptor.AutoCloseOutputStream(pipe[1])){if("/smart-state".equals(uri.getPath()))SmartStateExport.export(getContext(),out);else if("/nuvio-export".equals(uri.getPath())||sessionExport(uri.getPath()))NuvioDiagnosticExport.export(getContext().getFilesDir(),out,sessionExport(uri.getPath())?uri.getPath().substring("/nuvio-export/".length()):null);else if(passive)exportPassive(getContext().getFilesDir(),out,capture);else FaultStore.get(getContext()).export(out);}catch(Exception e){android.util.Log.w("LtvSmartExport",e.getClass().getSimpleName()+":"+(e.getStackTrace().length>0?e.getStackTrace()[0].getClassName()+":"+e.getStackTrace()[0].getLineNumber():"unknown"));try{pipe[1].closeWithError("evidence-export-failed");}catch(Exception ignored){}}finally{busy.set(false);}},"ltv-evidence-export").start();return pipe[0];}catch(IOException e){busy.set(false);throw new FileNotFoundException("export-failed");}
    }
    @Override public String getType(Uri uri){return "application/zip";}
    @Override public Cursor query(Uri u,String[] p,String s,String[] a,String o){throw new SecurityException("read-export-only");}
    @Override public Uri insert(Uri u,ContentValues v){throw new SecurityException("read-only");}
    @Override public int delete(Uri u,String s,String[] a){throw new SecurityException("read-only");}
    @Override public int update(Uri u,ContentValues v,String s,String[] a){throw new SecurityException("read-only");}
}
