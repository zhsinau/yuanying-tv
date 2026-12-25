package com.nuvio.tv.core.network

import java.io.ByteArrayOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * Asks public name servers for a Quark download host when no server from the usual lookup connects or delivers.
 *
 * The answer of the network's own name server stays the same for a minute, so a group of servers
 * that does not open connections from this home blocked every attempt for that long. Other name
 * servers name another group at once. Only used for that host name and only in that case.
 */
object OtherResolvers {
    private val servers = listOf("223.5.5.5", "119.29.29.29", "1.1.1.1", "8.8.8.8")
    private const val WAIT_MS = 1_500
    /** After the first answer: long enough for a second, different group. */
    private const val MORE_MS = 150L
    private const val KEEP_MS = 60_000L
    private const val RETRY_MS = 5_000L
    private val kept = ConcurrentHashMap<String, Pair<Long, List<InetAddress>>>()

    /** Test seam: one name server's answer. */
    @Volatile internal var ask: (server: String, host: String) -> List<InetAddress> = ::query

    fun covers(host: String) = host.endsWith(".quark.cn")

    @Synchronized fun lookup(host: String): List<InetAddress> {
        if (!covers(host)) return emptyList()
        val now = System.currentTimeMillis()
        kept[host]?.let { (until, found) -> if (now < until && (found.isEmpty() || found.any { !UnreachableAddresses.listed(it) })) return found }
        val answers = LinkedBlockingQueue<List<InetAddress>>()
        for (server in servers) Thread {
            answers.add(try { ask(server, host) } catch (_: Exception) { emptyList() })
        }.apply { isDaemon = true; name = "LtvOtherResolver"; start() }
        val found = LinkedHashMap<String, InetAddress>()
        var end = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(WAIT_MS.toLong())
        for (i in servers.indices) {
            val answer = answers.poll(end - System.nanoTime(), TimeUnit.NANOSECONDS) ?: break
            answer.filterNot(UnreachableAddresses::listed).forEach { found[it.hostAddress!!] = it }
            if (found.isNotEmpty()) end = minOf(end, System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(MORE_MS))
        }
        val list = found.values.toList()
        if (kept.size > 16) kept.clear()
        kept[host] = now + (if (list.isEmpty()) RETRY_MS else KEEP_MS) to list
        try { android.util.Log.i("LtvVerify", "{\"otherResolvers\":${list.size},\"tookMs\":${System.currentTimeMillis() - now}}") } catch (_: RuntimeException) {}
        return list
    }

    internal fun clear() { kept.clear(); ask = ::query }

    private fun query(server: String, host: String): List<InetAddress> = DatagramSocket().use { socket ->
        val id = (System.nanoTime() and 0xffff).toInt()
        val question = question(id, host)
        socket.soTimeout = WAIT_MS
        socket.connect(InetAddress.getByName(server), 53)
        socket.send(DatagramPacket(question, question.size))
        val packet = DatagramPacket(ByteArray(2048), 2048)
        socket.receive(packet)
        answers(packet.data.copyOf(packet.length), id, host)
    }

    internal fun question(id: Int, host: String): ByteArray = ByteArrayOutputStream().apply {
        write(byteArrayOf((id shr 8).toByte(), id.toByte(), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0))
        for (label in host.split('.')) { val bytes = label.toByteArray(Charsets.US_ASCII); write(bytes.size); write(bytes) }
        write(byteArrayOf(0, 0, 1, 0, 1))
    }.toByteArray()

    /** The IPv4 addresses in a reply to [id]; empty for anything unexpected. */
    internal fun answers(data: ByteArray, id: Int, host: String): List<InetAddress> {
        fun u8(at: Int) = data[at].toInt() and 255
        fun u16(at: Int) = (u8(at) shl 8) or u8(at + 1)
        try {
            if (data.size < 12 || u16(0) != id || u8(2) and 0x80 == 0 || u8(3) and 15 != 0) return emptyList()
            fun afterName(from: Int): Int {
                var at = from
                while (true) {
                    val n = u8(at)
                    if (n == 0) return at + 1
                    if (n and 0xc0 == 0xc0) return at + 2
                    at += n + 1
                }
            }
            var at = 12
            repeat(u16(4)) { at = afterName(at) + 4 }
            val out = ArrayList<InetAddress>()
            repeat(u16(6)) {
                at = afterName(at)
                val type = u16(at); val length = u16(at + 8)
                at += 10
                if (type == 1 && length == 4) out += InetAddress.getByAddress(host, data.copyOfRange(at, at + 4))
                at += length
            }
            return out
        } catch (_: IndexOutOfBoundsException) { return emptyList() }
    }
}
