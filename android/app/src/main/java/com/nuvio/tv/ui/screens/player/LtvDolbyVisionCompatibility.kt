package com.nuvio.tv.ui.screens.player

import android.content.Context
import android.media.MediaCodecInfo.CodecProfileLevel
import android.media.MediaFormat
import android.net.Uri
import androidx.media3.common.ByteBufferDataReader
import androidx.media3.common.C
import androidx.media3.common.DataReader
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.ParserException
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorInput
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.ExtractorsFactory
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.mkv.MatroskaExtractor
import java.nio.ByteBuffer

/** Per-player missing-MKV-signalling repair. Standard DV and every non-MKV extractor are untouched. */
@androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
internal class LtvDolbyVisionCompatibility(
    private val supported: (Format) -> Boolean = { f ->
        MediaCodecSelector.DEFAULT.getDecoderInfos(MimeTypes.VIDEO_DOLBY_VISION, false, false)
            .any { profile5(it) && it.isFormatSupported(f) }
    },
    private val event: (String) -> Unit = {}
) {
    companion object {
        /** Survives Format.buildUpon without overloading codecs/labels or creating a fake DV level. */
        internal object RecoveredProfile5
        internal fun recovered(format: Format) = format.customData === RecoveredProfile5
        internal fun profile5(info: MediaCodecInfo) = info.mimeType == MimeTypes.VIDEO_DOLBY_VISION &&
            info.capabilities?.profileLevels?.any { it.profile == CodecProfileLevel.DolbyVisionProfileDvheStn } == true
        /** Whether some decoder here takes pure Dolby Vision; null when the device does not say. */
        fun deviceSupport(): Boolean? = runCatching {
            MediaCodecSelector.DEFAULT.getDecoderInfos(MimeTypes.VIDEO_DOLBY_VISION, false, false).any(::profile5)
        }.getOrNull()
        internal fun fail(reason: String, cause: Exception? = null): Nothing = throw
            ParserException.createForUnsupportedContainerFeature("DV_COMPAT:$reason").also { if(cause != null) it.addSuppressed(cause) }
        fun failureMessage(error: Throwable): String? = generateSequence(error) { it.cause }.take(12)
            .mapNotNull { it.message }.firstOrNull { it.startsWith("DV_COMPAT:") }?.let {
                when {
                    it.contains("UNSUPPORTED_DEVICE") -> "设备未提供支持此杜比视界Profile 5的解码路径，请选择其他资源"
                    it.contains("DECODER_CONFIGURATION") -> "杜比视界解码配置不受支持，已停止错误色彩播放"
                    else -> "检测到杜比视界数据，但缺少可安全恢复的格式信息，请选择其他资源"
                }
            }
    }
    @Volatile private var recoveredActive = false
    fun factory(delegate: ExtractorsFactory): ExtractorsFactory = object : ExtractorsFactory {
        private fun wrap(items: Array<Extractor>) = items.map { if(it is MatroskaExtractor) Mkv(it) else it }.toTypedArray()
        override fun createExtractors() = wrap(delegate.createExtractors())
        override fun createExtractors(uri: Uri, headers: Map<String, List<String>>) = wrap(delegate.createExtractors(uri, headers))
    }
    fun selector(delegate: MediaCodecSelector) = MediaCodecSelector { mime, secure, tunnel ->
        val all = delegate.getDecoderInfos(mime, secure, tunnel)
        if (recoveredActive && mime == MimeTypes.VIDEO_DOLBY_VISION) all.filter(::profile5) else all
    }
    fun adapter(delegate: MediaCodecAdapter.Factory) = MediaCodecAdapter.Factory { config ->
        if(recovered(config.format)) {
            if(!profile5(config.codecInfo) || !config.codecInfo.isFormatSupported(config.format)) fail("DECODER_CONFIGURATION")
            // Known RPU profile; DV level remains unknown. Do not synthesize dvhe.05.xx.
            config.mediaFormat.setInteger(MediaFormat.KEY_PROFILE, CodecProfileLevel.DolbyVisionProfileDvheStn)
        }
        try { delegate.createAdapter(config) }
        catch(error: Exception) {
            if(recovered(config.format)) fail("DECODER_CONFIGURATION",error)
            throw error
        }
    }
    class Renderers(context: Context, private val compatibility: LtvDolbyVisionCompatibility,
                    private val probe: LtvVideoDiagnostics?,
                    private val speed: LtvAudioSpeed? = null) : LtvPgsSubtitles.Renderers(context) {
        init {
            val selector = compatibility.selector(MediaCodecSelector.DEFAULT)
            val probed = probe?.selector(selector) ?: selector
            setMediaCodecSelector(speed?.selector(probed) ?: probed)
        }
        override fun buildAudioSink(context: Context, enableFloatOutput: Boolean, enableAudioTrackPlaybackParams: Boolean): AudioSink? =
            super.buildAudioSink(context, enableFloatOutput, enableAudioTrackPlaybackParams)?.let { speed?.sink(it) ?: it }
        override fun getCodecAdapterFactory(): MediaCodecAdapter.Factory {
            val original = super.getCodecAdapterFactory()
            return compatibility.adapter(probe?.adapter(original) ?: original)
        }
    }
    private inner class Mkv(private val delegate: Extractor) : Extractor by delegate {
        private val videos = ArrayList<Video>()
        override fun init(output: ExtractorOutput) {
            delegate.init(object : ExtractorOutput by output {
                override fun track(id: Int, type: Int): TrackOutput {
                    val target = output.track(id, type)
                    if(type != C.TRACK_TYPE_VIDEO) return target
                    return Video(target).also { videos.add(it) }
                }
            })
        }
        override fun read(input: ExtractorInput, position: PositionHolder): Int {
            val result = delegate.read(input, position)
            if(result == Extractor.RESULT_END_OF_INPUT) videos.forEach { it.endOfInput() }
            return result
        }
        override fun seek(position: Long, timeUs: Long) { videos.forEach { it.seek() }; delegate.seek(position,timeUs) }
        override fun release() { videos.clear(); recoveredActive=false; delegate.release() }
    }
    /** Bytes go directly to SampleQueue; only Format waits until the first sample's RPU is checked. */
    internal inner class Video(private val target: TrackOutput) : TrackOutput by target {
        private var pending: Format? = null
        private var scanner: LtvDv5Rpu.Scan? = null
        override fun format(format: Format) {
            if(format.sampleMimeType == MimeTypes.VIDEO_H265 && format.drmInitData == null && format.customData == null) {
                pending=format; scanner=LtvDv5Rpu.Scan()
            } else { pending=null; scanner=null; recoveredActive=recovered(format); target.format(format) }
        }
        override fun sampleData(input: DataReader, length: Int, allowEndOfInput: Boolean, sampleDataPart: Int): Int {
            val scan = scanner
            if(scan == null || sampleDataPart != TrackOutput.SAMPLE_DATA_PART_MAIN) return target.sampleData(input,length,allowEndOfInput,sampleDataPart)
            val tee = object : ByteBufferDataReader {
                override fun supportsByteBufferRead() = input is ByteBufferDataReader && input.supportsByteBufferRead()
                override fun read(buffer: ByteArray, offset: Int, length: Int): Int = input.read(buffer,offset,length).also {
                    if(it > 0) for(i in offset until offset+it) scan.accept(buffer[i].toInt() and 255)
                }
                override fun read(buffer: ByteBuffer, length: Int): Int {
                    val source = input as ByteBufferDataReader
                    val start = buffer.position()
                    return source.read(buffer,length).also { count -> if(count > 0) {
                        val view=buffer.duplicate(); view.position(start); view.limit(start+count)
                        while(view.hasRemaining()) scan.accept(view.get().toInt() and 255)
                    } }
                }
            }
            return target.sampleData(tee,length,allowEndOfInput,sampleDataPart)
        }
        override fun sampleData(data: ParsableByteArray, length: Int, sampleDataPart: Int) {
            if(sampleDataPart == TrackOutput.SAMPLE_DATA_PART_MAIN) scanner?.let { scan ->
                for(i in data.position until data.position+length) scan.accept(data.data[i].toInt() and 255)
            }
            target.sampleData(data,length,sampleDataPart)
        }
        override fun sampleMetadata(timeUs: Long, flags: Int, size: Int, offset: Int, cryptoData: TrackOutput.CryptoData?) {
            publish(offset,cryptoData != null)
            target.sampleMetadata(timeUs,flags,size,offset,cryptoData)
        }
        private fun publish(offset: Int = 0, encrypted: Boolean = false) {
            val source = pending ?: return
            val scan = scanner ?: return
            scan.finish()
            val format = if(!encrypted && scan.found && !scan.invalid && offset == 0) {
                val restored=source.buildUpon().setSampleMimeType(MimeTypes.VIDEO_DOLBY_VISION)
                    .setCodecs(null).setCustomData(RecoveredProfile5).build()
                if(!supported(restored)) { event("unsupported_device"); fail("UNSUPPORTED_DEVICE") }
                recoveredActive=true; event("profile5_from_crc_valid_rpu"); restored
            } else {
                if(!encrypted && (scan.invalid || scan.found)) { event("invalid_or_unsupported_rpu"); fail("INVALID_OR_UNSUPPORTED_RPU") }
                recoveredActive=false; source
            }
            try { target.format(format) }
            catch(error: Exception) {
                if(recovered(format)) fail("FORMAT_PUBLICATION",error)
                throw error
            }
            pending=null; scanner=null
        }
        fun seek() { if(pending != null) scanner=LtvDv5Rpu.Scan() }
        fun endOfInput() { publish() }
    }
}
