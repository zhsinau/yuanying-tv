package com.nuvio.tv.ui.screens.player

import java.net.SocketTimeoutException

/** One recovery grant per required frontier; Loader close/open does not mint a new grant. */
internal class LtvFrontierRecovery(private val clock:()->Long = {System.nanoTime()/1_000_000L}) {
    private var front = -1L
    private var granted = false
    private var exhausted = false
    private var until = 0L
    private var acquired = false
    private var headerCall = -1L
    private var headerSince = 0L
    private var headersRetried = false
    private var headerGrant = false
    @Synchronized fun observe(chunk:Long) {
        if(front!=chunk){front=chunk;granted=false;exhausted=false;until=0L;acquired=false;headerCall=-1L;headersRetried=false;headerGrant=false}
    }
    @Synchronized fun claim(chunk:Long):Boolean {
        if(front!=chunk || granted || exhausted)return false
        granted=true;until=clock()+30_000L;return true
    }
    @Synchronized fun active(chunk:Long):Boolean = front==chunk && granted && !exhausted && (acquired || clock()<until)
    @Synchronized fun connected(chunk:Long) {if(front==chunk && granted)acquired=true}
    /** Measured only while this call is actually required, not from its optional-prefetch age. */
    @Synchronized fun headersDue(chunk:Long,call:Long):Boolean {
        if(front!=chunk)return false
        if(headerCall!=call){headerCall=call;headerSince=clock()}
        return clock()-headerSince>=8_000L
    }
    @Synchronized fun armHeaders(chunk:Long):Boolean {
        if(claim(chunk)){headerGrant=true;return true}
        return headerGrant && active(chunk)
    }
    @Synchronized fun retryHeaders(chunk:Long):Boolean {
        if(front!=chunk || !headerGrant || !granted || exhausted || headersRetried || clock()>=until)return false
        headersRetried=true;return true
    }
    @Synchronized fun failed(chunk:Long) {if(front==chunk && granted)exhausted=true}
    @Synchronized fun check(chunk:Long) {
        if(front==chunk && granted && (exhausted || (!acquired && clock()>=until))) {
            exhausted=true
            throw Exhausted()
        }
    }
    class Exhausted:SocketTimeoutException("Required Range recovery budget exhausted")
}
