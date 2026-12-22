package com.nuvio.tv.ui.screens.player
import org.junit.Test
import org.junit.Assert.*
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
@RunWith(RobolectricTestRunner::class)
@Config(sdk=[35],manifest=Config.NONE)
class LtvDev9AnomalyExportTest {
 @Test fun actualSessionExportIncludesBoundedAnomalyFile(){
  val dir=java.nio.file.Files.createTempDirectory("dev9-anomaly-export").toFile()
  val root=java.io.File(dir,"nuvio-metrics");root.mkdirs()
  java.io.File(root,"fixture9017-anomaly.http.jsonl").writeText("{\"event\":\"snapshot_end\",\"complete\":true}\n")
  val out=java.io.ByteArrayOutputStream();com.leanbitlab.evidence.NuvioDiagnosticExport.export(dir,out,"fixture9017")
  val names=mutableListOf<String>();java.util.zip.ZipInputStream(java.io.ByteArrayInputStream(out.toByteArray())).use{z->while(true){val entry=z.nextEntry?:break;names.add(entry.name);z.closeEntry()}}
  assertTrue(names.contains("fixture9017-anomaly.http.jsonl"));assertTrue(names.contains("manifest.json"))
 }

}
