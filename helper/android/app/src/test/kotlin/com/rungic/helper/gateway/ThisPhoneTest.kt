// SPDX-License-Identifier: MIT
package com.rungic.helper.gateway

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.security.SecureRandom
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.random.Random

// The gateway on this phone itself (docs/123 §10a, `role: confirm`): the helper is only its 一致 /
// 不一致 and its 配对连接 list. No cable, no services token, no data connections, no "no network";
// deep sleep is not silence; the next try never more than 15 s away.
class ThisPhoneTest {
    @get:Rule val escaped = EscapedExceptions()

    private val identity = GatewayIdentity.generate()
    private val tls = GatewayTls(identity)
    private val closers = mutableListOf<AutoCloseable>()

    @After
    fun tearDown() = closers.reversed().forEach { runCatching { it.close() } }

    /** A phone without a network, with a services token, whose two clocks the test moves. */
    private class Env : GatewayEnv {
        override val phone = PhoneInfo("G100", "motorola G100", "0.1.0")
        @Volatile var slept = 0L
        override fun token() = "s3cret-token-value"
        override fun networkAvailable() = false
        override fun usbPlugged() = true
        override fun now() = System.currentTimeMillis() + slept
    }

    private class Recorder : LinkListener {
        val statuses = CopyOnWriteArrayList<LinkStatus>()
        override fun status(status: LinkStatus) { statuses += status }
        fun last() = statuses.lastOrNull()
    }

    private class Control {
        val hellos = CopyOnWriteArrayList<JSONObject>()
        val frames = CopyOnWriteArrayList<JSONObject>()
        val connections = CopyOnWriteArrayList<FakeGateway.Conn>()
    }

    /** As phone_link.py in confirm mode, but it takes rl-phone-data/1, so that a dial would show; [role]
     * null: an older gateway's info. */
    private fun gateway(control: Control = Control(), role: String? = "confirm") = FakeGateway { conn ->
        control.connections += conn
        while (true) {
            val frame = conn.read() ?: break
            control.frames += frame
            when (frame.optString("op")) {
                "info" -> conn.write(JSONObject().put("id", 1).put("ok", true).put("product", "rungic-gateway")
                    .put("name", "G100").put("host", "container").put("gatewayId", id).apply { role?.let { put("role", it) } })
                "register.begin" -> conn.write(JSONObject().put("id", 2).put("ok", true).put("nonce", ByteArray(32).also(SecureRandom()::nextBytes).toHex()))
                "register.reveal" -> conn.write("""{"id":3,"ok":true}""")
                "register.confirm" -> conn.write("""{"id":4,"ok":true,"name":"G100"}""")
                "hello" -> {
                    control.hellos += frame
                    conn.write("""{"id":1,"ok":true,"name":"G100","host":"container","sendToken":false}""")
                }
                "ping" -> conn.write("""{"op":"pong"}""")
            }
        }
    }.also { closers += it }

    private fun link(gw: FakeGateway, recorder: Recorder, env: Env, timing: LinkTiming = LinkTiming()) =
        GatewayLink(tls, Registered(gw.address, gw.id, "G100", 1, confirmOnly = true), env, recorder, timing = timing)
            .also { closers += AutoCloseable { it.stop() }; it.start() }

    private fun connected(recorder: Recorder) = eventually { recorder.last()?.phase == LinkPhase.CONNECTED }

    @Test
    fun aLoopbackAddressHasOneRouteAndNoCable() {
        assertEquals(listOf(Route(Via.LOCAL, "127.0.0.1", 47390)), Route.all(GatewayAddress.HERE))
        assertEquals("local", Via.LOCAL.wire)
        assertEquals(listOf(Route.usb, Route(Via.WIFI, "192.0.2.5", 47390)), Route.all(GatewayAddress("192.0.2.5")))
        assertTrue(GatewayAddress("::1").loopback && GatewayAddress("localhost").loopback)
        assertFalse(GatewayAddress("127.example.org").loopback)
    }

