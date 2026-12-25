package com.nuvio.tv.core.network

import okhttp3.Dns
import java.net.Inet4Address
import java.net.InetAddress

/**
 * Custom DNS that reorders resolved addresses to place IPv4 (Inet4Address)
 * before IPv6 (Inet6Address). This avoids 60s timeout delays on networks
 * with broken IPv6 routing (issue #651).
 */
class IPv4FirstDns(private val delegate: Dns = Dns.SYSTEM, private val limit: Int = Int.MAX_VALUE) : Dns {
    override fun lookup(hostname: String): List<InetAddress> {
        var addresses = delegate.lookup(hostname)
        // This answer stays for a minute; when none of its servers connects or delivers, others name a different group now.
        if (OtherResolvers.covers(hostname) && (UnreachableAddresses.noneConnects(hostname, addresses) ||
                UnreachableAddresses.allAvoided(hostname, addresses)))
            addresses = addresses + OtherResolvers.lookup(hostname).filter { it !in addresses }
        // Servers that worked lately go first, servers that never connect go last-resort only.
        return UnreachableAddresses.arrange(hostname, addresses.sortedBy { if (it is Inet4Address) 0 else 1 }).take(limit)
    }
}
