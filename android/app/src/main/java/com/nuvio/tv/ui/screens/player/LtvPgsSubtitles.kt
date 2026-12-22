package com.nuvio.tv.ui.screens.player

import android.content.Context
import android.os.Looper
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.text.TextOutput
import androidx.media3.exoplayer.text.TextRenderer
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.text.DefaultSubtitleParserFactory
import androidx.media3.extractor.text.SubtitleParser

/** Only PGS stays raw in SampleQueue; the stock selected-track decoder never serializes its bitmap to PNG. */
@androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
internal object LtvPgsSubtitles : SubtitleParser.Factory {
    private val delegate = DefaultSubtitleParserFactory()
    override fun supportsFormat(format: Format) = format.sampleMimeType != MimeTypes.APPLICATION_PGS && delegate.supportsFormat(format)
    override fun create(format: Format): SubtitleParser { require(supportsFormat(format)); return delegate.create(format) }
    override fun getCueReplacementBehavior(format: Format): Int { require(supportsFormat(format)); return delegate.getCueReplacementBehavior(format) }
    fun extractors() = DefaultExtractorsFactory().setSubtitleParserFactory(this)

    open class Renderers(context: Context) : DefaultRenderersFactory(context) {
        override fun buildTextRenderers(context: Context, output: TextOutput, outputLooper: Looper,
                                       extensionRendererMode: Int, out: ArrayList<Renderer>) {
            val first = out.size
            super.buildTextRenderers(context, output, outputLooper, extensionRendererMode, out)
            for (i in first until out.size) (out[i] as? TextRenderer)?.experimentalSetLegacyDecodingEnabled(true)
        }
    }
}
