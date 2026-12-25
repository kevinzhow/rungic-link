// SPDX-License-Identifier: MIT
package com.rungic.link

import com.rungic.link.OverlayPlacement.Area
import com.rungic.link.OverlayPlacement.Side
import com.rungic.link.OverlayPlacement.Spot
import com.rungic.link.OverlayPlan.CallView
import com.rungic.link.OverlayPlan.Phone
import com.rungic.link.OverlayPlan.Ring
import com.rungic.link.OverlayPlan.Text
import com.rungic.link.OverlayPlan.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the floating window shows (docs/123 “Android：悬浮窗”). covers: link.android-overlay */
class OverlayPlanTest {
    private val g100 = Phone("aa11", "G100", "indigo")
    private val pixel = Phone("bb22", "Pixel 9", "magenta")
    private val mum = "+8613800000000"
    private val friend = "+8613800000001"

    private fun plan(vararg phones: Phone = arrayOf(g100)) = OverlayPlan().apply {
        allowed = true
        phones(phones.toList())
    }

    private fun text(id: String, address: String? = mum, phone: String? = g100.id) = Text(id, address ?: "Rungic Link", "text $id", address, phone, 0)
    private fun OverlayPlan.card(now: Long) = view(now).text as TextView.Card
    private fun live(id: String, state: String, since: Long? = null) = CallPlan.Call(id, "10086", state, incoming = true, here = true, since = since)

    @Test fun `a text shows as a card with its phone, and not as a heads-up too`() {
        val plan = plan()
        assertTrue(plan.text(text("a"), 0))
        assertEquals(TextView.Card(text("a"), 0, g100), plan.view(0).text)
        assertNull(plan.view(0).call)
    }

    @Test fun `without the permission or the setting nothing shows and the notification stays as it was`() {
        val plan = OverlayPlan()
        assertFalse(plan.text(text("a"), 0))
        assertFalse(plan.ring(Ring("call-1", "1", "10086", null)))
        assertEquals(OverlayPlan.View(null, null), plan.view(0))
        assertFalse(plan.busy)
        plan.allowed = true
        assertNull("nothing kept from before it was allowed", plan.view(0).text)
    }

