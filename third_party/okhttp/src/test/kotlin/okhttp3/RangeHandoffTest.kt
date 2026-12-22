package okhttp3

import com.sun.net.httpserver.HttpServer
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.net.*
import java.util.concurrent.*
import java.util.concurrent.atomic.*
import javax.net.SocketFactory

class RangeHandoffTest {
  @Test fun followupExchangesReuseOwnedConnectionBeforeTakingAnotherPooledConnection() {
    // Two idle connections make an illegal second acquisition observable, not just a pool miss.
    for (mode in listOf("redirect", "auth", "closed")) {
      val requests = CopyOnWriteArrayList<String>()
      val s = server { x ->
        requests.add(x.requestURI.path)
        val follow = x.requestURI.path == "/first" && x.requestHeaders.getFirst("X-Retry") == null
        if (follow && mode != "auth") x.responseHeaders.add("Location", "/final")
        if (follow && mode == "closed") x.responseHeaders.add("Connection", "close")
        x.sendResponseHeaders(if (follow) { if(mode == "auth") 401 else 302 } else 200, 2)
        x.responseBody.use { it.write("ok".toByteArray()) }
      }
      val client = OkHttpClient.Builder().proxy(Proxy.NO_PROXY).protocols(listOf(Protocol.HTTP_1_1))
        .addInterceptor { chain ->
          val response = chain.proceed(chain.request())
          if (response.code != 401) response else {
            response.close()
            chain.proceed(chain.request().newBuilder().header("X-Retry", "1").build())
          }
        }.build()
      fun request(path: String) = Request.Builder().url("http://127.0.0.1:${s.address.port}$path").build()
      try {
        client.newCall(request("/warm")).execute().use { held ->
          client.newCall(request("/spare")).execute().use { assertEquals("ok", it.body.string()) }
          assertEquals("ok", held.body.string())
        }
        assertEquals(2, client.connectionPool.idleConnectionCount())
        val gate = RangeConnectionGate()
        val tagged = request("/first").newBuilder().tag(RangeConnectionGate.Ticket::class.java,
          RangeConnectionGate.Ticket(gate, 1, 1)).build()
        client.newCall(tagged).execute().use { assertEquals(200,it.code); assertEquals("ok",it.body.string()) }
        assertEquals(4,requests.size)
        assertEquals(0,gate.connectingCount())
      } finally { client.connectionPool.evictAll(); client.dispatcher.executorService.shutdownNow(); s.stop(0) }
    }
  }
  @Test fun testsLoadTheActualPackagedReplacementClasses() {
    for(name in listOf("FastFallbackExchangeFinder","RealRoutePlanner","ConnectPlan")) {
      val location=javaClass.classLoader.getResource("okhttp3/internal/connection/$name.class").toString().replace('\\','/')
      assertTrue("Unexpected code source: $location",location.contains("build/patched/classes.jar!"))
    }
  }
  private class Sockets : SocketFactory() {
    val started = CountDownLatch(1)
    val active = AtomicInteger()
    val peak = AtomicInteger()
    val cancelled = AtomicInteger()
    val makeReachable = AtomicBoolean()
    override fun createSocket(): Socket = object : Socket() {
      val stop = CountDownLatch(1)
      override fun connect(endpoint: SocketAddress, timeout: Int) {
        val ip = (endpoint as InetSocketAddress).address.hostAddress
        if (ip != "127.0.0.1") {
          val n = active.incrementAndGet(); peak.updateAndGet { maxOf(it,n) }; started.countDown()
          try {
            val deadline=System.nanoTime()+TimeUnit.MILLISECONDS.toNanos(timeout.toLong())
            while(System.nanoTime()<deadline) {
              if (stop.await(10,TimeUnit.MILLISECONDS)) {
                cancelled.incrementAndGet(); throw SocketException("Canceled connect")
              }
              if(makeReachable.get()) { super.connect(InetSocketAddress("127.0.0.1",endpoint.port),timeout); return }
            }
            throw SocketTimeoutException("Controlled unreachable candidate")
          } finally { active.decrementAndGet() }
        }
        super.connect(endpoint,timeout)
      }
      override fun close() { stop.countDown(); super.close() }
    }
    override fun createSocket(h: String,p: Int): Socket = error("unused")
    override fun createSocket(h: String,p: Int,l: InetAddress,lp: Int): Socket = error("unused")
    override fun createSocket(h: InetAddress,p: Int): Socket = error("unused")
    override fun createSocket(h: InetAddress,p: Int,l: InetAddress,lp: Int): Socket = error("unused")
  }
  private fun server(action: (com.sun.net.httpserver.HttpExchange) -> Unit): HttpServer =
    HttpServer.create(InetSocketAddress("127.0.0.1",0),0).also { it.createContext("/",action); it.start() }

