package com.nuvio.tv.ui.screens.player

import android.app.Activity
import android.app.ActivityManager
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.KeyEvent
import android.view.SurfaceView
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.NuvioEngineConfig
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.text.CueGroup
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaExtractor
import androidx.media3.exoplayer.source.BundledExtractorsAdapter
import androidx.media3.exoplayer.upstream.DefaultAllocator
import androidx.media3.ui.PlayerView
import android.view.View
import androidx.media3.ui.TrackSelectionDialogBuilder
import com.nuvio.tv.core.player.BufferMemoryKeeper
import com.nuvio.tv.core.player.BufferSizing
import com.nuvio.tv.core.player.MemoryPressure
import com.nuvio.tv.core.player.ReservableLoadControl
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/** Internal activity: no exported URL entry point, separate application storage and per-play credentials. */
@androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
class LtvNuvioActivity : Activity() {
    private val pauseRecovery = LongPauseRecovery()
    private val playbackRecovery = LtvPlaybackRecovery()
    private val preparationStats = androidx.media3.exoplayer.analytics.PlaybackStatsListener(false, null)
    private val preparationEpoch = java.util.UUID.randomUUID().toString()
    private var preparationBaseline = 0L
    private var preparationActiveMs = 0L
    private var preparationSentMs = 0L
    private fun preparationCheckpoint(force: Boolean = false) {
        val total = preparationStats.playbackStats?.totalPlayTimeMs ?: return
        val delta = (total - preparationBaseline).coerceAtLeast(0L)
        preparationBaseline = total
        if (diagnosticForeground) preparationActiveMs += delta
        if (force || preparationActiveMs - preparationSentMs >= 5000L ||
            (preparationSentMs < 300000L && preparationActiveMs >= 300000L)) {
            preparationSentMs = preparationActiveMs
            intent.getStringExtra("ltv_session_id")?.let {
                com.leanbitlab.ltvL.PlaybackIntegration.preparationWatch(it, preparationEpoch, preparationActiveMs)
            }
        }
    }

