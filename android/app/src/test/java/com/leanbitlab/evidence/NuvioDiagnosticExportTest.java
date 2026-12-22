package com.leanbitlab.evidence;

import org.junit.Test;
import java.io.*;
import java.nio.file.Files;
import static org.junit.Assert.*;

public class NuvioDiagnosticExportTest {
    @Test public void shellOnlyReadOnlyFixedEndpoint() {
        FaultExportProvider.checkParts(2000,"r","/nuvio-export",null);
        FaultExportProvider.checkParts(2000,"r","/nuvio-export/session-123",null);
        for(String[] v:new String[][]{{"0","r","/nuvio-export"},{"2000","w","/nuvio-export"},{"2000","r","/nuvio-export/../export"}}) {
            try { FaultExportProvider.checkParts(Integer.parseInt(v[0]),v[1],v[2],null); fail(); }
            catch(SecurityException expected) {}
        }
        try { FaultExportProvider.checkParts(2000,"r","/nuvio-export","path=secrets"); fail(); }
        catch(SecurityException expected) {}
        for(String path:new String[]{"/nuvio-export/../secret","/nuvio-export/session/other","/nuvio-export/"}) {
            try {FaultExportProvider.checkParts(2000,"r",path,null);fail();} catch(SecurityException expected) {}
        }
    }
    @Test public void acceptsOnlyDiagnosticNamesAndRejectsSensitiveKeys() {
        assertTrue(NuvioDiagnosticExport.safeName("session-9006.http.jsonl"));
        assertFalse(NuvioDiagnosticExport.safeName("../credentials.http.jsonl"));
        assertFalse(NuvioDiagnosticExport.safeName("preferences.xml"));
        for(String key:new String[]{"Cookie","Authorization","resolvedUri","signedURL","accessToken"})
            assertTrue(NuvioDiagnosticExport.sensitiveKey(key));
        assertFalse(NuvioDiagnosticExport.sensitiveKey("httpBodyBytes"));
    }
    @Test public void boundedAppendPreservesExistingFileAtLimit() throws Exception {
        File directory=Files.createTempDirectory("nuvio-export-test").toFile().getCanonicalFile();
        File file=new File(directory,"session.http.jsonl");
        try {
            assertTrue(NuvioDiagnosticExport.append(file,"{}"));
            try(RandomAccessFile out=new RandomAccessFile(file,"rw")) { out.setLength(NuvioDiagnosticExport.FILE_LIMIT); }
            assertFalse(NuvioDiagnosticExport.append(file,"{}"));
            assertEquals(NuvioDiagnosticExport.FILE_LIMIT,file.length());
        } finally { assertTrue(file.delete()); assertTrue(directory.delete()); }
    }
}
