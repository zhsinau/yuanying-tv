package com.nuvio.tv.core.network

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper

/**
 * What Android itself knows about the connection: whether the default network
 * reaches the internet (its own validation check) and when that was last lost.
 * Reading it costs nothing; nothing here probes on its own.
 */
object NetworkWatch {
    @Volatile var online = true; private set
    /** Last time the network was lost or stopped reaching the internet. */
    @Volatile var lastLost = 0L; private set
    @Volatile private var started = false
    private const val LEAD_MS = 60_000L
    /** Called on the main thread when the internet is back after a loss. */
    @Volatile var onRestored: (() -> Unit)? = null

    fun start(context: Context) {
        if (started) return
        started = true
        val cm = context.applicationContext.getSystemService(ConnectivityManager::class.java) ?: return
        val main = Handler(Looper.getMainLooper())
        fun update(up: Boolean) {
            val was = online
            online = up
            if (!up) lastLost = System.currentTimeMillis()
            if (up && !was) {
                // Timeouts just before Android noticed the loss were the outage too.
                UnreachableAddresses.forgetSince(lastLost - LEAD_MS)
                main.post { onRestored?.invoke() }
            }
        }
        try {
            online = cm.getNetworkCapabilities(cm.activeNetwork)
                ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) ?: false
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) =
                    update(caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED))
                override fun onLost(network: Network) = update(false)
            })
        } catch (_: Exception) {
            online = true // Unknown: let the explicit probe decide.
        }
    }

    /** Lost at any moment since [since], or not reaching the internet now. */
    fun disturbedSince(since: Long) = !online || lastLost >= since
}