    companion object {
        // Capture the existing playback result before CLEAR_TOP destroys the activity.
        @JvmStatic fun finishForHome() { LtvNuvioSession.current?.onClose?.invoke() }
        private val PLAY_BUTTONS = setOf(androidx.media3.ui.R.id.exo_play_pause, androidx.media3.ui.R.id.exo_ffwd_with_amount, androidx.media3.ui.R.id.exo_rew_with_amount)
    }
    private var player: ExoPlayer? = null
    private var videoDiagnostics: LtvVideoDiagnostics? = null
    private var keeper: BufferMemoryKeeper? = null
    private var owner: LtvNuvioSession.Session? = null
    private val handler = Handler(Looper.getMainLooper())
    private var receipt = false
    private var completed = false
    private var playNext = false
    // The file is broken and another copy takes over.
    private var broken = false
    private var brokenFormat: String? = null
    private lateinit var nextEpisode: LtvNextEpisode
    private lateinit var nextQuestion: TextView
    private val hideNextQuestion = Runnable { closeNextQuestion() }
    private val rightHeld = Runnable { if (nextEpisode.onHeld()) showNextQuestion() }
    private val scrub = LtvScrub { SystemClock.uptimeMillis() }
    private lateinit var scrubView: LtvScrubView
    private var playAfterScrub = false
    private val hideScrub = Runnable { scrubView.visibility = View.GONE }
    private lateinit var waiting: TextView
    private var waitingSinceMs = -1L
    /** Says that the picture is being loaded; the controls cover the plain spinner. */
    private fun showWaiting() {
        if (!::waiting.isInitialized) return
        val p = player
        val now = SystemClock.elapsedRealtime()
        val loads = p != null && !failed && !completed && !scrub.active && p.playWhenReady &&
            p.playbackState == Player.STATE_BUFFERING && nextQuestion.visibility != View.VISIBLE
        if (!loads) { waitingSinceMs = -1L; waiting.visibility = View.GONE; return }
        if (waitingSinceMs < 0) waitingSinceMs = now
        val waited = now - waitingSinceMs
        waiting.text = LtvWaitingText.format(!wasReady, waited)
        waiting.visibility = if (waiting.text.isEmpty()) View.GONE else View.VISIBLE
    }
    private val scrubFrame = object : Runnable {
        override fun run() {
            if (!scrub.active) return
            if (scrub.onFrame()) endScrub(true) else { drawScrub(); scrubView.postOnAnimation(this) }
        }
    }
    private var failed = false
    private var rebuffers = 0
    private var wasReady = false
    private var seeking = false
    @Volatile private var loading = false
    private val received = AtomicLong()
    private val multiOpen = AtomicInteger()
    private lateinit var status: TextView
    private lateinit var networkStatus: TextView
    private var networkVisible = false
    private val networkSamples = java.util.ArrayDeque<Pair<Long,Long>>()
    private lateinit var playerView: PlayerView
    private val diagnosticsEnabled by lazy { getSharedPreferences("nuvio_diagnostics", MODE_PRIVATE).getBoolean("enabled", false) }
    private lateinit var policy: AutoSpeedupPolicy
    @Volatile private var readAhead = 0
    /** See [LtvPipelineConfig.urgent]. */
    @Volatile private var urgentPieces = Int.MAX_VALUE
    @Volatile private var memoryConstrained = false
    private var lastHttpBytes = 0L
    private var lastDeliveredBytes = 0L
    private var lastSampleMs = 0L
    private var lastPolicyDecisionKey: String? = null
    private var diagnosticWriter: LtvDiagnosticWriter? = null
    private var diagnosticForeground = false
    private val diagnosticTrimListener: (Int) -> Unit = { level ->
        owner?.stats?.event("memory_pressure", mapOf("level" to level, "source" to "ComponentCallbacks2"))
    }
    private var configuredBackMs = 0
    private val experiment = LtvExperimentConfig.C
    private var firstReadyAtMs = -1L
    private var rebufferStartedMs = -1L
    private var rebufferTotalMs = 0L
    private var memorySamples = 0L
    private var memorySum = 0L
    private var memoryMin = Long.MAX_VALUE
    private val mb = 1024L * 1024L
    // A draining multi reader still needs one piece until its boundary downshift completes.
    private fun downloadLentBytes(piece: Long): Long = maxOf(
        AutoSpeedupPolicy.lentBytes(policy.downloads, piece), if (multiOpen.get() > 0) piece else 0L)
    private val tick = object : Runnable {
        override fun run() {
            val started = SystemClock.elapsedRealtime()
            owner?.stats?.uiSampleStarted(started)
            showWaiting()
            try { sample() } finally {
                owner?.stats?.uiSampleFinished(started)
            }
            if (player != null) handler.postDelayed(this, 1000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val session = LtvNuvioSession.current
        if (session == null || session.id != intent.getStringExtra("ltv_session_id")) { finish(); return }
        owner = session
        session.stats.detailedReadsEnabled = diagnosticsEnabled
        MemoryPressure.addListener(0, diagnosticTrimListener)
        session.onClose = { releasePlayer(); finish() }
        session.stats.stage("configured")
        startPlayback(session)
    }

    private fun startPlayback(session: LtvNuvioSession.Session) {
        if (isFinishing || session.closed || LtvNuvioSession.current !== session) { finish(); return }
        try {
            ParallelRangeDataSource.releaseRetainedSession()
            PrefetchWindowStore.clear()
            MemoryPressure.register(applicationContext)
            NuvioEngineConfig.set(NuvioEngineConfig.nuvioMode())
            val memory = ActivityManager.MemoryInfo().also {
                (getSystemService(ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(it)
            }
            val small = BufferSizing.isSmallBox(memory.totalMem)
            val maxDownloads = experiment.deviceMax(small)
            val piece = experiment.pieceBytes
            policy = AutoSpeedupPolicy(maxDownloads, piece, small)
            val boxMb = BufferSizing.autoBufferMbForRam(memory.totalMem)
            val budgetInput = BufferSizing.read(this)
            val budgetMb = BufferSizing.sizedBudgetMb(boxMb, budgetInput, 0, 0)
                .coerceAtMost((LtvExperimentConfig.SESSION_BYTES / mb).toInt())
            val totalBytes = budgetMb * mb
            policy.roomCap = AutoSpeedupPolicy.budgetConnectionCap(totalBytes, piece, maxDownloads)
            val rate = intent.getLongExtra("ltv_file_duration_ms", 0).takeIf { it > 0 }?.let {
                fileBitrate(session.snapshot.size, it)
            } ?: 0L
            urgentPieces = LtvPipelineConfig.urgent(rate, 0L, piece)
            if (!memory.lowMemory && budgetInput?.lowMemory == false) {
                val start = if (experiment.initialDownloads > 0) experiment.initialDownloads
                    else if (rate >= AutoSpeedupPolicy.START_THREE_BPS) minOf(4, maxDownloads)
                    else if (rate > 0L) AutoSpeedupPolicy.startDownloads(rate, maxDownloads, piece, small) else 1
                policy.preset(start.coerceAtMost(minOf(maxDownloads, policy.roomCap)))
            }
            session.stats.startupBudget = mapOf("availBytes" to (budgetInput?.availBytes ?: -1L), "thresholdBytes" to (budgetInput?.thresholdBytes ?: -1L),
                "lowMemory" to (budgetInput?.lowMemory ?: false), "totalMemBytes" to memory.totalMem,
                "sizingMarginMiB" to BufferSizing.SIZING_MARGIN_MB, "videoReserveMiB" to BufferSizing.VIDEO_OUTPUT_RESERVE_MB,
                "nativeReserveMiB" to BufferSizing.NATIVE_ARENA_RESERVE_MB, "budgetBytes" to totalBytes,
                "outsideBudgetBytes" to 0L, "heldByPlayerBytes" to 0L)
            session.stats.event("budget_start", session.stats.startupBudget)
            val rangeCap = LtvExperimentConfig.RANGE_BYTES
            // The comparison keeps the 8MiB handoff/sizing unit even with 2MiB Range reservations.
            val handoff = LtvExperimentConfig.HANDOFF_BYTES
            val exoBudget = BufferMemoryKeeper.sharedExoBudget(totalBytes, handoff, rangeCap)
            val backMs = BufferSizing.backBufferMsForTarget(25_000, exoBudget, BufferSizing.backBufferBytesPerSecond(rate), 60_000, 280_000)
            configuredBackMs = backMs
            session.stats.startupBudget = session.stats.startupBudget + mapOf("backBufferMs" to backMs,
                "configuredExoTargetBytes" to exoBudget, "rangeCapacityBytes" to rangeCap,
                "experiment" to experiment.name, "pieceBytes" to piece, "handoffBytes" to handoff,
                "prefetchDepthChunks" to experiment.prefetchDepth, "requestedInitialDownloads" to experiment.initialDownloads,
                "initialDownloads" to policy.downloads, "requestedMaxDownloads" to experiment.maxDownloads,
                "deviceMaxDownloads" to maxDownloads, "roomCap" to policy.roomCap,
                "allocatorNativeRequested" to true)
            session.stats.event("experiment_config", session.stats.startupBudget)
            if (diagnosticsEnabled) diagnosticWriter = LtvDiagnosticWriter(File(filesDir, "nuvio-metrics/${session.id}.http.jsonl"), session.stats, applicationContext)
            // The original pre-player budget inputs remain in startupBudget; the worker records its actual probe time.
            writeTransportMetric(mapOf("diagnosticPhase" to "player_initializing"))
            val control = ReservableLoadControl(DefaultAllocator(true, 64 * 1024, 0, true),
                60_000, 280_000, 1500, 5000, totalBytes.toInt(), false, backMs, true, handoff)
            control.backBufferBytes = BufferSizing.backBufferBytes(backMs, BufferSizing.backBufferBytesPerSecond(rate))
            keeper = BufferMemoryKeeper(control, { BufferSizing.read(this) }).also { it.attach() }
            memoryConstrained = memory.lowMemory
            keeper?.configureSharedDownloads(handoff, rangeCap)
            keeper?.coordinateDownloads(0L)
            val upstream = OkHttpDataSource.Factory(session.client).setUserAgent("LTvLauncher-Nuvio")
            val chunkUpstream = OkHttpDataSource.Factory(session.chunkClient).setUserAgent("LTvLauncher-Nuvio")
            val multi = ParallelRangeDataSource.Factory(chunkUpstream,
                parallelConnections = maxDownloads, chunkSize = piece, useNativeMemory = true,
                prefetchDepthChunks = experiment.prefetchDepth,
                depthLimit = { minOf(maxDownloads, policy.downloads + readAhead) }, receivedBytes = received, diagnostics = session.stats,
                shouldAllowBackgroundPrefetch = { !session.closed && !memoryConstrained && keeper?.pressureLevel == BufferMemoryKeeper.LEVEL_NONE },
                pipeline = LtvPipelineConfig(session.snapshot.size,
                    parallelism = { policy.downloads },
                    horizonChunks = { policy.downloads + readAhead + 1 },
                    budgetBytes = {
                        // Download/cache allocations stay inside the original shared data budget.
                        keeper?.downloadBudgetBytes() ?: 0L
                    },
                    onReservedBytes = { bytes -> keeper?.coordinateDownloads(bytes) },
                    reclaimForPressure = { memoryConstrained || (keeper?.pressureLevel ?: 0) > 0 || keeper?.sharedBudgetOverdrawn() == true },
                    reclaimReason = { if (keeper?.sharedBudgetOverdrawn() == true) "shared_budget_overdraw" else "android_pressure" },
                    urgentChunks = { urgentPieces }))
            val factory = DataSource.Factory {
                session.stats.delivered(AutoSpeedupDataSource(upstream, multi, { piece }, { policy.downloads }, received,
                    onMultiClosed = ParallelRangeDataSource::releaseRetainedSessionIfIdle, multiOpen = multiOpen,
                    retainRange = { session.snapshot.matroska && session.rangeConfirmed }))
            }
            val videoProbe = LtvVideoDiagnostics.open(applicationContext, session.id)
            videoDiagnostics = videoProbe
            val dvCompatibility = LtvDolbyVisionCompatibility(event = { reason ->
                session.stats.event("dv_compatibility", mapOf("reason" to reason))
            })
            val audioSpeed = LtvAudioSpeed.Link { android.widget.Toast.makeText(this, it, android.widget.Toast.LENGTH_LONG).show() }
            val renderers = LtvDolbyVisionCompatibility.Renderers(this, dvCompatibility, videoProbe, audioSpeed.speed)
                .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)
            session.stats.event("subtitle_config", mapOf("pgsDecode" to "renderer_legacy", "bitmapOutput" to "SubtitleView"))
            val subtitles = LtvSubtitles.Store(this, intent.getStringExtra("ltv_work"))
            val selector = LtvSubtitles.Selector(this, intent.getBooleanExtra("ltv_foreign", false), subtitles::read) {
                android.util.Log.i("LtvPlayback", "subtitle $it")
            }
            if (subtitles.read() == LtvSubtitles.OFF) selector.setParameters(selector.buildUponParameters().setIgnoredTextSelectionFlags(LtvSubtitles.NONE_FLAGS))
            val exo = ExoPlayer.Builder(this, renderers).setLoadControl(control).setTrackSelector(selector)
                .setSeekBackIncrementMs(10_000).setSeekForwardIncrementMs(10_000).build()
            exo.addAnalyticsListener(preparationStats)
        player = exo
            videoProbe?.let { exo.addAnalyticsListener(it) }
            createControls(LtvAudioSpeed.attach(exo, audioSpeed))
            exo.addListener(object : Player.Listener {
                override fun onIsLoadingChanged(isLoading: Boolean) { loading = isLoading }
                override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                    pauseRecovery.playWhenReady(playWhenReady,SystemClock.elapsedRealtime())
                    reportPriority(playWhenReady)
                    session.stats.event("play_intent",mapOf("ready" to playWhenReady,"reason" to reason,"pausedMs" to pauseRecovery.lastPauseDurationMs))
                    val now = SystemClock.elapsedRealtime()
                    if(!playWhenReady && rebufferStartedMs >= 0) {
                        rebufferTotalMs += now-rebufferStartedMs; rebufferStartedMs = -1L
                    } else if(playWhenReady && exo.playbackState == Player.STATE_BUFFERING && wasReady && !seeking && rebufferStartedMs < 0) {
                        rebufferStartedMs = now
                    }
                }
                override fun onPlaybackStateChanged(state: Int) {
                    reportPriority(state == Player.STATE_BUFFERING)
                    val now = SystemClock.elapsedRealtime()
                    if (state == Player.STATE_BUFFERING && wasReady && !seeking) {
                        rebuffers++; if(exo.playWhenReady) rebufferStartedMs = now
                    }
                    if (state != Player.STATE_BUFFERING && rebufferStartedMs >= 0) {
                        rebufferTotalMs += now-rebufferStartedMs; rebufferStartedMs = -1L
                    }
                    if (state == Player.STATE_READY) {
                        if(firstReadyAtMs < 0) firstReadyAtMs = now
                        session.stats.stage("ready"); wasReady = true; seeking = false
                    }
                    session.stats.event("playback_state", mapOf("state" to state, "rebuffers" to rebuffers))
                    showWaiting()
                    if (state == Player.STATE_ENDED && !receipt && !isFinishing && player === exo) {
                        completed = true
                        failed = false
                        finish()
                    }
                }
                override fun onRenderedFirstFrame() { session.stats.stage("first_frame") }
                override fun onTrackSelectionParametersChanged(parameters: androidx.media3.common.TrackSelectionParameters) { LtvSubtitles.choiceOf(parameters)?.let(subtitles::write) }
                override fun onTracksChanged(tracks: Tracks) { session.stats.selectedFormats = LtvExtractorDiagnostics.selectedKeys(tracks) }
                override fun onPlayerError(error: PlaybackException) {
                    if (completed || receipt || isFinishing || player !== exo) return
                    reportPriority(true)
                    if(PlaybackNetworkFailure.hasNetworkCause(error) && pauseRecovery.takeIoRetry(error.errorCode,SystemClock.elapsedRealtime())) {
                        android.util.Log.i("LtvPlayback","long_pause_io_retry code=${error.errorCodeName} pausedMs=${pauseRecovery.lastPauseDurationMs}")
                        session.stats.event("long_pause_io_retry",mapOf("code" to error.errorCodeName,"positionMs" to exo.currentPosition))
                        status.text="恢复播放连接中…"
                        status.post { if(player===exo&&!session.closed&&!isFinishing){failed=false;exo.prepare()} }
                        return
                    }
                    // A dead read mid-play used to need exit+reopen. Re-prepare in place at the
                    // current position, bounded by LtvPlaybackRecovery's no-progress budget.
                    if(wasReady && PlaybackNetworkFailure.hasNetworkCause(error)) {
                        val delayMs = playbackRecovery.takeErrorRetry(exo.currentPosition)
                        if(delayMs != null) {
                            android.util.Log.i("LtvPlayback","auto_recover_error code=${error.errorCodeName} attempt=${playbackRecovery.used} delayMs=$delayMs")
                            session.stats.event("auto_recover",mapOf("trigger" to "network_error","code" to error.errorCodeName,
                                "positionMs" to exo.currentPosition,"attempt" to playbackRecovery.used,"delayMs" to delayMs))
                            handler.postDelayed({ reopenInPlace(exo, session) }, delayMs)
                            return
                        }
                    }
                    if (wasReady && LtvBrokenMedia.endsHere(error, exo.currentPosition, exo.duration)) {
                        android.util.Log.i("LtvPlayback", "cut_off_end positionMs=${exo.currentPosition} durationMs=${exo.duration}")
                        session.stats.event("cut_off_end", mapOf("positionMs" to exo.currentPosition, "durationMs" to exo.duration))
                        completed = true
                        failed = false
                        finish()
                        return
                    }
                    failed = true
                    showWaiting()
                    reportPriority()
                    status.visibility = View.VISIBLE
                    val unplayable = LtvBrokenMedia.unplayable(error, wasReady)
                    if (unplayable != null) {
                        val moving = intent.getBooleanExtra("ltv_can_switch", false)
                        nextQuestion.text = unplayable + if (moving) "\n正在换下一个来源…" else "\n请按返回，换一个来源"
                        nextQuestion.visibility = View.VISIBLE
                        session.stats.event("broken_media", mapOf("positionMs" to exo.currentPosition, "switch" to moving))
                        android.util.Log.i("LtvPlayback", "broken_media positionMs=${exo.currentPosition} switch=$moving")
                        captureAnomaly("player_error")
                        if (moving) {
                            // BACK before that means leaving, not switching.
                            handler.postDelayed({ if (!isFinishing) { broken = true; brokenFormat = LtvBrokenMedia.formatProblem(error); finish() } }, 2500)
                        }
                        return
                    }
                    status.text = LtvDolbyVisionCompatibility.failureMessage(error)
                        ?: "播放失败：${error.errorCodeName}（返回后可重试）"
                    session.stats.event("player_error", mapOf("code" to error.errorCodeName,"errorCode" to error.errorCode))
                    captureAnomaly("player_error")
                }
                override fun onPositionDiscontinuity(oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int) {
                    session.stats.event("discontinuity",mapOf("oldPositionMs" to oldPosition.positionMs,"newPositionMs" to newPosition.positionMs,"reason" to reason))
                    if (reason == Player.DISCONTINUITY_REASON_SEEK) {
                        reportPriority(true)
                        seeking = true
                        urgentPieces = LtvPipelineConfig.urgent(fileBitrate(session.snapshot.size, exo.duration), exo.bufferedPosition - exo.currentPosition, piece)
                        pauseRecovery.seek()
                        keeper?.onSeek()
                        session.stats.event("seek", mapOf("oldPositionMs" to oldPosition.positionMs,"newPositionMs" to newPosition.positionMs,"reason" to reason))
                    }
                }
            })
            val item = MediaItem.Builder().setUri(session.snapshot.url).setMediaId(session.id).build()
            val extractors = ProgressiveMediaExtractor.Factory {
                val adapter = BundledExtractorsAdapter(dvCompatibility.factory(LtvPgsSubtitles.extractors()))
                if (diagnosticsEnabled) LtvExtractorDiagnostics(adapter, session.stats)
                    .also { if(session.stats.extractors.size < 8) session.stats.extractors.add(it) }
                else adapter
            }
            exo.setMediaSource(ProgressiveMediaSource.Factory(factory, extractors).createMediaSource(item))
            exo.seekTo(intent.getLongExtra("ltv_resume_ms", 0).coerceAtLeast(0))
            session.stats.stage("prepare")
            exo.prepare()
            exo.playWhenReady = true
            lastSampleMs = SystemClock.elapsedRealtime()
            handler.postDelayed(tick, 1000)
        } catch (error: Exception) {
            failed = true
            releasePlayer()
            finish()
        }
    }

    /** Same player, same session: fresh Range session if idle, then prepare at the current position. */
    private fun reopenInPlace(exo: ExoPlayer, session: LtvNuvioSession.Session) {
        if (player !== exo || session.closed || isFinishing || completed || receipt) return
        failed = false
        ParallelRangeDataSource.releaseRetainedSessionIfIdle()
        exo.prepare()
    }

    private fun createControls(exo: Player) {
        val frame = FrameLayout(this)
        playerView = PlayerView(this).apply {
            player = exo
            useController = true
            controllerShowTimeoutMs = 5000
            setShowBuffering(PlayerView.SHOW_BUFFERING_WHEN_PLAYING)
            setShowRewindButton(true)
            setShowFastForwardButton(true)
            setShowPreviousButton(false)
            setShowNextButton(false)
            setShowSubtitleButton(true)
            setShowShuffleButton(false)
        }
        LtvSubtitles.nameTracks(playerView.findViewById(androidx.media3.ui.R.id.exo_controller))
        frame.addView(playerView, FrameLayout.LayoutParams(-1, -1))
        status = TextView(this).apply {
            setTextColor(Color.WHITE); textSize = 14f
            visibility = View.GONE
        }
        frame.addView(status, FrameLayout.LayoutParams(-1, -2, Gravity.TOP))
        networkStatus = TextView(this).apply {
            setTextColor(Color.WHITE); textSize = 14f
            setBackgroundColor(0xB0000000.toInt()); setPadding(14,10,14,10)
            visibility = View.GONE; importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        nextEpisode = LtvNextEpisode(intent.getBooleanExtra("ltv_has_next", false))
        nextQuestion = TextView(this).apply {
            text = "播放下一集？\n按确定播放 · 按返回继续看"
            setTextColor(Color.WHITE); textSize = 20f; gravity = Gravity.CENTER
            setBackgroundColor(0xE0101318.toInt()); setPadding(48, 28, 48, 28)
            visibility = View.GONE
        }
        waiting = TextView(this).apply {
            setTextColor(Color.WHITE); textSize = 16f; gravity = Gravity.CENTER
            setShadowLayer(4f, 0f, 1f, Color.BLACK); visibility = View.GONE
        }
        frame.addView(waiting, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER).apply {
            topMargin = (72 * resources.displayMetrics.density).toInt()
        })
        scrubView = LtvScrubView(this).apply { visibility = View.GONE; importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO }
        frame.addView(scrubView, FrameLayout.LayoutParams(-1, (190 * resources.displayMetrics.density).toInt(), Gravity.BOTTOM))
        frame.addView(nextQuestion, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER))
        intent.getStringExtra("ltv_notice")?.let { android.widget.Toast.makeText(this, it, android.widget.Toast.LENGTH_LONG).show() }
        frame.addView(networkStatus, FrameLayout.LayoutParams(-2,-2,Gravity.TOP or Gravity.END).apply { topMargin=18;rightMargin=18 })
        val settings = playerView.findViewById<View>(androidx.media3.ui.R.id.exo_settings)
        val controls = settings?.parent as? LinearLayout
        controls?.addView(Button(this).apply {
            text="网络状态";textSize=12f;contentDescription="切换网络状态诊断"
            setOnClickListener { networkVisible=!networkVisible;networkStatus.visibility=if(networkVisible)View.VISIBLE else View.GONE }
        },LinearLayout.LayoutParams(-2,-1))
        setContentView(frame)
        playerView.requestFocus()
    }

    private fun showNextQuestion() {
        playerView.hideController()
        nextQuestion.visibility = View.VISIBLE
        handler.postDelayed(hideNextQuestion, LtvNextEpisode.SHOWN_MS)
    }

    private fun closeNextQuestion() {
        handler.removeCallbacks(hideNextQuestion)
        nextEpisode.hide()
        nextQuestion.visibility = View.GONE
    }

    private fun drawScrub() { player?.let { scrubView.show(scrub.targetMs, scrub.originMs, it.duration) } }

    private fun beginScrub() {
        val p = player ?: return
        handler.removeCallbacks(hideScrub)
        // The picture stays where it is; nothing is loaded until the place is chosen.
        playAfterScrub = p.playWhenReady
        playerView.controllerAutoShow = false
        playerView.hideController()
        p.playWhenReady = false
        drawScrub()
        scrubView.postOnAnimation(scrubFrame)
    }

    private fun endScrub(jump: Boolean) {
        val p = player ?: return
        if (jump) { drawScrub(); p.seekTo(scrub.targetMs) }
        p.playWhenReady = playAfterScrub
        playerView.controllerAutoShow = true
        handler.postDelayed(hideScrub, if (jump) LtvScrub.RETURN_MS else 0L)
    }

    /** True when the key moved through the film or belongs to that movement. */
    private fun scrubKey(event: KeyEvent): Boolean {
        val p = player ?: return false
        if (!::scrubView.isInitialized) return false
        val media = event.keyCode == KeyEvent.KEYCODE_MEDIA_FAST_FORWARD || event.keyCode == KeyEvent.KEYCODE_MEDIA_REWIND
        val onBar = playerView.findViewById<View>(androidx.media3.ui.R.id.exo_progress)?.isFocused == true
        // The buttons stay on screen while paused. A press on them goes to the next button, but nobody holds
        // LEFT or RIGHT for that: from play and its neighbours a hold moves through the film.
        val heldOnPlay = !scrub.active && event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 1 && currentFocus?.id in PLAY_BUTTONS
        val usable = !failed && wasReady && p.isCurrentMediaItemSeekable && p.playbackState != Player.STATE_ENDED && p.playbackState != Player.STATE_IDLE &&
            (media || onBar || heldOnPlay || !playerView.isControllerFullyVisible)
        when (scrub.onKey(event.keyCode, event.action == KeyEvent.ACTION_DOWN, if (heldOnPlay) 0 else event.repeatCount, usable, p.currentPosition, p.duration)) {
            LtvScrub.Action.PASS -> return false
            LtvScrub.Action.SWALLOW -> Unit
            LtvScrub.Action.STARTED -> beginScrub()
            LtvScrub.Action.JUMP -> endScrub(true)
            LtvScrub.Action.CANCEL -> endScrub(false)
            LtvScrub.Action.RETURN -> { p.seekTo(scrub.originMs); handler.removeCallbacks(hideScrub); hideScrub.run() }
        }
        return true
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (scrub.active) { if (scrubKey(event)) return true }
        val p = player
        if (!scrub.active && ::nextEpisode.isInitialized && p != null) {
            when (nextEpisode.onKey(event.keyCode, event.action == KeyEvent.ACTION_DOWN, event.repeatCount, p.currentPosition, p.duration)) {
                LtvNextEpisode.Action.PASS -> handler.removeCallbacks(rightHeld)
                LtvNextEpisode.Action.SWALLOW -> return true
                LtvNextEpisode.Action.WAIT_FOR_HOLD -> { handler.postDelayed(rightHeld, LtvNextEpisode.HOLD_MS); return true }
                LtvNextEpisode.Action.REPLAY_PRESS -> {
                    handler.removeCallbacks(rightHeld)
                    playerKey(KeyEvent(event.downTime, event.downTime, KeyEvent.ACTION_DOWN, event.keyCode, 0))
                }
                LtvNextEpisode.Action.PLAY_NEXT -> {
                    closeNextQuestion()
                    completed = true; failed = false; playNext = true
                    finish()
                    return true
                }
                LtvNextEpisode.Action.CLOSE -> { closeNextQuestion(); return true }
            }
        }
        return playerKey(event)
    }

    private fun playerKey(event: KeyEvent): Boolean {
        if (scrubKey(event)) return true
        if (event.keyCode == KeyEvent.KEYCODE_BACK && ::playerView.isInitialized && playerView.isControllerFullyVisible) {
            if (event.action == KeyEvent.ACTION_UP) playerView.hideController()
            return true
        }
        return (::playerView.isInitialized && playerView.dispatchKeyEvent(event)) || super.dispatchKeyEvent(event)
    }

    private fun captureAnomaly(reason:String) {
        val session=owner ?: return
        val captured=session.stats.anomaly.take(reason) ?: return
        val rows=listOf(captured.first()+mapOf("capturedEpochMs" to System.currentTimeMillis(),
            "activeCalls" to session.stats.anomalyCalls(),"connectingAttempts" to session.stats.connectionGate.connectingCount(),
            "yielding" to session.stats.connectionGate.yielding()))+captured.drop(1)
        com.leanbitlab.ltvL.MainActivity.executeNuvioDiagnostic {
            runCatching {
                val file=File(filesDir,"nuvio-metrics/${session.id}-anomaly.http.jsonl")
                file.parentFile?.mkdirs()
                var written=0
                for(row in rows) {
                    val json=org.json.JSONObject(row+mapOf("session" to session.id,"snapshotReason" to reason,"row" to written,"expectedRows" to rows.size)).toString()
                    if(file.length()+json.toByteArray(Charsets.UTF_8).size+1>1024L*1024-4096)break
                    if(!com.leanbitlab.evidence.NuvioDiagnosticExport.append(file.canonicalFile,json))break
                    written++
                }
                val ended=com.leanbitlab.evidence.NuvioDiagnosticExport.append(file.canonicalFile,org.json.JSONObject(mapOf("session" to session.id,
                    "event" to "snapshot_end","snapshotReason" to reason,"writtenRows" to written,"expectedRows" to rows.size,"complete" to (written==rows.size))).toString())
                if(!ended || written!=rows.size)android.util.Log.w("LtvAnomaly","snapshot_incomplete written=$written expected=${rows.size}")
            }.onFailure {android.util.Log.w("LtvAnomaly","snapshot_write_failed type=${it.javaClass.simpleName}")}
        }
    }

    private fun reportPriority(disrupted: Boolean = false) {
        val p=player ?: return
        val id=owner?.id ?: return
        com.leanbitlab.ltvL.PlaybackIntegration.networkPriority(id,
            p.playbackState==Player.STATE_READY,
            (p.bufferedPosition-p.currentPosition).coerceAtLeast(0L),disrupted,!p.playWhenReady,failed || p.playbackState==Player.STATE_ENDED)
    }
    private fun sample() {
        val p = player ?: return
        reportPriority()
        preparationCheckpoint()
        owner?.stats?.uiCheckpoint("system_memory")
        val mem = BufferSizing.read(this)
        val now = SystemClock.elapsedRealtime()
        val bytes = received.get()
        val ahead = (p.bufferedPosition - p.currentPosition).coerceAtLeast(0)
        val duration = p.duration.takeIf { it > 0 } ?: intent.getLongExtra("ltv_file_duration_ms", 0)
        val rate = fileBitrate(owner?.snapshot?.size ?: 0L, duration)
        urgentPieces = LtvPipelineConfig.urgent(rate, ahead, policy.pieceBytes)
        val room = mem?.let { it.availBytes - it.thresholdBytes - 25 * mb } ?: 0L
        val k = keeper ?: return
        val control = k.control
        val previousDownloads = policy.downloads
        val swapConstrained = swapLow()
        memoryConstrained = mem == null || mem.lowMemory || room < 0L || k.pressureLevel > BufferMemoryKeeper.LEVEL_NONE
        val transport = owner?.stats
        val pipelineState = transport?.pipelineSnapshot ?: emptyMap()
        val controlState = control as? ReservableLoadControl
        transport?.lastLoadDecision = controlState?.lastLoadingDecision ?: emptyMap()
        val multiActive = multiOpen.get() > 0
        val sourceReason = AutoSpeedupPolicy.supplyReason(multiActive, pipelineState, memoryConstrained,
            !p.isLoading && controlState?.lastLoadingDecision?.get("allowed") == false,
            policy.roomCap > 1 && k.downloadBudgetBytes() >= 2L*policy.pieceBytes)
        transport?.uiCheckpoint("policy")
        policy.onSample(AutoSpeedupPolicy.Sample(now, ahead, p.isLoading, rebuffers, transport?.uniqueBytes() ?: bytes,
            memoryShort = mem?.lowMemory == true || k.pressureLevel == BufferMemoryKeeper.LEVEL_CRITICAL, playing = AutoSpeedupPolicy.playbackDemand(p.playWhenReady, p.playbackState,
                p.playbackSuppressionReason != Player.PLAYBACK_SUPPRESSION_REASON_NONE),
            bufferFull = control.bufferAllocator.totalBytesAllocated >= control.allocatorTargetBytes(),
            multiActive = multiOpen.get() > 0, roomBytes = room, fileBitrate = rate,
            idleBytes = control.bufferAllocator.availableBytes.toLong(),
            swapLow = swapConstrained, maxBufferMs = control.maxBufferMs.toLong(),
            memoryHealthy = !memoryConstrained,
            bodyReaders = transport?.activeBodies?.get()?.toInt() ?: 0,
            admissionLimited = multiActive && (pipelineState["limit"] == "memory" || pipelineState["limit"] == "device"),
            executingRequests = transport?.executingRangeRequests() ?: 0,
            readyAtMs = firstReadyAtMs, canAddUsefulTask = sourceReason == "useful_work_available", supplyReason = sourceReason,
            frontChunk = (pipelineState["frontChunk"] as? Number)?.toLong() ?: -1L,
            completedChunks = (pipelineState["completed"] as? Number)?.toInt() ?: 0,
            contiguousCompletedChunks = (pipelineState["contiguousCompletedChunks"] as? Number)?.toInt() ?: 0,
            waitingForRequired = transport?.prefixWaitingSinceNanos?.let { it != 0L } == true,
            openingRequests = transport?.openingRangeRequests() ?: 0))
        transport?.anomaly?.sample(mapOf("positionMs" to p.currentPosition,"bufferedPositionMs" to p.bufferedPosition,
            "totalBufferedMs" to p.totalBufferedDuration,"state" to p.playbackState,"target" to policy.downloads,
            "actual" to (transport.inFlightRangeRequests()),"bodyReaders" to transport.effectiveBodyRequests(),
            "frontChunk" to ((pipelineState["frontChunk"] as? Number)?.toLong() ?: -1L)))
        captureAnomaly("buffer_cliff")
        val rebuffering = wasReady && !failed && p.playWhenReady && p.playbackState == Player.STATE_BUFFERING
        if (playbackRecovery.stalled(now, rebuffering, transport?.deliveredBytes?.get() ?: 0L, p.bufferedPosition, p.currentPosition)) {
            // No byte reached the extractor and the buffer did not move: stop the wedged load and
            // reopen at the current position instead of waiting for the user to exit.
            android.util.Log.i("LtvPlayback","auto_recover_stall positionMs=${p.currentPosition} attempt=${playbackRecovery.used}")
            transport?.event("auto_recover", mapOf("trigger" to "buffer_stall", "positionMs" to p.currentPosition,
                "bufferedPositionMs" to p.bufferedPosition, "attempt" to playbackRecovery.used))
            val session = owner
            if (session != null) {
                p.stop()
                handler.postDelayed({ reopenInPlace(p, session) }, 500L)
            }
        }
        val prefixAt=transport?.prefixWaitingSinceNanos ?: 0L
        if(wasReady && prefixAt>0L && System.nanoTime()-prefixAt>=8_000_000_000L)captureAnomaly("frontier_wait")
        transport?.uiCheckpoint("memory_counters")
        recordMemory(mem)
        readAhead = experiment.readAhead(readAhead, room, policy.downloads)
        if (memoryConstrained && policy.downloads < previousDownloads) {
            ParallelRangeDataSource.trimRetainedSession(keepAhead = policy.downloads)
        }
        // Admission publishes exact reservations synchronously; do not race it with a stale tick value.
        transport?.uiCheckpoint("coordinate")
        k.onTick()
        ParallelRangeDataSource.refillRetainedPipeline()
        ParallelRangeDataSource.replaceSlowRequests()
        val httpBytes = owner?.stats?.bodyBytes?.get() ?: 0L
        if (::networkStatus.isInitialized) {
            networkSamples.addLast(now to httpBytes)
            while(networkSamples.size>1 && now-networkSamples.first.first>5000L)networkSamples.removeFirst()
            val first=networkSamples.first
            val speed=if(now-first.first>=1000L)(httpBytes-first.second).coerceAtLeast(0L)*8.0/(now-first.first)/1000.0 else null
            networkStatus.text=NetworkStatusText.format(transport?.inFlightRangeRequests(),policy.downloads,ahead,speed,transport?.effectiveBodyRequests(),transport?.prefixWaitingSinceNanos?.let{it>0L})
        }
        val delivered = owner?.stats?.deliveredBytes?.get() ?: 0L
        val dt = (now-lastSampleMs).coerceAtLeast(1)
        val httpMbps = (httpBytes-lastHttpBytes)*8.0/dt/1000
        val deliveredMbps = (delivered-lastDeliveredBytes)*8.0/dt/1000
        val decision = policy.lastChange ?: policy.diagnosticLimit
        if (decision != null || previousDownloads != policy.downloads) {
            val reason = decision ?: "target changed"
            val candidate = if (reason.contains("no gain")) previousDownloads else policy.candidateDownloads
            val key = "${policy.downloads}:$candidate:${reason.substringBefore(" roomMb=")}"
            if (previousDownloads != policy.downloads || key != lastPolicyDecisionKey) {
                val row = mapOf("previousTarget" to previousDownloads, "target" to policy.downloads,
                    "candidate" to candidate, "bufferSeconds" to ahead / 1000.0,
                    "deliveredMbps" to deliveredMbps, "httpMbps" to httpMbps,
                    "estimatedBitrateMbps" to rate / 1_000_000.0,
                    "bufferBudgetBytes" to control.allocatorTargetBytes(),
                    "allocatedBytes" to control.bufferAllocator.totalBytesAllocated,
                    "policyLentBytes" to downloadLentBytes(policy.pieceBytes),
                    "rangeReservedBytes" to ParallelRangeDataSource.retainedPipelineBytes(),
                    "pressureLevel" to k.pressureLevel, "memAvailableBytes" to (mem?.availBytes ?: -1L),
                    "roomBytes" to room, "idleBytes" to control.bufferAllocator.availableBytes,
                    "maxDownloads" to policy.maxDownloads, "roomCap" to policy.roomCap,
                    "memoryShort" to (mem?.lowMemory == true), "swapLow" to swapConstrained,
                    "loading" to p.isLoading, "playWhenReady" to p.playWhenReady, "isPlaying" to p.isPlaying,
                    "playbackState" to p.playbackState, "window" to policy.windowDiagnostic, "reason" to reason)
                owner?.stats?.event("policy", row)
                lastPolicyDecisionKey = key
            }
        }
        if (!failed) status.text = "Nuvio 9011 P6B | ${p.currentPosition / 1000}s / ${duration.coerceAtLeast(0) / 1000}s | 缓冲 ${ahead / 1000}s | 目标并发 ${policy.downloads} | HTTP %.2f / 交付 %.2f Mbps | 卡顿 $rebuffers".format(httpMbps,deliveredMbps)
        transport?.uiCheckpoint("publish")
        writeTransportMetric(mapOf("uiCapturedAtMs" to now, "positionMs" to p.currentPosition, "rebuffers" to rebuffers,
            "experiment" to experiment.name, "pieceBytes" to policy.pieceBytes, "maxDownloads" to policy.maxDownloads,
            "backBufferMs" to configuredBackMs, "rangeBudgetBytes" to k.downloadBudgetBytes(),
            "playWhenReady" to p.playWhenReady, "isPlaying" to p.isPlaying, "playbackState" to p.playbackState,
            "suppressionReason" to p.playbackSuppressionReason, "policyWindow" to policy.windowDiagnostic,
            "estimatedBitrateBps" to rate,
            "diagnosticPhase" to if(firstReadyAtMs < 0) "startup" else if(p.playbackState == Player.STATE_BUFFERING) "rebuffer" else if(!p.playWhenReady) "paused" else "playback",
            "supplyReason" to sourceReason, "rebufferTimeMs" to (rebufferTotalMs + if(rebufferStartedMs >= 0) now-rebufferStartedMs else 0L),
            "policyReason" to (decision ?: "unchanged"), "httpBodyMbps" to httpMbps, "deliveredMbps" to deliveredMbps,
            "sourceMode" to if(multiActive) "multi" else "single", "pipelineValid" to (multiActive && pipelineState.isNotEmpty()),
            "playing" to p.playWhenReady, "loading" to p.isLoading, "aheadMs" to ahead,
            "allocatedBytes" to control.bufferAllocator.totalBytesAllocated,
            "allocatorFootprintBytes" to control.bufferAllocator.memoryFootprint,
            "allocatorTargetBytes" to control.allocatorTargetBytes(), "lentBytes" to k.lentBytes,
            "readAhead" to readAhead, "targetDownloads" to policy.downloads))
        lastSampleMs = now
        lastHttpBytes = httpBytes; lastDeliveredBytes = delivered
    }

    private fun recordMemory(mem: BufferSizing.FreeMemory?) {
        val stats = owner?.stats ?: return
        val prior = stats.memorySnapshot
        val row = prior.toMutableMap()
        row["lightSampleElapsedMs"] = stats.elapsedMs()
        mem?.let {
            memorySamples++; memorySum += it.availBytes; memoryMin = minOf(memoryMin, it.availBytes)
            row.putAll(mapOf("availBytes" to it.availBytes, "thresholdBytes" to it.thresholdBytes,
                "lowMemory" to it.lowMemory, "sampledMinAvailBytes" to memoryMin,
                "sampleMeanAvailBytes" to memorySum / memorySamples, "sampleCount" to memorySamples))
        }
        row["keeperPressure"] = keeper?.pressureLevel ?: -1
        row["trimEvents"] = keeper?.trimEvents ?: 0L
        row["lastTrimLevel"] = keeper?.lastTrimLevel ?: 0
        row["sharedBudgetOverdraw"] = keeper?.sharedBudgetOverdrawn() ?: false
        val vm = Runtime.getRuntime()
        row["javaUsedBytes"] = vm.totalMemory()-vm.freeMemory()
        row["javaHeadroomBytes"] = vm.maxMemory()-(vm.totalMemory()-vm.freeMemory())
        stats.memorySnapshot = row
    }

    private fun swapLow(): Boolean = runCatching {
        val values = File("/proc/meminfo").readLines().filter { it.startsWith("SwapTotal:") || it.startsWith("SwapFree:") }
            .associate { it.substringBefore(':') to (it.substringAfter(':').trim().substringBefore(' ').toLong() * 1024) }
        (values["SwapTotal"] ?: 0L) > 0L && (values["SwapFree"] ?: Long.MAX_VALUE) < 50 * mb
    }.getOrDefault(false)

    private fun fileBitrate(bytes: Long, durationMs: Long): Long {
        if (bytes <= 0 || durationMs <= 0) return 0L
        // The ratio is a hint, never an absolute file position; avoid size * 8000 overflow.
        val bps = bytes.toDouble() / durationMs * 8000.0
        return if (bps >= 1 && bps <= 400_000_000) bps.toLong() else 0L
    }

    private fun writeTransportMetric(extra: Map<String,Any> = emptyMap()) {
        diagnosticWriter?.submit(mapOf("foreground" to diagnosticForeground,
            "sessionLifecycle" to if(owner?.closed == true) "closed" else "active") + extra)
    }

    private fun releasePlayer() {
        preparationCheckpoint(true)
        handler.removeCallbacks(tick)
        handler.removeCallbacks(rightHeld)
        handler.removeCallbacks(hideNextQuestion)
        handler.removeCallbacks(hideScrub)
        scrub.stop()
        if(rebufferStartedMs >= 0) {
            rebufferTotalMs += SystemClock.elapsedRealtime()-rebufferStartedMs; rebufferStartedMs = -1L
        }
        owner?.stats?.stopUiMonitoring()
        val p = player
        if (!receipt) {
            receipt = true
            val result = Intent("com.mxtech.intent.result.VIEW")
                .putExtra("end_by", if (completed && !failed) "playback_completion" else "user")
                .putExtra("ltv_nuvio", true)
                .putExtra("ltv_next", playNext)
                .putExtra("ltv_broken", broken)
                .putExtra("ltv_broken_format", brokenFormat)
                .putExtra("position", p?.currentPosition ?: 0L)
                .putExtra("duration", (p?.duration ?: 0L).coerceAtLeast(0L))
            // Failed initialization must not overwrite an existing resume point with zero.
            setResult(if (failed && !broken) RESULT_CANCELED else RESULT_OK, result)
        }
        player = null
        keeper?.detach(); keeper = null
        if (::playerView.isInitialized) playerView.player = null
        try { p?.release() } catch (error: RuntimeException) {
            owner?.stats?.event("player_release_warning",mapOf("type" to error.javaClass.simpleName))
            android.util.Log.w("LtvPlayback","player_release_warning type=${error.javaClass.simpleName}")
        }
        writeTransportMetric(mapOf("final" to true, "rebuffers" to rebuffers, "rebufferTimeMs" to rebufferTotalMs))
        if (p != null) {
            ParallelRangeDataSource.releaseRetainedSession()
            PrefetchWindowStore.clear()
        }
    }

    override fun onResume() { super.onResume(); preparationBaseline = preparationStats.playbackStats?.totalPlayTimeMs ?: 0L; diagnosticForeground = true; owner?.stats?.event("activity_foreground", mapOf("foreground" to true)) }
    override fun onPause() { if (scrub.active) { scrub.stop(); endScrub(false) }; preparationCheckpoint(true); diagnosticForeground = false; owner?.stats?.event("activity_foreground", mapOf("foreground" to false)); super.onPause() }
    override fun onStop() {
        player?.pause()
        // Leaving without BACK/HOME (Google TV home, input switch, standby) must not keep the 4K/DV
        // decoder and the read-ahead buffers: finish() records the resume position and releases them.
        if (!isChangingConfigurations && !isFinishing) {
            owner?.stats?.event("activity_stopped_close", emptyMap())
            finish()
        }
        super.onStop()
    }
    override fun finish() {
        // ActivityManager captures the result during finish(), before onDestroy().
        if (player == null && !receipt) failed = true
        releasePlayer()
        super.finish()
    }
    override fun onDestroy() {
        MemoryPressure.removeListener(diagnosticTrimListener)
        releasePlayer()
        val session = owner
        session?.onClose = null
        LtvNuvioSession.end(session?.id)
        diagnosticWriter?.close(mapOf("final" to true, "sessionClosed" to true, "foreground" to false,
            "sessionLifecycle" to "closed", "diagnosticPhase" to "closed", "rebuffers" to rebuffers, "rebufferTimeMs" to rebufferTotalMs))
        diagnosticWriter = null
        videoDiagnostics?.close()
        videoDiagnostics = null
        owner = null
        super.onDestroy()
    }
}
