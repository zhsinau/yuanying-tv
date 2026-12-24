package com.nuvio.tv.ui.screens.player

import com.nuvio.tv.core.network.UnreachableAddresses
import java.net.InetAddress
import java.net.Socket
import java.security.KeyStore
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/**
 * Some servers accept a connection and then never answer the TLS handshake, which would wait out
 * the read timeout. The handshake gets the same limit as the connect. OkHttp sets the read timeout
 * of every request again after it, so nothing changes for the data itself.
 */
internal class LtvHandshakeLimit(private val delegate: SSLSocketFactory) : SSLSocketFactory() {
    override fun createSocket(s: Socket, host: String, port: Int, autoClose: Boolean): Socket =
        delegate.createSocket(s, host, port, autoClose).apply {
            soTimeout = if (UnreachableAddresses.needsPatience(host)) LtvConnectRetry.PATIENT_MS else LtvConnectRetry.CONNECT_MS
        }
    override fun getDefaultCipherSuites(): Array<String> = delegate.defaultCipherSuites
    override fun getSupportedCipherSuites(): Array<String> = delegate.supportedCipherSuites
    override fun createSocket(): Socket = delegate.createSocket()
    override fun createSocket(host: String, port: Int): Socket = delegate.createSocket(host, port)
    override fun createSocket(host: String, port: Int, localHost: InetAddress, localPort: Int): Socket = delegate.createSocket(host, port, localHost, localPort)
    override fun createSocket(host: InetAddress, port: Int): Socket = delegate.createSocket(host, port)
    override fun createSocket(address: InetAddress, port: Int, localAddress: InetAddress, localPort: Int): Socket = delegate.createSocket(address, port, localAddress, localPort)

    companion object {
        /** The system's own trust, as OkHttp uses when nothing is set. */
        val trust: X509TrustManager by lazy {
            TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(null as KeyStore?) }
                .trustManagers.filterIsInstance<X509TrustManager>().single()
        }
        fun system(): SSLSocketFactory =
            LtvHandshakeLimit(SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }.socketFactory)
    }
}
