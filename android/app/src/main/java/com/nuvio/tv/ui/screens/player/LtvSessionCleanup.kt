package com.nuvio.tv.ui.screens.player

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Semaphore
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Reserve before opening: a stalled TLS close cannot grow the queue or run on the UI caller. */
internal class LtvSessionCleanup(capacity:Int=8) {
    private val slots=Semaphore(capacity)
    private val worker=ThreadPoolExecutor(1,1,0L,TimeUnit.MILLISECONDS,ArrayBlockingQueue<Runnable>(capacity),
        { job -> Thread(job,"ltv-session-cleanup").apply{isDaemon=true} },ThreadPoolExecutor.AbortPolicy())
    fun reserve():Lease?=if(slots.tryAcquire()) Lease() else null
    inner class Lease {
        private val submitted=AtomicBoolean()
        fun abandon(){if(submitted.compareAndSet(false,true))slots.release()}
        fun close(action:()->Unit,failed:(Exception)->Unit){
            if(!submitted.compareAndSet(false,true))return
            worker.execute {
                try{action()}catch(error:Exception){failed(error)}finally{slots.release()}
            }
        }
    }
}
