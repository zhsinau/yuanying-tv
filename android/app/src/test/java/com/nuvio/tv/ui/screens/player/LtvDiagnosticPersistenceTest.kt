package com.nuvio.tv.ui.screens.player

import com.leanbitlab.evidence.NuvioDiagnosticExport as Export
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.util.zip.ZipInputStream

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[35],manifest=Config.NONE)
class LtvDiagnosticPersistenceTest {
    private fun fixture(test: (File,File)->Unit) {
        val root=Files.createTempDirectory("diagnostic-persistence").toFile().canonicalFile
        val directory=File(root,"nuvio-metrics");assertTrue(directory.mkdir())
        try {test(root,directory)} finally {root.walkBottomUp().forEach {assertTrue(it.delete())}}
    }
    @Test fun crossesThirtyTwoMiBAndExportsEveryRowWithTimingAndRedaction() = fixture { root, directory ->
        val writer=LtvBoundedDiagnosticFiles(File(directory,"session.http.jsonl"))
        val payload="x".repeat(60*1024)
        for(i in 1..600) assertTrue(writer.append(JSONObject().put("elapsedMs",i*1000L)
            .put("payload",payload).put("sourceMode","multi").put("pipelineValid",true)
            .put("pipeline",JSONObject().put("owner",7).put("publishedAtMs",i*1000L))
            .put("readTiming",JSONObject().put("nestedDeliveryWrapperMs",1))
            .put("Cookie","private").put("signedURL","https://private/?token=x").toString()))
        assertTrue(directory.listFiles()!!.sumOf {it.length()}>32L*1024*1024)
        assertEquals(3,directory.listFiles()!!.size)
        File(directory,"other.http.jsonl").writeText("{}\n")
        val zipFile=File(root,"export.zip")
        FileOutputStream(zipFile).use {Export.export(root,it,"session")}
        var count=0;val indices=mutableSetOf<Long>();var manifest:JSONObject?=null
        ZipInputStream(zipFile.inputStream().buffered()).use {zip ->
            while(true) {
                val entry=zip.nextEntry ?: break
                val text=zip.readBytes().toString(Charsets.UTF_8)
                if(entry.name=="manifest.json") {manifest=JSONObject(text);continue}
                assertFalse(entry.name.startsWith("other"))
                text.lineSequence().filter {it.isNotBlank()}.forEach {line ->
                    val row=JSONObject(line);val seq=row.getLong("diagnosticRow")
                    assertTrue(indices.add(seq));assertEquals(seq*1000,row.getLong("elapsedMs"))
                    assertEquals("session",row.getString("diagnosticSession"))
                    assertTrue(row.getInt("diagnosticSegment") in 1..3)
                    assertTrue(row.has("readTiming"));assertTrue(row.getBoolean("pipelineValid"))
                    assertEquals(7,row.getJSONObject("pipeline").getInt("owner"))
                    assertFalse(row.has("Cookie"));assertFalse(row.has("signedURL"));count++
                }
            }
        }
        assertEquals(600,count);assertEquals((1L..600).toSet(),indices)
        assertEquals(0,manifest!!.getInt("skippedFiles"));assertEquals(0,manifest!!.getInt("rejectedRows"))
        val files=manifest!!.getJSONArray("files")
        for(i in 0 until files.length()) {assertFalse(files.getJSONObject(i).getBoolean("truncated"));assertFalse(files.getJSONObject(i).getBoolean("partialTrailingRow"))}
    }
    @Test fun interruptedTailIsReportedThenRepairedAndSequenceResumes() = fixture {root,directory ->
        val file=File(directory,"session.http.jsonl")
        val writer=LtvBoundedDiagnosticFiles(file);assertTrue(writer.append("{\"elapsedMs\":1}"))
        file.appendText("{\"incomplete\":")
        val before=java.io.ByteArrayOutputStream();Export.export(root,before,"session")
        ZipInputStream(before.toByteArray().inputStream()).use {zip ->
            while(true) {val e=zip.nextEntry?:break;val text=zip.readBytes().toString(Charsets.UTF_8)
                if(e.name=="manifest.json") assertTrue(JSONObject(text).getJSONArray("files").getJSONObject(0).getBoolean("partialTrailingRow"))}
        }
        assertTrue(LtvBoundedDiagnosticFiles(file).append("{\"elapsedMs\":2}"))
        val rows=file.readLines().map {JSONObject(it)}
        assertEquals(listOf(1L,2L),rows.map {it.getLong("diagnosticRow")})
    }
    @Test fun segmentCapAndOversizedRowRefuseGrowthWithoutDeletingHistory() = fixture {_,directory ->
        val first=File(directory,"session.http.jsonl")
        for(i in 1..Export.DETAIL_PARTS) {
            val f=if(i==1)first else File(directory,"session-p4-$i.http.jsonl")
            java.io.RandomAccessFile(f,"rw").use {it.setLength(Export.FILE_LIMIT)}
        }
        val files=LtvBoundedDiagnosticFiles(first)
        assertFalse(files.append("{}"));assertEquals("session_capacity",files.failure)
        assertEquals(Export.DETAIL_PARTS,directory.listFiles()!!.size)
        val fresh=LtvBoundedDiagnosticFiles(File(directory,"fresh.http.jsonl"))
        assertFalse(fresh.append(JSONObject().put("payload","x".repeat(Export.LINE_LIMIT)).toString()))
        assertEquals("row_limit",fresh.failure)
        assertEquals(0L,File(directory,"fresh.http.jsonl").length())
    }
    @Test fun highEventRateHasExactSequenceGapInsteadOfSilentLoss() {
        val stats=LtvTransportStats()
        repeat(1000) {stats.event("synthetic",mapOf("i" to it))}
        val row=stats.snapshot();val events=row["recentEvents"] as List<Map<String,Any>>
        assertEquals(1000L,row["eventSequence"]);assertEquals(744L,row["eventRingOverwrites"])
        assertEquals(256,events.size)
        assertEquals(745L,events.first()["sequence"]);assertEquals(1000L,events.last()["sequence"])
    }
    @Test fun invalidSessionNeverPermitsPathSelection() = fixture {root,_ ->
        for(id in listOf("../secret","session/other","","x".repeat(65))) {
            assertFalse(Export.safeSession(id))
            try {Export.export(root,java.io.ByteArrayOutputStream(),id);fail()} catch(_:java.io.IOException) {}
        }
    }
    @Test fun failedAppendDoesNotAdvanceSequenceAndCanResumeWithoutDuplicateRow() = fixture {_,directory ->
        val file=File(directory,"session.http.jsonl")
        assertTrue(file.mkdir()) // deterministic write failure without filling the host disk
        val writer=LtvBoundedDiagnosticFiles(file)
        assertFalse(writer.append("{}"));assertEquals("disk_or_write_failure",writer.failure)
        assertEquals(0L,writer.snapshot()["rowsWritten"]);assertEquals(1L,writer.failures)
        assertTrue(file.delete());assertTrue(writer.append("{}"))
        assertEquals(1L,JSONObject(file.readText()).getLong("diagnosticRow"))
        assertEquals(1L,writer.failures)
    }
    @Test fun memoryTrendCanContinueIntoASecondSegmentAndIsIncludedInSessionExport() = fixture {root,directory ->
        val file=File(directory,"session-memory.http.jsonl")
        java.io.RandomAccessFile(file,"rw").use {it.setLength(Export.FILE_LIMIT)}
        val writer=LtvBoundedDiagnosticFiles(file,2,false)
        assertTrue(writer.append("{\"sampleElapsedMs\":900000}"))
        assertTrue(File(directory,"session-memory-p4-2.http.jsonl").isFile)
        // Remove only the synthetic sparse placeholder, not production/history files.
        assertTrue(file.delete())
        val bytes=java.io.ByteArrayOutputStream();Export.export(root,bytes,"session")
        val names=mutableListOf<String>()
        ZipInputStream(bytes.toByteArray().inputStream()).use {zip ->while(true) {val e=zip.nextEntry?:break;names+=e.name;zip.readBytes()}}
        assertTrue("session-memory-p4-2.http.jsonl" in names)
    }
    @Test fun boundedQueueNeverRunsDiskConsumerOnSubmittingThreadAndReportsReplacedSnapshots() {
        val jobs=java.util.ArrayDeque<Runnable>();val values=mutableListOf<Int>()
        val queue=LtvDiagnosticQueue<Int>(java.util.concurrent.Executor {jobs.add(it)}) {values+=it}
        queue.submit(1);queue.submit(2);queue.submit(3,final=true)
        assertTrue(values.isEmpty());assertEquals(1,jobs.size);assertEquals(2L,queue.dropped.get())
        jobs.removeFirst().run();assertEquals(listOf(3),values)
        queue.submit(4);assertTrue(jobs.isEmpty())
    }
}
