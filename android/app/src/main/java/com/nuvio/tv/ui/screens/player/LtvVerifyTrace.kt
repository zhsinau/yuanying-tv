package com.nuvio.tv.ui.screens.player

import okhttp3.*
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.util.concurrent.ConcurrentHashMap

/** Bounded per-call events. Only the CDN host and its public addresses are kept, never URL keys. */
internal class LtvVerifyTrace : EventListener() {
    private val created=System.nanoTime()
    private var executing: Long?=null
    private var firstByte: Long?=null
    private var bodyStart: Long?=null
    private var bodyEnd: Long?=null
    private val starts=ConcurrentHashMap<String,Long>()
    private val durations=ConcurrentHashMap<String,MutableList<Long>>()
    private val hosts=java.util.Collections.synchronizedSet(linkedSetOf<String>())
    private val tried=java.util.Collections.synchronizedList(mutableListOf<String>())
    fun execute(){executing=System.nanoTime()}
    private fun start(key:String){if(starts.size<16)starts[key]=System.nanoTime()}
    private fun end(key:String,kind:String){val t=starts.remove(key)?:return
        val rows=durations.computeIfAbsent(kind){java.util.Collections.synchronizedList(mutableListOf())}
        synchronized(rows){if(rows.size<8)rows.add((System.nanoTime()-t)/1_000_000)}}
    override fun dnsStart(call:Call,domainName:String){if(hosts.size<4)hosts.add(domainName);start("dns:$domainName:${Thread.currentThread().id}")}
    override fun dnsEnd(call:Call,domainName:String,inetAddressList:List<InetAddress>)=end("dns:$domainName:${Thread.currentThread().id}","dns")
    override fun connectStart(call:Call,inetSocketAddress:InetSocketAddress,proxy:Proxy){if(tried.size<6)tried.add(inetSocketAddress.address?.hostAddress?:"?");start("tcp:$inetSocketAddress")}
    override fun connectEnd(call:Call,inetSocketAddress:InetSocketAddress,proxy:Proxy,protocol:Protocol?){com.nuvio.tv.core.network.UnreachableAddresses.connected(inetSocketAddress);end("tcp:$inetSocketAddress","connect")}
    override fun connectFailed(call:Call,inetSocketAddress:InetSocketAddress,proxy:Proxy,protocol:Protocol?,ioe:java.io.IOException)=com.nuvio.tv.core.network.UnreachableAddresses.connectFailed(inetSocketAddress,ioe,com.nuvio.tv.core.network.UnreachableAddresses.SHORT_TTL)
    override fun secureConnectStart(call:Call)=start("tls:${Thread.currentThread().id}")
    override fun secureConnectEnd(call:Call,handshake:Handshake?)=end("tls:${Thread.currentThread().id}","tls")
    override fun responseHeadersStart(call:Call)=start("headers")
    override fun responseHeadersEnd(call:Call,response:Response)=end("headers","headers")
    fun reading(){bodyStart=System.nanoTime()}
    fun received(){if(firstByte==null)firstByte=System.nanoTime()}
    fun readDone(){bodyEnd=System.nanoTime()}
    fun snapshot(error:Throwable?):Map<String,Any>{
        val now=System.nanoTime()
        fun delta(a:Long?,b:Long?):Any=if(a==null||b==null)"N/A" else (b-a)/1_000_000
        val out=linkedMapOf<String,Any>("queueMs" to delta(created,executing),
            "firstByteMs" to delta(executing,firstByte),"bodyMs" to delta(bodyStart,bodyEnd),
            "totalMs" to ((now-created)/1_000_000))
        for(kind in listOf("dns","connect","tls","headers")){
            val rows=durations[kind];out["${kind}Ms"]=if(rows==null)"N/A" else synchronized(rows){rows.toList()}
        }
        val chain=mutableListOf<String>();var e=error
        while(e!=null && chain.size<4){chain.add(e.javaClass.simpleName);e=e.cause}
        out["errors"]=chain;out["hosts"]=synchronized(hosts){hosts.toList()};out["addresses"]=synchronized(tried){tried.toList()};return out
    }
}