  @Test fun sameFamilyFallbackUsesLaterReachableAddressWithoutDuplicateBody() {
    val requests = AtomicInteger(); val sockets = Sockets()
    val s = server { x -> requests.incrementAndGet(); x.sendResponseHeaders(200,2); x.responseBody.use { it.write("ok".toByteArray()) } }
    val client = OkHttpClient.Builder().proxy(Proxy.NO_PROXY).socketFactory(sockets)
      .dns { listOf("127.0.0.2","127.0.0.1").map(InetAddress::getByName) }
      .protocols(listOf(Protocol.HTTP_1_1)).connectTimeout(10,TimeUnit.SECONDS).build()
    try {
      val before = System.nanoTime()
      client.newCall(Request.Builder().url("http://range.test:${s.address.port}/").build()).execute().use { assertEquals("ok",it.body.string()) }
      assertTrue("fallback waited for blackhole",System.nanoTime()-before < TimeUnit.SECONDS.toNanos(3))
      assertEquals(1,requests.get())
      val end = System.nanoTime()+TimeUnit.SECONDS.toNanos(1)
      while(sockets.active.get()>0 && System.nanoTime()<end) Thread.yield()
      assertEquals(0,sockets.active.get()); assertTrue(sockets.cancelled.get()>0)
    } finally { client.connectionPool.evictAll(); client.dispatcher.executorService.shutdownNow(); s.stop(0) }
  }

  @Test fun returnedHealthyConnectionGoesToRequiredCallWhileOldRemoteConnectsArePending() {
    val occupied = CountDownLatch(1); val release = CountDownLatch(1)
    val requests = CopyOnWriteArrayList<String>()
    val s = server { x ->
      requests.add(x.requestURI.path); x.sendResponseHeaders(200,2)
      x.responseBody.use { if (x.requestURI.path == "/occupied") { occupied.countDown(); check(release.await(5,TimeUnit.SECONDS)) }; it.write("ok".toByteArray()) }
    }
    val sockets = Sockets(); val dnsCalls = AtomicInteger(); val gate = RangeConnectionGate()
    val owner = RangeConnectionGate.Ticket(gate,1,1)
    val remote = RangeConnectionGate.Ticket(gate,2,200)
    val required = RangeConnectionGate.Ticket(gate,3,2)
    val connections = ConcurrentHashMap<String,Connection>()
    val releasedAt = AtomicLong(); val acquiredAt = AtomicLong()
    val client = OkHttpClient.Builder().proxy(Proxy.NO_PROXY).socketFactory(sockets)
      .dns { if(dnsCalls.incrementAndGet()==1) listOf(InetAddress.getByName("127.0.0.1")) else listOf(InetAddress.getByName("127.0.0.2")) }
      .connectTimeout(10,TimeUnit.SECONDS).protocols(listOf(Protocol.HTTP_1_1))
      .eventListener(object: EventListener() {
        override fun connectionAcquired(call: Call,c: Connection) { connections[call.request().url.encodedPath]=c; if(call.request().url.encodedPath=="/required") acquiredAt.set(System.nanoTime()) }
        override fun connectionReleased(call: Call,c: Connection) { if(call.request().url.encodedPath=="/occupied") releasedAt.set(System.nanoTime()) }
      }).build()
    val pool = Executors.newFixedThreadPool(3)
    fun call(path: String,ticket: RangeConnectionGate.Ticket): Call = client.newCall(Request.Builder().url("http://range.test:${s.address.port}/$path").tag(RangeConnectionGate.Ticket::class.java,ticket).build())
    val occupiedCall=call("occupied",owner);val remoteCall=call("remote",remote);val requiredCall=call("required",required)
    try {
      val holding=pool.submit<String>{occupiedCall.execute().use { it.body.string() }}
      assertTrue(occupied.await(2,TimeUnit.SECONDS))
      val distant=pool.submit<String>{remoteCall.execute().use { it.body.string() }}
      assertTrue(sockets.started.await(2,TimeUnit.SECONDS)) // Old remote call already trying TCP.
      assertTrue(gate.require(required))
      val critical=pool.submit<String>{requiredCall.execute().use { it.body.string() }}
      Thread.sleep(350) // All one-address candidates are in flight; no routes remain to launch.
      release.countDown()
      assertEquals("ok",holding.get(2,TimeUnit.SECONDS));assertEquals("ok",critical.get(2,TimeUnit.SECONDS))
      assertSame(connections["/occupied"],connections["/required"])
      val latency=(acquiredAt.get()-releasedAt.get())/1_000_000.0
      assertTrue("handoff $latency ms",latency in 0.0..1000.0)
      println("required pool handoff latencyMs=$latency; new TCP timeoutMs=10000")
      assertEquals(listOf("/occupied","/required"),requests.toList())
      gate.clear(required.task)
      assertEquals("ok",distant.get(2,TimeUnit.SECONDS)) // Existing remote reconnect resumes without cancellation.
      assertTrue(gate.peakConnecting<=24)
      val settled=System.nanoTime()+TimeUnit.SECONDS.toNanos(1)
      while(gate.connectingCount()>0 && System.nanoTime()<settled) Thread.yield()
      assertEquals("Exhausted candidates must not leak permits",0,gate.connectingCount())
    } finally {
      release.countDown(); gate.close(); occupiedCall.cancel();remoteCall.cancel();requiredCall.cancel()
      client.dispatcher.cancelAll();client.connectionPool.evictAll();pool.shutdownNow();client.dispatcher.executorService.shutdownNow();s.stop(0)
    }
  }