    @Test
    fun registeringKeepsWhatTheGatewaySaysItIs() {
        for ((role, confirmOnly) in listOf("confirm" to true, "gateway" to false, null to false)) {
            val gw = gateway(role = role)
            val pending = GatewayRegistration(tls, identity, PhoneInfo("G100", "m", "1")).begin(gw.address)
            assertEquals(Via.LOCAL, pending.via)
            assertEquals("$role", confirmOnly, pending.confirm().confirmOnly)
        }
    }

    @Test
    fun anotherPhonesOwnGatewayDoesNotTakeThisHelper() {
        val control = Control()
        val gw = gateway(control)
        val elsewhere = GatewayRegistration(tls, identity, PhoneInfo("X70", "m", "1"), routes = { listOf(gw.route) })
        val failure = runCatching { elsewhere.begin(GatewayAddress("192.0.2.9", gw.port)) }.exceptionOrNull() as GatewayException
        assertTrue("${failure.problem}", failure.problem is Problem.NotPhoneGateway)
        assertTrue("nothing registered there", control.frames.none { it.optString("op") == "register.begin" })
    }

    @Test
    fun lookingForItFindsOnlyAGatewayThatWantsTheHelperToConfirm() {
        val registration = GatewayRegistration(tls, identity, PhoneInfo("G100", "m", "1"))
        assertTrue(registration.isHere(gateway().address))
        assertFalse("an ordinary gateway", registration.isHere(gateway(role = "gateway").address))
        assertFalse("nothing listens", registration.isHere(GatewayAddress("127.0.0.1",
            ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { it.localPort })))
        val silent = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).also { closers += it }
        val started = System.nanoTime()
        assertFalse("something that says nothing", registration.isHere(GatewayAddress("127.0.0.1", silent.localPort)))
        assertTrue("and soon", (System.nanoTime() - started) / 1_000_000 < 5_000)
    }

    @Test
    fun itConnectsWithoutANetworkAndGivesNoTokenAndNoDataConnections() {
        val control = Control()
        val recorder = Recorder()
        val gw = gateway(control)
        val link = link(gw, recorder, Env())
        assertTrue(connected(recorder))
        assertEquals(Via.LOCAL, recorder.last()!!.via)
        val hello = control.hellos.single()
        assertTrue("no hash of the services token", hello.isNull("tokenHash"))
        assertEquals("local", hello.getString("via"))
        control.connections.last().write("""{"event":"streams","want":2}""")
        Thread.sleep(500)
        assertEquals("no data connection, asked or not", 1, gw.accepted.size)
        assertEquals(0, link.idleDataConnections)
    }

    @Test
    fun aNewNetworkOrServicesTokenIsNoReasonToConnectAgain() {
        val control = Control()
        val recorder = Recorder()
        val link = link(gateway(control), recorder, Env())
        assertTrue(connected(recorder))
        link.routeChanged()
        Thread.sleep(500)
        assertEquals(1, control.hellos.size)
        assertEquals(LinkPhase.CONNECTED, recorder.last()!!.phase)
    }

    @Test
    fun deepSleepIsNotSilence() {
        val control = Control()
        val recorder = Recorder()
        val env = Env()
        link(gateway(control), recorder, env, LinkTiming(tickMs = 50))
        assertTrue(connected(recorder))
        env.slept = 3_600_000 // the wall clock an hour on; the clock that stops in deep sleep is not
        Thread.sleep(500)
        assertEquals("the same connection", 1, control.hellos.size)
        assertEquals(LinkPhase.CONNECTED, recorder.last()!!.phase)
    }

    @Test
    fun theNextTryIsNeverMoreThan15SecondsAway() {
        assertEquals(15_000, GatewayLink.capMs(Registered(GatewayAddress.HERE, "ab", "G100", 1, confirmOnly = true)))
        assertEquals(60_000, GatewayLink.capMs(Registered(GatewayAddress("192.0.2.5"), "ab", "host-a", 1)))
        val backoff = Backoff(Random(1), capMs = 15_000)
        val steps = List(10) { backoff.next() }
        assertTrue("$steps", steps.all { it <= 15_000 } && steps.last() >= 12_000)
    }
}
