// SPDX-License-Identifier: MIT
package com.rungic.helper.gateway

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * The helper beside the real Python gateway of its own phone (docs/123 §10a), which this starts itself
 * from the checkout in $RUNGIC_LINK_REPO (python3, openssl); skipped without it. `rungic-link pair`
 * stands in for the 连接电脑 page: both are the gateway's control socket.
 */
class ThisPhoneInteropTest {
    private val repo = System.getenv("RUNGIC_LINK_REPO")
    private val home: File by lazy { Files.createTempDirectory("rl").toFile() }
    private val port = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { it.localPort }
    private val address = GatewayAddress("127.0.0.1", port)
    private val started = mutableListOf<Process>()

    @After
    fun stopWhatWasStarted() {
        started.forEach { it.destroy(); it.waitFor(5, TimeUnit.SECONDS) }
        home.deleteRecursively()
    }

    private fun python(log: String, vararg args: String): Pair<Process, StringBuffer> {
        val process = ProcessBuilder(listOf("python3", *args)).apply {
            environment()["HOME"] = home.path
            environment()["XDG_RUNTIME_DIR"] = home.path
            environment()["PYTHONUNBUFFERED"] = "1"
            environment()["PYTHONDONTWRITEBYTECODE"] = "1"
            environment()["RUNGIC_PHONE_CONFIRM"] = "$home/.config/rungic-link/phone"
            environment().remove("XDG_CONFIG_HOME")
            environment().remove("XDG_STATE_HOME")
            redirectErrorStream(true)
        }.start().also { started += it }
        val out = StringBuffer()
        thread(isDaemon = true) {
            runCatching { process.inputStream.reader(Charsets.UTF_8).forEachChar { out.append(it) } }
            println("[$log] $out")
        }
        return process to out
    }

    private fun java.io.Reader.forEachChar(take: (Char) -> Unit) {
        while (true) take(read().takeIf { it >= 0 }?.toChar() ?: return)
    }

    private fun gateway(): Process {
        val (process, out) = python("gateway", "$repo/gateway/bin/rungic-link", "run")
        assertTrue("$out", eventually(20_000) { out.contains("listening on") })
        return process
    }

    private fun computer(name: String) = python(name, "-c", """
import json, sys
sys.path.insert(0, '$repo/gateway')
from rungic_link.client import Client, LinkFailure
try:
    print('PAIRED ' + json.dumps(Client('$home/$name').pair(('127.0.0.1', $port), '$name', confirm=lambda code, info: True)))
except LinkFailure as e:
    print('REFUSED ' + e.code)
""".trimIndent())

    @Test
    fun registeredOnceTheHelperShowsEveryRequestAlsoAfterAGatewayRestart() {
        assumeTrue("set RUNGIC_LINK_REPO", repo != null)
        File(home, ".config/rungic-link").mkdirs()
        File(home, ".config/rungic-link/config.json").writeText("""{"listen":"127.0.0.1","port":$port,"name":"G100"}""")
        var running = gateway()
        val identity = GatewayIdentity.generate()
        val tls = GatewayTls(identity)
        val phone = PhoneInfo("G100", "motorola G100", "interop")
        val registration = GatewayRegistration(tls, identity, phone)

        assertTrue("found without an address", registration.isHere(address))
        val closed = runCatching { registration.begin(address) }.exceptionOrNull() as GatewayException
        assertEquals("the page is not open", Problem.NotPairing, closed.problem)

        val (page, shown) = python("page", "$repo/gateway/bin/rungic-link", "pair")
        assertTrue("$shown", eventually(15_000) { shown.contains("等待电脑配对") })
        val pending = registration.begin(address)
        assertTrue("$shown", eventually(10_000) { shown.contains("[y/N]") })
        assertTrue("$shown", shown.contains("Rungic 助手") && shown.contains("${pending.code.take(3)} ${pending.code.drop(3)}"))
        page.outputStream.apply { write("y\n".toByteArray()); flush() }
        val registered = pending.confirm()
        assertTrue(registered.confirmOnly)
        assertTrue(page.waitFor(10, TimeUnit.SECONDS))

        val desk = PairingDesk()
        val link = GatewayLink(tls, registered, object : GatewayEnv {
            override val phone = phone
            override fun token() = "never-to-be-sent-token"
            override fun networkAvailable() = false
        }, object : LinkListener {
            override fun status(status: LinkStatus) = println("status: $status")
            override fun event(frame: JSONObject) { desk.event(frame) }
            override fun log(message: String) = println("link: $message")
        })
        val answers = LinkedBlockingQueue<Any>()
        fun ask(op: String, fields: Map<String, Any?> = emptyMap()): JSONObject {
            link.request(op, fields) { answers += it ?: "none" }
            return answers.poll(10, TimeUnit.SECONDS) as JSONObject
        }
        try {
            link.start()
            for ((name, accept) in listOf("host-a" to true, "host-b" to false)) {
                assertTrue("connected", eventually(20_000) { link.status.phase == LinkPhase.CONNECTED })
                val (process, out) = computer(name)
                assertTrue("the request came by itself: $out", eventually(15_000) { desk.state().request?.name == name })
                val request = desk.state().request!!
                // desktop is offered only where the desktop host is installed.
                assertTrue("${request.grants}", request.grants.containsAll(listOf("sms", "calls", "android")))
                ask("link.confirm", mapOf("request" to request.id, "accept" to accept, "grants" to request.grants - "android"))
                assertTrue(process.waitFor(20, TimeUnit.SECONDS))
                if (accept) {
                    assertTrue("$out", eventually { out.contains("PAIRED") && out.contains(request.code) })
                    // The gateway restarts: the helper is back by itself, nothing to register.
                    running.destroy()
                    assertTrue(running.waitFor(10, TimeUnit.SECONDS))
                    assertTrue("lost", eventually(10_000) { link.status.phase != LinkPhase.CONNECTED })
                    running = gateway()
                } else {
                    assertTrue("$out", eventually { out.contains("REFUSED") })
                }
            }
            val peers = ask("link.peers").getJSONArray("peers")
            assertEquals(listOf("host-a"), (0 until peers.length()).map { peers.getJSONObject(it).getString("name") })
            assertTrue(ask("link.forget", mapOf("peer" to peers.getJSONObject(0).getString("id"))).getBoolean("ok"))
            assertEquals(0, ask("link.peers").getJSONArray("peers").length())
            assertEquals(0, link.idleDataConnections)
        } finally {
            link.stop()
        }
    }
}