  @Test fun yieldExpiresOnceAndDoesNotImmediatelyRetrigger() {
    var now=0L;val gate=RangeConnectionGate(100,{now},2)
    val required=RangeConnectionGate.Ticket(gate,1,1);val remote=RangeConnectionGate.Ticket(gate,2,2)
    assertTrue(gate.require(required));assertTrue(gate.yielding(remote))
    now=101;assertFalse(gate.yielding(remote));assertFalse(gate.require(required));assertFalse(gate.yielding(remote))
    assertTrue(gate.require(RangeConnectionGate.Ticket(gate,3,3)))
    gate.clear(1);assertTrue(gate.yielding(remote)) // Old reader cannot clear a newer gap.
    assertTrue(gate.tryConnect());assertTrue(gate.tryConnect());assertFalse(gate.tryConnect());gate.endConnect();gate.endConnect()
    gate.close();assertFalse(gate.yielding(remote));assertFalse(gate.require(required));assertFalse(gate.tryConnect())
  }

  @Test fun allRoutesUnavailableFailAndReleasePermits() {
    val gate=RangeConnectionGate();val sockets=Sockets()
    val client=OkHttpClient.Builder().proxy(Proxy.NO_PROXY).socketFactory(sockets)
      .dns { listOf(InetAddress.getByName("127.0.0.2"),InetAddress.getByName("127.0.0.3")) }
      .connectTimeout(150,TimeUnit.MILLISECONDS).protocols(listOf(Protocol.HTTP_1_1)).build()
    val before=System.nanoTime()
    try {
      client.newCall(Request.Builder().url("http://range.test:1234/").tag(RangeConnectionGate.Ticket::class.java,RangeConnectionGate.Ticket(gate,1,1)).build()).execute().close()
      fail("expected unavailable")
    } catch(_: IOException) { assertTrue(System.nanoTime()-before<TimeUnit.SECONDS.toNanos(3)) }
    finally {client.dispatcher.cancelAll();client.connectionPool.evictAll();client.dispatcher.executorService.shutdownNow()}
    assertEquals(0,sockets.active.get())
    assertEquals(0,gate.connectingCount())
  }

  @Test fun saturatedAcquisitionHasAnOverallDeadlineAndDoesNotSpin() {
    val gate=RangeConnectionGate(maxConnecting=0,acquisitionTimeoutNanos=400_000_000L)
    val sockets=Sockets()
    val client=OkHttpClient.Builder().socketFactory(sockets).proxy(Proxy.NO_PROXY)
      .dns { listOf(InetAddress.getByName("127.0.0.2")) }.build()
    val before=System.nanoTime()
    try {
      client.newCall(Request.Builder().url("http://range.test:1234/").tag(RangeConnectionGate.Ticket::class.java,RangeConnectionGate.Ticket(gate,1,1)).build()).execute().close()
      fail("deadline must fail")
    } catch(e:SocketTimeoutException){
      assertTrue(e.message!!.contains("acquisition deadline"))
      assertTrue(System.nanoTime()-before in 400_000_000L..2_000_000_000L)
      assertEquals(0,sockets.peak.get())
    } finally {client.dispatcher.cancelAll();client.connectionPool.evictAll();client.dispatcher.executorService.shutdownNow()}
  }

