package com.rungic.helper.gateway

import org.junit.Assert.assertTrue
import org.junit.rules.ExternalResource
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Fails the test when an exception escaped one of the gateway's threads (rungic-gateway-*): on
 * Android that ends the whole process, in a JVM test only the thread.
 */
class EscapedExceptions : ExternalResource() {
    val all = CopyOnWriteArrayList<String>()
    private var before: Thread.UncaughtExceptionHandler? = null

    override fun before() {
        before = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, e ->
            if (thread.name.startsWith("rungic-gateway")) all += "${thread.name}: ${e.stackTraceToString()}"
            before?.uncaughtException(thread, e)
        }
    }

    override fun after() {
        Thread.setDefaultUncaughtExceptionHandler(before)
        assertTrue("${all.size} escaped, the first: ${all.firstOrNull()}", all.isEmpty())
    }
}