    @Test fun `switching it off drops what waited`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.ring(Ring("call-1", "1", "10086", null))
        plan.allowed = false
        plan.allowed = true
        assertEquals(OverlayPlan.View(null, null), plan.view(0))
    }

    @Test fun `a window without the service asks for it, whatever it shows`() {
        val plan = plan()
        val rested = OverlayPlan.REST_MS
        assertFalse("no window", plan.wantsService(running = false, now = 0))
        plan.text(text("a"), 0)
        assertTrue("a card", plan.wantsService(running = false, now = 0))
        assertFalse(plan.wantsService(running = true, now = 0))
        assertTrue("the count", plan.wantsService(running = false, now = rested))
        plan.inUse = false
        assertFalse("locked: no window; the next one asks", plan.wantsService(running = false, now = rested))
        plan.inUse = true
        plan.closeAll()
        plan.going("1", "10086")
        assertTrue("a call in progress", plan.wantsService(running = false, now = rested))
        plan.going(null, "")
        assertFalse("the call is over", plan.wantsService(running = false, now = rested))
    }

    @Test fun `with no phone paired the service does not run and nothing shows`() {
        val plan = plan(g100, pixel)
        plan.text(text("a", phone = null), 0)
        plan.going("1", "10086")
        plan.paired = false
        assertEquals(OverlayPlan.View(null, null), plan.view(0))
        assertFalse("a push after the last phone was removed", plan.text(text("b", phone = null), 0))
        assertFalse(plan.ring(Ring("call-2", "2", "10086", null)))
        assertFalse(plan.busy)
        plan.paired = true
        assertNull("nothing kept from before", plan.view(0).text)
    }

    @Test fun `texts stack, the newest on top`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.text(text("b", friend), 1000)
        plan.text(text("c"), 2000)
        assertEquals("c", plan.card(2000).top.id)
        assertEquals(2, plan.card(2000).more)
    }

    @Test fun `left alone for eight seconds it is the count, and stays`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.text(text("b"), 5000)
        assertEquals(13_000L, plan.nextChange(5000))
        assertTrue(plan.view(12_999).text is TextView.Card)
        assertEquals(TextView.Pill(2), plan.view(13_000).text)
        assertNull(plan.nextChange(13_000))
        assertEquals(TextView.Pill(2), plan.view(24L * 3600 * 1000).text)
    }

    @Test fun `the pill expands, and rests again`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.expand(60_000)
        assertEquals("a", plan.card(60_000).top.id)
        assertEquals(TextView.Pill(1), plan.view(68_000).text)
    }

    @Test fun `a new text opens the card again`() {
        val plan = plan()
        plan.text(text("a"), 0)
        assertTrue(plan.view(9000).text is TextView.Pill)
        plan.text(text("b"), 10_000)
        assertEquals("b", plan.card(10_000).top.id)
    }

    @Test fun `close takes the top one and shows the next for its own eight seconds`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.text(text("b"), 0)
        plan.close("b", 7000)
        assertEquals(TextView.Card(text("a"), 0, g100), plan.view(14_999).text)
        plan.close("a", 15_000)
        assertNull(plan.view(15_000).text)
        assertFalse(plan.busy)
    }

    @Test fun `close all`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.text(text("b"), 0)
        plan.closeAll()
        assertNull(plan.view(0).text)
    }

    @Test fun `opening a conversation removes its cards on that phone only`() {
        val plan = plan(g100, pixel)
        plan.text(text("a"), 0)
        plan.text(text("b", mum, pixel.id), 0)
        plan.text(text("c", friend), 0)
        plan.text(text("d"), 0)
        plan.opened(g100.id, mum)
        assertEquals("c", plan.card(0).top.id)
        assertEquals(1, plan.card(0).more)
        plan.opened(g100.id, friend)
        assertEquals(TextView.Card(text("b", mum, pixel.id), 0, pixel), plan.view(0).text)
    }

    @Test fun `a text dealt with on its notification goes`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.text(text("b"), 0)
        plan.gone("a", 1000)
        assertEquals(0, plan.card(1000).more)
        plan.gone("b", 1000)
        assertNull(plan.view(1000).text)
    }

    @Test fun `not over Link itself, and what came meanwhile is Link's`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.linkOnScreen = true
        assertNull(plan.view(1000).text)
        assertFalse(plan.text(text("b"), 1000))
        plan.linkOnScreen = false
        assertEquals("a", plan.card(1000).top.id)
        assertEquals(0, plan.card(1000).more)
    }

    @Test fun `not over the lock screen, the count once unlocked`() {
        val plan = plan()
        plan.inUse = false
        assertFalse("the notification pops up as always", plan.text(text("a"), 0))
        assertNull(plan.view(0).text)
        assertTrue(plan.busy)
        plan.inUse = true
        assertEquals(TextView.Pill(1), plan.view(60_000).text)
    }

    @Test fun `a pushed text is the one phone's, or nobody's while several are paired`() {
        val one = OverlayPlan().apply { allowed = true }
        one.text(text("push", phone = null), 0)
        assertNull("Flutter has not said which phones there are", one.card(0).phone)
        one.phones(listOf(g100))
        assertEquals(g100, one.card(0).phone)
        assertEquals(g100.id, one.text("push")?.phone)
        val two = plan(g100, pixel)
        two.text(text("push", phone = null), 0)
        assertNull(two.card(0).phone)
        two.opened(pixel.id, mum)
        assertNull("opening that number's conversation settles it", two.view(0).text)
    }

    @Test fun `a removed phone's texts go with it`() {
        val plan = plan(g100, pixel)
        plan.text(text("a"), 0)
        plan.text(text("b", friend, pixel.id), 0)
        plan.phones(listOf(g100))
        assertEquals("a", plan.card(0).top.id)
        assertEquals(0, plan.card(0).more)
    }

    @Test fun `the same text twice is one card`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.text(text("a"), 0)
        assertEquals(0, plan.card(0).more)
    }

    @Test fun `a call rings, named better later, and goes at once when answered or over`() {
        val plan = plan(g100, pixel)
        assertTrue(plan.ring(Ring("call-1", "1", "来电", null)))
        assertEquals(CallView.Ringing(Ring("call-1", "1", "来电", null), null), plan.view(0).call)
        assertTrue(plan.ring(Ring("call-1", "1", "10086", "Pixel 9")))
        assertEquals(pixel, (plan.view(0).call as CallView.Ringing).phone)
        plan.gone("call-1", 0)
        assertNull(plan.view(0).call)
        assertFalse(plan.busy)
    }

    @Test fun `with one phone the ringing call shows that phone`() {
        val plan = plan()
        plan.ring(Ring("call-1", "1", "10086", null))
        assertEquals(g100, (plan.view(0).call as CallView.Ringing).phone)
    }

    @Test fun `a call that began under the lock screen or over Link stays the notification's`() {
        val plan = plan()
        plan.inUse = false
        assertFalse(plan.ring(Ring("call-1", "1", "10086", null)))
        plan.inUse = true
        assertNull(plan.view(0).call)
        assertFalse("named later", OverlayPlan().ring(Ring("call-1", "1", "10086", null)))
    }

    @Test fun `texts wait while a call rings, then show as the count`() {
        val plan = plan()
        plan.text(text("a"), 0)
        plan.ring(Ring("call-1", "1", "10086", null))
        assertNull(plan.view(1000).text)
        assertFalse("its own notification pops up", plan.text(text("b"), 2000))
        plan.gone("call-1", 20_000)
        assertEquals(TextView.Pill(2), plan.view(20_000).text)
    }

    @Test fun `the call in progress shows from when it connected, beside the texts`() {
        val plan = plan()
        plan.listed(listOf(live("1", "ringing")))
        plan.going("1", "10086")
        assertEquals(CallView.Going("1", "10086", "ringing", null), plan.view(0).call)
        plan.listed(listOf(live("1", "active", since = 1234)))
        assertEquals(CallView.Going("1", "10086", "active", 1234), plan.view(0).call)
        assertTrue(plan.text(text("a"), 0))
        assertTrue(plan.view(0).text is TextView.Card)
        assertEquals(CallView.Going("1", "10086", "active", 1234), plan.view(0).call)
        plan.linkOnScreen = true
        assertNull(plan.view(0).call)
        plan.linkOnScreen = false
        plan.going(null, "")
        assertNull(plan.view(0).call)
    }

    // ---- OverlayPlacement ----

    private val upright = Area(0, 100, 1080, 2300)
    private val sideways = Area(120, 80, 2300, 1000)      // the cut-out on the left

    @Test fun `a card is centred under the status bar`() {
        assertEquals(Spot(0, 100), OverlayPlacement.top(upright, 1080))
        assertEquals(Spot(610, 80), OverlayPlacement.top(sideways, 1200))
    }

    @Test fun `the edge windows stay inside the bars and cut-outs`() {
        assertEquals(Spot(880, 600), OverlayPlacement.edge(upright, 200, 120, Side.RIGHT, 500))
        assertEquals(Spot(0, 600), OverlayPlacement.edge(upright, 200, 120, Side.LEFT, 500))
        assertEquals(Spot(120, 880), OverlayPlacement.edge(sideways, 200, 120, Side.LEFT, 2000))
    }

    @Test fun `dragging keeps to the area and lands at the nearer edge`() {
        assertEquals(Spot(0, 100), OverlayPlacement.dragged(upright, 200, 120, -50, -50))
        assertEquals(Spot(880, 2180), OverlayPlacement.dragged(upright, 200, 120, 5000, 5000))
        assertEquals(Side.LEFT, OverlayPlacement.side(upright, 200, 400))
        assertEquals(Side.RIGHT, OverlayPlacement.side(upright, 200, 480))
    }

    @Test fun `the pill keeps clear of the call in progress`() {
        val call = Spot(780, 600)
        assertEquals(Spot(880, 760), OverlayPlacement.clear(upright, Spot(880, 620), 120, call, 160))
        assertEquals(Spot(880, 900), OverlayPlacement.clear(upright, Spot(880, 900), 120, call, 160))
        assertEquals(Spot(880, 2020), OverlayPlacement.clear(upright, Spot(880, 2180), 120, Spot(780, 2140), 160))
    }
}