  @Test fun cancellationAndSessionCloseDuringConnectAreBoundedAndFreeSockets() {
    for(closeSession in listOf(false,true)) {
      val gate=RangeConnectionGate();val sockets=Sockets()
      val client=OkHttpClient.Builder().proxy(Proxy.NO_PROXY).socketFactory(sockets)
        .dns { listOf(InetAddress.getByName("127.0.0.2")) }.connectTimeout(10,TimeUnit.SECONDS).build()
      val ticket=RangeConnectionGate.Ticket(gate,1,1);gate.require(ticket)
      val call=client.newCall(Request.Builder().url("http://range.test:1234/").tag(RangeConnectionGate.Ticket::class.java,ticket).build())
      val worker=Executors.newSingleThreadExecutor()
      try {
        val result=worker.submit<Boolean> { try {call.execute().close();false} catch(_:IOException){true} }
        assertTrue(sockets.started.await(2,TimeUnit.SECONDS))
        if(closeSession) gate.close() else call.cancel()
        assertTrue(result.get(2,TimeUnit.SECONDS))
        val deadline=System.nanoTime()+TimeUnit.SECONDS.toNanos(1)
        while(sockets.active.get()>0 && System.nanoTime()<deadline) Thread.yield()
        assertEquals(0,sockets.active.get())
      } finally {call.cancel();client.connectionPool.evictAll();worker.shutdownNow();client.dispatcher.executorService.shutdownNow()}
    }
  }

  @Test fun simultaneousTcpSuccessAndPoolReturnNeverDoubleOwnOrDuplicateBody() {
    val holding=CountDownLatch(1);val release=CountDownLatch(1);val sockets=Sockets();val dnsCalls=AtomicInteger()
    val counts=ConcurrentHashMap<String,AtomicInteger>()
    val s=server { x ->
      counts.computeIfAbsent(x.requestURI.path){AtomicInteger()}.incrementAndGet();x.sendResponseHeaders(200,2)
      x.responseBody.use { if(x.requestURI.path=="/owner"){holding.countDown();check(release.await(5,TimeUnit.SECONDS))};it.write("ok".toByteArray()) }
    }
    val gate=RangeConnectionGate();val owned=ConcurrentHashMap<Connection,String>();val doubleOwned=AtomicBoolean()
    val client=OkHttpClient.Builder().proxy(Proxy.NO_PROXY).socketFactory(sockets)
      .dns { listOf(InetAddress.getByName(if(dnsCalls.incrementAndGet()==1) "127.0.0.1" else "127.0.0.2")) }
      .protocols(listOf(Protocol.HTTP_1_1)).connectTimeout(10,TimeUnit.SECONDS)
      .eventListener(object:EventListener(){
        override fun connectionAcquired(call:Call,connection:Connection){if(owned.putIfAbsent(connection,call.request().url.encodedPath)!=null)doubleOwned.set(true)}
        override fun connectionReleased(call:Call,connection:Connection){owned.remove(connection)}
      }).build()
    val worker=Executors.newFixedThreadPool(3)
    fun req(path:String,id:Long)=client.newCall(Request.Builder().url("http://range.test:${s.address.port}/$path")
      .tag(RangeConnectionGate.Ticket::class.java,RangeConnectionGate.Ticket(gate,id,id)).build())
    val owner=req("owner",1);val a=req("a",2);val b=req("b",3)
    try {
      val f=worker.submit<String>{owner.execute().use{it.body.string()}};assertTrue(holding.await(2,TimeUnit.SECONDS))
      gate.require(RangeConnectionGate.Ticket(gate,2,2))
      val af=worker.submit<String>{a.execute().use{it.body.string()}};assertTrue(sockets.started.await(2,TimeUnit.SECONDS))
      gate.require(RangeConnectionGate.Ticket(gate,3,3))
      val bf=worker.submit<String>{b.execute().use{it.body.string()}}
      sockets.makeReachable.set(true);release.countDown()
      assertEquals("ok",f.get(3,TimeUnit.SECONDS));assertEquals("ok",af.get(3,TimeUnit.SECONDS));assertEquals("ok",bf.get(3,TimeUnit.SECONDS))
      assertFalse(doubleOwned.get());assertTrue(owned.isEmpty());assertEquals(setOf("/owner","/a","/b"),counts.keys)
      assertTrue(counts.values.all{it.get()==1})
    } finally {release.countDown();owner.cancel();a.cancel();b.cancel();worker.shutdownNow();client.connectionPool.evictAll();client.dispatcher.executorService.shutdownNow();s.stop(0)}
  }
}
