package com.nuvio.tv.ui.screens.player

/** Compact per-session evidence, not the detailed diagnostic mode. No I/O or arbitrary strings here. */
internal class LtvAnomalyRecorder(private val clock:()->Long = {System.nanoTime()/1_000_000L}) {
    private val samples=java.util.ArrayDeque<Map<String,Any>>()
    private val events=java.util.ArrayDeque<Map<String,Any>>()
    /** reason -> (times taken, last taken at). A long wait is recorded again, so its middle is not lost. */
    private val fired=HashMap<String,Pair<Int,Long>>()
    private var sequence=0L
    private var lostSamples=0L
    private var lostEvents=0L
    private var lastSample=-1L
    private var lastAhead=-1L
    private var lastSeek=-10_000L
    private var cliff=false
    private val keys=setOf("reader","task","call","chunk","generation","attempt","positionBytes","errorCode","positionMs","bufferedPositionMs",
        "totalBufferedMs","oldPositionMs","newPositionMs","state","code","bytes","bodyBytes","target","frontChunk","actual","bodyReaders","reason","ageMs")
    private val kinds=setOf("seek","discontinuity","playback_state","player_error","range_create","range_start","range_complete",
        "range_failed","range_evict","range_retire","reader_open","reader_close","http_stage","first_body","http_failed_end",
        "policy","frontier_recovery_retry","frontier_recovery_adopt","required_connection_wait","required_headers_deadline","remote_yield_end","slow_request_replaced","link_renewed")
    private companion object { const val MAX_PER_REASON=4; const val AGAIN_AFTER_MS=20_000L }
    @Synchronized fun event(name:String,fields:Map<String,Any>) {
        if(name !in kinds)return
        if(name=="seek")lastSeek=clock()
        val safe=fields.filter { (k,v)->k in keys && (v is Number || v is Boolean) }.toMutableMap()
        // Stage names are internal enums; reject raw exception messages, URLs and credentials.
        (fields["stage"] as? String)?.takeIf{it.matches(Regex("[a-z_]{1,40}"))}?.let{safe["stage"]=it}
        // A download server's own address, never a name or link.
        (fields["address"] as? String)?.takeIf{it.length<=45 && it.matches(Regex("[0-9a-f.:]+"))}?.let{safe["address"]=it}
        if(name=="policy")safe["reason"]=(fields["reason"] as? String)?.substringBefore(' ')?.takeIf{it.matches(Regex("[A-Za-z_]{1,30}"))} ?: "policy"
        add(events,256,"event",mapOf("sequence" to ++sequence,"atMs" to clock(),"event" to name)+safe)
    }
    private fun add(q:java.util.ArrayDeque<Map<String,Any>>,cap:Int,kind:String,row:Map<String,Any>) {
        if(q.size==cap){q.removeFirst();if(kind=="sample")lostSamples++ else lostEvents++};q.addLast(row)
    }
    @Synchronized fun sample(fields:Map<String,Any>) {
        val now=clock();if(lastSample>=0 && now-lastSample<900)return
        val position=(fields["positionMs"] as Number).toLong()
        val ahead=((fields["bufferedPositionMs"] as Number).toLong()-position).coerceAtLeast(0)
        if(lastSample>=0 && now-lastSample<2500 && lastAhead-ahead>10_000 && now-lastSeek>2000)cliff=true
        lastSample=now;lastAhead=ahead
        add(samples,120,"sample",mapOf("sequence" to ++sequence,"atMs" to now,"event" to "sample")+fields.filter{it.key in keys && (it.value is Number || it.value is Boolean)})
    }
    @Synchronized fun take(reason:String):List<Map<String,Any>>? {
        if(reason=="buffer_cliff" && !cliff)return null
        if(reason !in setOf("buffer_cliff","frontier_wait","player_error"))return null
        val before=fired[reason]
        if(before!=null && (before.first>=MAX_PER_REASON || clock()-before.second<AGAIN_AFTER_MS))return null
        fired[reason]=(before?.first ?: 0)+1 to clock()
        cliff=false
        return listOf(mapOf("event" to "anomaly_snapshot","reason" to reason,"lostSamples" to lostSamples,"lostEvents" to lostEvents,
            "queueResetEvidence" to "not_instrumented"))+ (samples.toList()+events.toList()).sortedBy{(it["sequence"] as Number).toLong()}
    }
}
