package com.rungic.helper.gateway

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.FilterOutputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList

// The data pool shut down under a stream that is just opening (X70 2026-12-25 11:45:26Z). The gateway
// closing its side under one (11:38:54Z) and the link coming back: GatewayLinkTest.
class DataPoolTest {
    @get:Rule val escaped = EscapedExceptions()

    private val tls = GatewayTls(GatewayIdentity.generate(), socket = { HookedSocket().also { sockets += it } })
    private val sockets = CopyOnWriteArrayList<HookedSocket>()
    private val closers = mutableListOf<AutoCloseable>()

    @After
    fun tearDown() = closers.reversed().forEach { runCatching { it.close() } }

    /** A plain socket (under the TLS one) that runs [beforeWrite], once, before it sends anything more. */
    private class HookedSocket : Socket() {
        @Volatile var beforeWrite: (() -> Unit)? = null

        override fun getOutputStream(): OutputStream {
            val out = super.getOutputStream()
            return object : FilterOutputStream(out) {
                private fun hook() = beforeWrite?.let { beforeWrite = null; it() }
                override fun write(b: Int) { hook(); out.write(b) }
                override fun write(b: ByteArray, off: Int, len: Int) { hook(); out.write(b, off, len) }
            }
        }
    }

    @Test
    fun aStreamOpeningWhileThePoolShutsDownIsDropped() {
        val gw = FakeGateway { }.also { closers += it }
        val service = ServerSocket(0, 10, InetAddress.getLoopbackAddress()).also { closers += it }
        val log = CopyOnWriteArrayList<String>()
        val name = "com.rungic.calls.v1"
        val pool = DataPool(dial = { tls.connect(gw.route, ALPN_DATA, gw.id) }, services = mapOf(name to service.localPort), log = { log += it })
        closers += AutoCloseable { pool.shutdown() }
        pool.start()
        assertTrue(eventually { pool.idleCount == 2 })
        val data = gw.next(ALPN_DATA)!!
        // The helper took the open and is about to answer it: the pool is shut down right then.
        sockets.first { it.localPort == data.socket.port }.beforeWrite = { pool.shutdown() }
        data.write("""{"open":"$name"}""")
        data.socket.soTimeout = 5_000
        assertEquals("""{"ok":true}""", LineChannel.readRaw(data.socket.inputStream, 100))
        assertNull("closed towards the gateway", runCatching { LineChannel.readRaw(data.socket.inputStream, 100) }.getOrElse { "$it; escaped: ${escaped.all}" })
        service.soTimeout = 5_000
        assertEquals("closed towards the service", -1, service.accept().apply { soTimeout = 5_000 }.getInputStream().read())
        assertTrue(eventually { pool.active == 0 })
        assertEquals(log.toString(), 1, log.count { name in it })
        // Asked again after that: nothing is dialled, nothing thrown.
        val dialled = sockets.size
        pool.want(3)
        pool.start()
        Thread.sleep(300)
        assertEquals(dialled, sockets.size)
    }
}
