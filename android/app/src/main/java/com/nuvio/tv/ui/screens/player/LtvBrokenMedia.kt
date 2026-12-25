package com.nuvio.tv.ui.screens.player

import androidx.media3.common.ParserException
import androidx.media3.common.PlaybackException
import java.io.EOFException

/**
 * A file whose sound or picture ends early: the player holds all it may load of
 * one track and waits for the other. It says so itself, and only when nothing
 * is being loaded, so a slow or lost connection is never taken for it.
 */
internal object LtvBrokenMedia {
    fun isBroken(error: Throwable?): Boolean =
        !PlaybackNetworkFailure.hasNetworkCause(error) &&
            generateSequence(error) { it.cause }.take(12).any {
                it is IllegalStateException && it.message?.contains("stuck buffering and not loading") == true
            }

    /** The file's own data stops in the middle of an element; reading again ends at the same place. */
    private fun cutOff(error: Throwable?): Boolean = !PlaybackNetworkFailure.hasNetworkCause(error) &&
        generateSequence(error) { it.cause }.take(12).any { cause ->
            cause is EOFException && cause.stackTrace.firstOrNull()?.className?.startsWith("androidx.media3.extractor.") == true
        }

    /** Everything there is has been shown and only the last moments are missing: that is the end of the film. */
    fun endsHere(error: Throwable?, positionMs: Long, durationMs: Long): Boolean =
        durationMs > 60_000 && durationMs - positionMs <= 30_000 && cutOff(error)

    /** Why this file cannot be played here at all, or null: a lost connection never counts. */
    fun unplayable(error: PlaybackException, started: Boolean): String? = when {
        PlaybackNetworkFailure.hasNetworkCause(error) -> null
        started && cutOff(error) -> "这个文件不完整（后面缺了一段）"
        isBroken(error) -> "这个文件是坏的（声音或画面不完整）"
        LtvDolbyVisionCompatibility.failureMessage(error) != null -> "这台设备放不了这个文件的杜比视界"
        error.errorCode == PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED ||
            error.errorCode == PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES ->
            "这台设备不支持这个文件的格式"
        !started && (error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED ||
            error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED) ->
            "这个文件打不开（文件坏了）"
        else -> null
    }

    /**
     * What in the way this file was made this device cannot play, or null when the
     * file itself is damaged: files made the same way share the first, not the second.
     */
    fun formatProblem(error: PlaybackException): String? = when {
        PlaybackNetworkFailure.hasNetworkCause(error) -> null
        LtvDolbyVisionCompatibility.failureMessage(error) != null -> "dolby-vision"
        error.errorCode == PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED ||
            error.errorCode == PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES -> "decoder"
        error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED -> "container"
        // The reader calls a feature it does not know "malformed" too, and says which one.
        error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED ->
            generateSequence<Throwable>(error) { it.cause }.take(12)
                .filterIsInstance<ParserException>().mapNotNull { it.message }
                .map { it.substringBefore("{").trim() }.firstOrNull { it.endsWith("not supported") }
        else -> null
    }
}
