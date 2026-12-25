package com.nuvio.tv.ui.screens.player

import android.os.Handler
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.util.Util
import androidx.media3.decoder.ffmpeg.FfmpegLibrary
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.ForwardingAudioSink
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector

/**
 * Playback speed for sound that goes to the receiver undecoded (Dolby, DTS over
 * HDMI). Such sound cannot be sped up, and the player silently falls back to 1x.
 * At another speed the sound is decoded here instead; at 1x it goes out
 * undecoded again. Sound that is decoded anyway is never touched.
 */
@androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
internal class LtvAudioSpeed(private val output: Output) {
    interface Output {
        val speedNow: Float
        fun apply(speed: Float)
        /** Chooses the sound decoder again, after [decode] changed. */
        fun reselect()
        /** The selected sound track can be decoded by the built-in decoder. */
        fun canDecode(): Boolean
        fun notice(text: String)
        fun checkLater()
    }

    @Volatile var decode = false
        private set
    private var wanted = 1f
    private var undecoded = false
    private var switching = false

    fun choose(speed: Float) {
        wanted = speed
        if (speed == 1f) {
            output.apply(1f)
            if (decode) switchTo(false)
            return
        }
        if (undecoded) startDecoding()
        output.apply(speed)
        output.checkLater()
    }

    fun audioOutput(undecoded: Boolean) {
        this.undecoded = undecoded
        if (wanted == 1f) return
        if (undecoded) {
            startDecoding()
        } else {
            switching = false
            if (output.speedNow != wanted) output.apply(wanted)
        }
    }

    /** Decoding made the player leave the sound track that was playing. */
    fun trackLost() {
        if (switching) giveUp()
    }

    fun check() {
        if (wanted != 1f && output.speedNow != wanted) giveUp()
    }

    private fun startDecoding() {
        if (decode || !output.canDecode()) return
        switching = true
        output.notice("倍速播放时声音改为普通输出，回到 1x 恢复杜比/DTS")
        switchTo(true)
    }

    private fun giveUp() {
        wanted = 1f
        switching = false
        output.apply(1f)
        if (decode) switchTo(false)
        output.notice("这条音轨不能变速，已恢复 1x")
    }

    private fun switchTo(value: Boolean) {
        decode = value
        output.reselect()
    }

    /** Hides the undecoded way and the device decoder, so the built-in one is chosen. */
    fun sink(sink: AudioSink): AudioSink = object : ForwardingAudioSink(sink) {
        private fun hidden(format: Format) = decode && decodable(format.sampleMimeType)
        override fun supportsFormat(format: Format) = !hidden(format) && super.supportsFormat(format)
        override fun getFormatSupport(format: Format) =
            if (hidden(format)) AudioSink.SINK_FORMAT_UNSUPPORTED else super.getFormatSupport(format)
    }

    fun selector(selector: MediaCodecSelector) = MediaCodecSelector { mime, secure, tunneling ->
        if (decode && decodable(mime)) emptyList() else selector.getDecoderInfos(mime, secure, tunneling)
    }

    companion object {
        private fun decodable(mime: String?) = mime != null && mime != "audio/raw" &&
            mime.startsWith("audio/") && FfmpegLibrary.supportsFormat(mime)

        private fun selected(tracks: Tracks): Format? = tracks.groups
            .firstOrNull { it.type == C.TRACK_TYPE_AUDIO && it.isSelected }
            ?.let { group -> (0 until group.length).firstOrNull(group::isTrackSelected)?.let(group::getTrackFormat) }

        /** Connects [create]'s player; the returned player is the one the controls use. */
        fun attach(exo: ExoPlayer, link: Link): Player {
            val handler = Handler(Looper.getMainLooper())
            val speed = link.speed
            var before: Format? = null
            link.exo = exo
            link.onReselect = {
                before = selected(exo.currentTracks)
                (exo.trackSelector as? DefaultTrackSelector)?.let {
                    // Any changed parameter makes the player choose again.
                    it.setParameters(it.buildUponParameters().setAllowInvalidateSelectionsOnRendererCapabilitiesChange(
                        !it.parameters.allowInvalidateSelectionsOnRendererCapabilitiesChange))
                }
            }
            val check = Runnable { if (link.exo != null) speed.check() }
            link.onCheckLater = { handler.removeCallbacks(check); handler.postDelayed(check, 4000) }
            exo.addAnalyticsListener(object : AnalyticsListener {
                override fun onAudioTrackInitialized(eventTime: AnalyticsListener.EventTime, config: AudioSink.AudioTrackConfig) {
                    speed.audioOutput(!Util.isEncodingLinearPcm(config.encoding))
                    android.util.Log.i("LtvPlayback", "audio_output encoding=${config.encoding} decode=${speed.decode} speed=${exo.playbackParameters.speed}")
                }
            })
            exo.addListener(object : Player.Listener {
                override fun onTracksChanged(tracks: Tracks) {
                    if (speed.decode && selected(tracks)?.id != before?.id) speed.trackLost()
                }
            })
            return object : ForwardingPlayer(exo) {
                override fun setPlaybackParameters(parameters: PlaybackParameters) = speed.choose(parameters.speed)
                override fun setPlaybackSpeed(value: Float) = speed.choose(value)
            }
        }
    }

    /** The player does not exist yet when its renderers are made. */
    class Link(private val show: (String) -> Unit) : Output {
        val speed = LtvAudioSpeed(this)
        var exo: ExoPlayer? = null
        var onReselect: () -> Unit = {}
        var onCheckLater: () -> Unit = {}
        override val speedNow get() = exo?.playbackParameters?.speed ?: 1f
        override fun apply(speed: Float) { exo?.playbackParameters = PlaybackParameters(speed) }
        override fun reselect() = onReselect()
        override fun canDecode() = decodable(exo?.let { selected(it.currentTracks) }?.sampleMimeType)
        override fun notice(text: String) = show(text)
        override fun checkLater() = onCheckLater()
    }
}
