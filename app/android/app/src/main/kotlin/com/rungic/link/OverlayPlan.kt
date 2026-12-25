// SPDX-License-Identifier: MIT
package com.rungic.link

/**
 * What the floating window over other apps shows (docs/123 “Android：悬浮窗”), decided from what
 * happens: a text or a call comes, a conversation is opened, a card is closed, the screen locks,
 * time passes. Plain logic without Android calls, so the JVM tests (android/app/src/test) run it;
 * LinkOverlay carries it out. Times are milliseconds of one monotonic clock, passed in.
 *
 * Two places, at most one window in each ([View]): the calls' and the texts'. Nothing pending, no
 * window. The texts are only ever in memory here: a process that ends takes them with it.
 */
class OverlayPlan {
    /** How long a card is left alone before it becomes the pill (longer when the person's accessibility settings say so). */
    var restMs = REST_MS

    /** A paired phone, as Flutter names and colours it ([color]: phones.json's name for it). */
    data class Phone(val id: String, val name: String, val color: String)

    /**
     * A text waiting for the person. [id]: its notification's. [address] and [phone]: its
     * conversation; the phone is null for a pushed text (a push names no phone) while several are
     * paired, the address for one that could not be opened. [at]: when it came, wall-clock ms.
     */
    data class Text(val id: String, val from: String, val body: String, val address: String?, val phone: String?, val at: Long)

    /** A call ringing here. [phone]: the phone's name when Flutter gave it (several phones). */
    data class Ring(val id: String, val callId: String, val name: String, val phone: String?)

    sealed interface TextView {
        /** The newest text as a card, [more] behind it. */
        data class Card(val top: Text, val more: Int, val phone: Phone?) : TextView

        /** Left alone: the count at the screen's edge. */
        data class Pill(val count: Int) : TextView
    }

    sealed interface CallView {
        data class Ringing(val ring: Ring, val phone: Phone?) : CallView

        /** A call whose sound is here: [state] as Flutter names it, [since] when it connected (wall-clock ms). */
        data class Going(val callId: String, val name: String, val state: String, val since: Long?) : CallView
    }

    data class View(val call: CallView?, val text: TextView?)

    /** The permission is granted and the setting is on. */
    var allowed = false
        set(value) {
            field = value
            if (!value) {
                texts.clear()
                ring = null
            }
        }

    /**
     * A phone is paired (LinkService.kept), so LinkService runs. Without it nothing holds the link:
     * a window alone keeps neither the process nor its network once the screen is locked.
     */
    var paired = true
        set(value) {
            field = value
            if (!value) {
                texts.clear()
                ring = null
            }
        }

    /** Link itself is on screen: it shows these things itself. */
    var linkOnScreen = false

    /** The screen is on and unlocked. */
    var inUse = true

    private val texts = mutableListOf<Text>()          // the newest last
    private var cardsUntil = 0L
    private var ring: Ring? = null
    private var going: CallView.Going? = null
    private var listed: Map<String, CallPlan.Call> = emptyMap()
    private var phones: List<Phone> = emptyList()

    private val visible: Boolean get() = allowed && paired && inUse && !linkOnScreen

    /** Something is waiting or going on (whether or not it can be shown now). */
    val busy: Boolean get() = allowed && paired && (texts.isNotEmpty() || ring != null || going != null)

    /**
     * A text came. True when the window shows it now, so its notification need not pop up as well.
     * While the screen is locked it waits (the notification is there as always); while Link is on
     * screen it is Link's to show.
     */
    fun text(text: Text, now: Long): Boolean {
        if (!allowed || !paired || linkOnScreen) return false
        texts.removeAll { it.id == text.id }
        texts += known(text)
        if (!visible || ring != null) return false
        cardsUntil = now + restMs
        return true
    }

    /**
     * A call rings, or a ringing one is named better. True when the window shows it. One the window
     * did not show from the start stays the notification's until it is over, so it never shows twice.
     */
    fun ring(call: Ring): Boolean {
        if (ring?.id != call.id && !visible) return false
        ring = call
        return true
    }

    /** The notification [id] was withdrawn: the call was answered or is over, the text was dealt with. */
    fun gone(id: String, now: Long) {
        if (ring?.id == id) ring = null
        val top = texts.lastOrNull()?.id
        if (texts.removeAll { it.id == id } && top == id) again(now)
    }

    /** The call whose sound is here; null when there is none (LinkService's ongoing call). */
    fun going(callId: String?, name: String) {
        going = callId?.let { CallView.Going(it, name, "", null) }
    }

