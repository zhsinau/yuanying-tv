package com.nuvio.tv.ui.screens.player
import org.junit.Test
import org.junit.Assert.*
import java.util.concurrent.*
import androidx.media3.datasource.DataSpec
import android.net.Uri

/** PC sustained stress, NOT device playback. Actual retained sessions/read workers plus mock background load. */
class LtvDev9StabilityTest {
 private fun field(o:Any,n:String)=o.javaClass.getDeclaredField(n).apply{isAccessible=true}.get(o)
 @Test(timeout=150000) fun sustainedSeekReopenWithConcurrentDiagnosticAndBackgroundLoad(){
  val fixture=LtvChunkRecoveryTest();fixture.setup()
  fixture.javaClass.getDeclaredField("mode").apply{isAccessible=true}.set(fixture,"timeout")
  val stop=java.util.concurrent.atomic.AtomicBoolean(false)
  val loads=java.util.concurrent.atomic.AtomicInteger()
  val background=Executors.newSingleThreadExecutor()
  val stats=field(fixture,"stats") as LtvTransportStats
  val future=background.submit {while(!stop.get()){stats.event("http_stage",mapOf("stage" to "connect","call" to loads.incrementAndGet()));java.util.concurrent.locks.LockSupport.parkNanos(10_000_000L)}}
  try {
   val ds=fixture.javaClass.getDeclaredMethod("warm").apply{isAccessible=true}.invoke(fixture) as ParallelRangeDataSource
   val uri=field(fixture,"uri") as Uri
   val started=System.nanoTime();var cycles=0;val bytes=ByteArray(4096)
   while(System.nanoTime()-started<TimeUnit.SECONDS.toNanos(60)){
    val position=128L*1024*(1+cycles%5)
    ds.close();ds.open(DataSpec.Builder().setUri(uri).setPosition(position).build())
    val n=ds.read(bytes,0,bytes.size);assertTrue(n>0)
    for(i in 0 until n)assertEquals(((position+i)%127).toByte(),bytes[i])
    cycles++
    java.util.concurrent.locks.LockSupport.parkNanos(50_000_000L)
   }
   assertTrue(cycles>20);assertTrue(loads.get()>0)
   println("DEV9_SUSTAINED seconds=60 cycles=$cycles backgroundTransitions=${loads.get()}")
  }finally{stop.set(true);future.get(3,TimeUnit.SECONDS);background.shutdownNow();fixture.teardown()}
 }
}
