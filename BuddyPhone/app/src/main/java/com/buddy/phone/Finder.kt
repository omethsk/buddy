package com.buddy.phone

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Finds Buddy on the local Wi-Fi (the Mac announces itself as _buddy._tcp). Returns "ip:port" or null. */
object Finder {
    fun find(ctx: Context, seconds: Long = 6): String? {
        val nsd = ctx.getSystemService(Context.NSD_SERVICE) as NsdManager
        val done = CountDownLatch(1)
        var result: String? = null
        val listener = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(s: NsdServiceInfo) {
                if (result != null) return
                @Suppress("DEPRECATION")
                nsd.resolveService(s, object : NsdManager.ResolveListener {
                    override fun onServiceResolved(r: NsdServiceInfo) {
                        val ip = r.host?.hostAddress ?: return
                        if (ip.contains(":")) return   // skip IPv6
                        if (result == null) { result = "$ip:${r.port}"; done.countDown() }
                    }
                    override fun onResolveFailed(s: NsdServiceInfo, code: Int) {}
                })
            }
            override fun onServiceLost(s: NsdServiceInfo) {}
            override fun onDiscoveryStarted(t: String) {}
            override fun onDiscoveryStopped(t: String) {}
            override fun onStartDiscoveryFailed(t: String, code: Int) { done.countDown() }
            override fun onStopDiscoveryFailed(t: String, code: Int) {}
        }
        return try {
            nsd.discoverServices("_buddy._tcp", NsdManager.PROTOCOL_DNS_SD, listener)
            done.await(seconds, TimeUnit.SECONDS)
            result
        } catch (e: Exception) { null } finally { runCatching { nsd.stopServiceDiscovery(listener) } }
    }
}