    /** Flutter's list of live calls (`calls`). */
    fun listed(calls: List<CallPlan.Call>) {
        listed = calls.associateBy { it.id }
    }

    /** The phones paired now: a removed phone's texts go with it. */
    fun phones(paired: List<Phone>) {
        phones = paired
        texts.removeAll { text -> text.phone != null && paired.none { it.id == text.phone } }
        for (i in texts.indices) texts[i] = known(texts[i])
    }

    /** With one phone paired, a pushed text is that phone's. */
    private fun known(text: Text): Text =
        if (text.phone == null && phones.size == 1) text.copy(phone = phones.single().id) else text

    /** The person has the conversation with [address] on [phone] open in Link. */
    fun opened(phone: String?, address: String) {
        texts.removeAll { it.address == address && (it.phone == null || phone == null || it.phone == phone) }
    }

    /** The card's ×: that text only, not read; the next one shows. */
    fun close(id: String, now: Long) {
        if (texts.removeAll { it.id == id }) again(now)
    }

    fun closeAll() = texts.clear()

    /** The pill was tapped. */
    fun expand(now: Long) = again(now)

    fun text(id: String): Text? = texts.firstOrNull { it.id == id }

    private fun again(now: Long) {
        cardsUntil = now + restMs
    }

    fun view(now: Long): View {
        if (!visible) return View(null, null)
        val ringing = ring
        val call = when {
            ringing != null -> CallView.Ringing(ringing, phoneOf(ringing))
            else -> going?.let { call ->
                val live = listed[call.callId]
                call.copy(state = live?.state.orEmpty(), since = live?.since?.takeIf { live.active })
            }
        }
        val top = texts.lastOrNull()
        val text = when {
            // A ringing call has the top of the screen; the texts wait and then show as the count.
            top == null || ringing != null -> null
            now < cardsUntil -> TextView.Card(top, texts.size - 1, phones.firstOrNull { it.id == top.phone })
            else -> TextView.Pill(texts.size)
        }
        return View(call, text)
    }

    /**
     * A window shows and LinkService does not run (Android refused its start from the background):
     * it is started again, now that the window allows it.
     */
    fun wantsService(running: Boolean, now: Long): Boolean = !running && view(now) != View(null, null)

    private fun phoneOf(ring: Ring): Phone? =
        if (ring.phone != null) phones.firstOrNull { it.name == ring.phone } else phones.singleOrNull()

    /** When the view changes by itself (a card left alone), or null. */
    fun nextChange(now: Long): Long? = cardsUntil.takeIf { view(now).text is TextView.Card }

    companion object {
        /** A card left alone this long becomes the pill. */
        const val REST_MS = 8_000L
    }
}

/**
 * Where the floating windows go, in pixels of the whole display: a card at the top, the pill and
 * the call in progress at the left or right edge, dragged up and down and to the other edge. All
 * stay inside [Area], what the system's bars and the cut-outs leave free.
 */
object OverlayPlacement {
    data class Area(val left: Int, val top: Int, val right: Int, val bottom: Int)

    data class Spot(val x: Int, val y: Int)

    enum class Side { LEFT, RIGHT }

    fun top(area: Area, width: Int): Spot = Spot(area.left + ((area.right - area.left - width) / 2).coerceAtLeast(0), area.top)

    /** At [side], [down] below the area's top or as near as the height allows. */
    fun edge(area: Area, width: Int, height: Int, side: Side, down: Int): Spot = Spot(
        if (side == Side.LEFT) area.left else (area.right - width).coerceAtLeast(area.left),
        within(area, height, area.top + down),
    )

    /** Under a finger: anywhere in the area. */
    fun dragged(area: Area, width: Int, height: Int, x: Int, y: Int): Spot =
        Spot(x.coerceIn(area.left, (area.right - width).coerceAtLeast(area.left)), within(area, height, y))

    /** Let go at [x]: the nearer edge. */
    fun side(area: Area, width: Int, x: Int): Side =
        if (x + width / 2 < (area.left + area.right) / 2) Side.LEFT else Side.RIGHT

    /** [spot] moved clear of another window at the same edge ([other], [otherHeight]): under it, or over it when there is no room. */
    fun clear(area: Area, spot: Spot, height: Int, other: Spot, otherHeight: Int): Spot {
        if (spot.y >= other.y + otherHeight || spot.y + height <= other.y) return spot
        val under = other.y + otherHeight
        return if (under + height <= area.bottom) spot.copy(y = under) else spot.copy(y = (other.y - height).coerceAtLeast(area.top))
    }

    private fun within(area: Area, height: Int, y: Int) = y.coerceIn(area.top, (area.bottom - height).coerceAtLeast(area.top))
}
