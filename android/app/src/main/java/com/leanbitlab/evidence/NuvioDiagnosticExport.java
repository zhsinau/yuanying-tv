package com.leanbitlab.evidence;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.zip.*;
import org.json.*;

/** Fixed diagnostic directory only. Never exports media, preferences or authentication storage. */
public final class NuvioDiagnosticExport {
    public static final long FILE_LIMIT = 16L * 1024 * 1024;
    public static final long EXPORT_LIMIT = 320L * 1024 * 1024;
    public static final int MAX_FILES = 96, LINE_LIMIT = 128 * 1024;
    public static final int DETAIL_PARTS = 16;
    public static final long DIRECTORY_LIMIT = 1024L * 1024 * 1024, FREE_RESERVE = 256L * 1024 * 1024;
    public static final long SESSION_LIMIT = (DETAIL_PARTS + 2L) * FILE_LIMIT;
    public static boolean safeSession(String id) { return id != null && id.matches("[A-Za-z0-9_-]{1,64}"); }
    /** Admission is conservative, never removes history. Actual app storage must still be checked on device. */
    public static boolean storageReady(long usable, long directoryBytes, long remaining) {
        return remaining >= 0 && usable >= FREE_RESERVE + remaining && directoryBytes <= DIRECTORY_LIMIT - remaining;
    }
    public static long directoryBytes(File root) {
        long bytes=0; File[] files=root.listFiles();
        if(files!=null) for(File file:files) if(file.isFile()) bytes+=file.length();
        return bytes;
    }
    public static boolean safeName(String name) { return name.matches("[A-Za-z0-9_-]{1,96}\\.http\\.jsonl"); }
    public static boolean sensitiveKey(String key) {
        return key.toLowerCase(Locale.ROOT).matches(".*(cookie|token|authorization|password|secret|url|uri|filename|account).*" );
    }
    private static Object clean(Object value, int depth) throws JSONException {
        if (depth > 16) return "[DEPTH_LIMIT]";
        if (value instanceof JSONObject) {
            JSONObject out = new JSONObject(), object = (JSONObject)value;
            for (Iterator<String> keys=object.keys(); keys.hasNext();) {
                String key=keys.next();
                if (!sensitiveKey(key)) out.put(key,clean(object.get(key),depth+1));
            }
            return out;
        }
        if (value instanceof JSONArray) {
            JSONArray out=new JSONArray(), array=(JSONArray)value;
            for(int i=0;i<array.length();i++) out.put(clean(array.get(i),depth+1));
            return out;
        }
        if (value instanceof String) {
            String s=(String)value;
            if(s.matches("(?is).*(https?://|bearer\\s|cookie\\s*[:=]|token\\s*[:=]).*")) return "[REDACTED]";
        }
        return value;
    }
    /** Append refuses growth beyond the cap; existing/historical files are never removed. */
    public static synchronized boolean append(File file, String line) {
        try {
            byte[] data=(line+"\n").getBytes(StandardCharsets.UTF_8);
            if(!safeName(file.getName()) || !file.getCanonicalFile().equals(file.getAbsoluteFile()) ||
                data.length>LINE_LIMIT || file.length()>FILE_LIMIT-data.length ||
                file.getParentFile().getUsableSpace()<FREE_RESERVE+data.length ||
                directoryBytes(file.getParentFile())>DIRECTORY_LIMIT-data.length) return false;
            // Repair only an interrupted trailing record of this same append target.
            try(RandomAccessFile out=new RandomAccessFile(file,"rw")) {
                long end=out.length();
                if(end>0) { out.seek(end-1); if(out.read()!='\n') {
                    long start=Math.max(0,end-LINE_LIMIT); out.seek(start);
                    byte[] tail=new byte[(int)(end-start)]; out.readFully(tail);
                    int i=tail.length-1; while(i>=0 && tail[i]!='\n') i--;
                    if(i<0 && start>0) return false;
                    end=start+i+1; out.setLength(end);
                } }
                out.seek(end);
                try { out.write(data); } catch(IOException failure) { out.setLength(end); throw failure; }
            }
            return true;
        } catch(Exception ignored) { return false; }
    }
    public static void startup(File filesDir, long version) {
        try {
            File root=new File(filesDir.getCanonicalFile(),"nuvio-metrics");
            if(!root.getCanonicalFile().equals(root.getAbsoluteFile())) return;
            if(!root.isDirectory() && !root.mkdirs()) return;
            append(new File(root,"startup.http.jsonl"),new JSONObject().put("event","diagnostics_ready")
                .put("version",version).put("atEpochMs",System.currentTimeMillis()).toString());
        } catch(Exception ignored) {}
    }
    public static void export(File filesDir, OutputStream destination) throws Exception {
        export(filesDir,destination,null);
    }
    public static void export(File filesDir, OutputStream destination, String session) throws Exception {
        if(session!=null && !safeSession(session)) throw new IOException("diagnostic-session");
        File root=new File(filesDir.getCanonicalFile(),"nuvio-metrics");
        if(!root.getCanonicalFile().equals(root.getAbsoluteFile())) throw new IOException("diagnostic-path");
        File[] candidates=root.listFiles(f -> safeName(f.getName()) && f.isFile() && (session==null ||
            f.getName().equals(session+".http.jsonl") || f.getName().equals(session+"-memory.http.jsonl") ||
            f.getName().equals(session+"-video.http.jsonl") || f.getName().equals(session+"-anomaly.http.jsonl") ||
            f.getName().matches(java.util.regex.Pattern.quote(session)+"(?:-memory)?-p4-[0-9]+\\.http\\.jsonl")));
        if(candidates==null) candidates=new File[0];
        Arrays.sort(candidates,Comparator.comparingLong(File::lastModified).reversed().thenComparing(File::getName));
        JSONArray listed=new JSONArray(); long total=0; int skipped=0, rejected=0;
        ZipOutputStream zip=new ZipOutputStream(destination);
        for(File file:candidates) {
            if(listed.length()>=MAX_FILES || file.length()>FILE_LIMIT || !file.getCanonicalFile().equals(file.getAbsoluteFile())) { skipped++; continue; }
            long sourceBytes=file.length(), written=0; int rows=0, fileRejected=0; boolean truncated=false;
            long firstSequence=-1,lastSequence=-1; double firstMs=-1,lastMs=-1; boolean partial=false;
            zip.putNextEntry(new ZipEntry(file.getName()));
            // Bound input too: a live writer cannot extend this export indefinitely.
            try(InputStream limited=new FilterInputStream(new FileInputStream(file)) {
                long remaining=sourceBytes;
                @Override public int read() throws IOException { if(remaining<=0)return -1; int n=super.read(); if(n>=0)remaining--; return n; }
                @Override public int read(byte[] b,int off,int len)throws IOException { if(remaining<=0)return -1; int n=in.read(b,off,(int)Math.min(len,remaining));if(n>0)remaining-=n;return n; }
            }; Reader reader=new BufferedReader(new InputStreamReader(limited,StandardCharsets.UTF_8))) {
                StringBuilder line=new StringBuilder(); boolean oversized=false; int ch;
                while((ch=reader.read())!=-1) {
                    if(ch!='\n') { if(line.length()<LINE_LIMIT) line.append((char)ch); else oversized=true; continue; }
                    if(oversized) { rejected++; fileRejected++; line.setLength(0); oversized=false; continue; }
                    try {
                        JSONObject object=(JSONObject)clean(new JSONObject(line.toString()),0);
                        byte[] row=(object.toString()+"\n").getBytes(StandardCharsets.UTF_8);
                        if(total+row.length>EXPORT_LIMIT) { truncated=true; break; }
                        zip.write(row); total+=row.length; written+=row.length; rows++;
                        if(object.has("diagnosticRow")) { long seq=object.optLong("diagnosticRow",-1); if(firstSequence<0)firstSequence=seq;lastSequence=seq; }
                        if(object.has("elapsedMs")) { double ms=object.optDouble("elapsedMs",-1);if(firstMs<0)firstMs=ms;lastMs=ms; }
                    } catch(JSONException invalid) { rejected++; fileRejected++; }
                    line.setLength(0);
                }
                partial=line.length()>0 || oversized;
            }
            zip.closeEntry();
            listed.put(new JSONObject().put("name",file.getName()).put("sourceBytes",sourceBytes)
                .put("exportBytes",written).put("rows",rows).put("truncated",truncated)
                .put("partialTrailingRow",partial).put("rejectedRows",fileRejected)
                .put("firstRow",firstSequence).put("lastRow",lastSequence).put("firstElapsedMs",firstMs).put("lastElapsedMs",lastMs));
        }
        byte[] manifest=new JSONObject().put("schema",2).put("kind","NUVIO_DIAGNOSTICS_READ_ONLY")
            .put("session",session==null?JSONObject.NULL:session).put("capturedEpochMs",System.currentTimeMillis())
            .put("directoryLimitBytes",DIRECTORY_LIMIT).put("sessionLimitBytes",SESSION_LIMIT)
            .put("freeReserveBytes",FREE_RESERVE).put("usableSpaceBytes",root.getUsableSpace())
            .put("directoryBytes",directoryBytes(root))
            .put("fileLimitBytes",FILE_LIMIT).put("exportLimitBytes",EXPORT_LIMIT).put("maxFiles",MAX_FILES)
            .put("sourceFiles",candidates.length).put("skippedFiles",skipped).put("rejectedRows",rejected)
            .put("exportBytes",total).put("files",listed).toString().getBytes(StandardCharsets.UTF_8);
        zip.putNextEntry(new ZipEntry("manifest.json"));zip.write(manifest);zip.closeEntry();zip.finish();zip.flush();
    }
}
