package com.nuvio.tv.ui.screens.player

import com.nuvio.tv.core.network.UnreachableAddresses
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Response
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit

/**
 * A server that accepts a small request and does not answer it is left after [ANSWER_MS]; another
 * one is asked in the time that remains. Answers normally take under a second.
 */
internal object LtvSilentServer {
    const val ANSWER_MS = 3_500

    fun install(builder: OkHttpClient.Builder, answerMs: Int = ANSWER_MS): OkHttpClient.Builder = builder
        .addInterceptor { chain -> ask(chain, answerMs) }
        .addNetworkInterceptor { chain ->
            try { chain.proceed(chain.request()) } catch (silent: SocketTimeoutException) {
                chain.connection()?.route()?.socketAddress?.let(UnreachableAddresses::avoid)
                throw silent
            }
        }

    private fun ask(chain: Interceptor.Chain, answerMs: Int): Response = try {
        chain.withReadTimeout(answerMs, TimeUnit.MILLISECONDS).proceed(chain.request())
    } catch (silent: SocketTimeoutException) {
        // Servers that do not connect are LtvConnectRetry's.
        if (chain.call().isCanceled() || PlaybackNetworkFailure.isConnectFailure(silent)) throw silent
        chain.proceed(chain.request())
    }
}
