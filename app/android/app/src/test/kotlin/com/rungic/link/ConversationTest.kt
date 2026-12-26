// SPDX-License-Identifier: MIT
package com.rungic.link

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// Android's notification for each conversation (docs/123 “Android：对话泡泡”): which texts share one,
// what it says, its picture, and what 设置 says about bubbles.

private const val PHONE = "aa11aa11aa11aa11"
private const val OTHER = "bb22bb22bb22bb22"

// covers: desktop.rungic-link-android-client/E8
class ConversationTest {
    @Test
    fun aConversationIsAPhoneAndANumberHoweverItIsWritten() {
        val id = Conversation(PHONE, "+86 138 0000 0001").id
        assertEquals("conversation:$PHONE:13800000001", id)
        for (written in listOf("+8613800000001", "13800000001", "138-0000-0001")) assertEquals(id, Conversation(PHONE, written).id)
        assertNotEquals(id, Conversation(PHONE, "+8613800000002").id)
        // A sender's name is taken as it is, and a foreign number keeps its country.
        assertEquals("conversation:$PHONE:My-Bank", Conversation(PHONE, "My-Bank").id)
        assertEquals("conversation:$PHONE:12025550100", Conversation(PHONE, "+1 202 555 0100").id)
        assertEquals("conversation:$PHONE:10086", Conversation(PHONE, "10086").id)
        assertEquals("never nobody", "conversation:$PHONE:+86", Conversation(PHONE, "+86").id)
    }

    @Test
    fun theSameNumberOnTwoPhonesIsTwoConversations() {
        val here = Conversation(PHONE, "10086").id
        val there = Conversation(OTHER, "10086").id
        assertNotEquals(here, there)
        assertEquals(listOf(PHONE, OTHER), listOf(here, there).map(Conversation::phoneOf))
    }

    @Test
    fun otherNotificationsAreNotConversations() {
        // One posted by a version that notified each text by itself, a failed reply, a call.
        for (id in listOf("sms-7c41f09a-inbox-12", "sms-failed-1", "call-3")) {
            assertFalse(Conversation.isId(id))
            assertNull(Conversation.phoneOf(id))
        }
    }

    @Test
    fun textsNobodyReadCollectInOrderAndTheSameOneOnce() {
        val first = ConversationLine("到了吗", 1000)
        val second = ConversationLine("在楼下", 2000)
        val texts = ConversationTexts.NONE.received(first).received(second)
        assertEquals(listOf(first, second), texts.lines)
        assertEquals("a push and then the link", texts, texts.received(second))
        assertEquals(3, texts.received(ConversationLine("在楼下", 3000)).lines.size)
    }

    @Test
    fun aReplyFromTheNotificationStaysInItAsMine() {
        val texts = ConversationTexts.NONE.received(ConversationLine("到了吗", 1000)).replied("马上", 1500).received(ConversationLine("好", 2000))
        assertEquals(listOf(false, true, false), texts.lines.map { it.mine })
    }

    @Test
    fun afterReadingInTheBubbleTheNextTextStartsANewList() {
        val read = ConversationTexts.NONE.received(ConversationLine("到了吗", 1000)).copy(read = true)
        val next = read.received(ConversationLine("人呢", 5000))
        assertEquals(listOf("人呢"), next.lines.map { it.text })
        assertFalse(next.read)
    }

    @Test
    fun readOnThePhoneTakesANotificationOnlyWhenNothingNewerIsInIt() {
        val texts = ConversationTexts.NONE.received(ConversationLine("到了吗", 1000)).received(ConversationLine("人呢", 5000))
        assertFalse("the list asked for before the last text came", texts.readBy(1000))
        assertTrue(texts.readBy(5000))
        assertTrue("a reply of mine is not unread", texts.replied("来了", 9000).readBy(5000))
        assertFalse("read in the bubble already: it stays for the bubble", texts.copy(read = true).readBy(5000))
    }

    @Test
    fun aLongConversationKeepsItsNewest() {
        var texts = ConversationTexts.NONE
        for (i in 1..40) texts = texts.received(ConversationLine("$i", i.toLong()))
        assertEquals(ConversationTexts.KEEP, texts.lines.size)
        assertEquals("40", texts.lines.last().text)
    }

    @Test
    fun thePictureSaysANamesFirstLetterOrANumbersEnd() {
        assertEquals("妈", ConversationGlyph.of("妈妈", "+8613800000000"))
        assertEquals("京", ConversationGlyph.of("京东 · Pixel 9", "106980095188"))
        assertEquals("A", ConversationGlyph.of("alice", "+8613800000001"))
        assertEquals("张", ConversationGlyph.of("🎂张三", "+8613800000001"))
        assertEquals("0001", ConversationGlyph.of("+86 138 0000 0001", "+8613800000001"))
        assertEquals("0001", ConversationGlyph.of("", "+8613800000001"))
        assertEquals("with several phones", "0001", ConversationGlyph.of("+86 138 0000 0001 · G100", "+8613800000001"))
        assertEquals("M", ConversationGlyph.of("My-Bank", "My-Bank"))
    }

    @Test
    fun settingsSaysWhetherBubblesAreAllowed() {
        assertNull(BubbleState.of(supported = false, deviceOn = true, preference = BubbleState.ALL))
        assertEquals("off", BubbleState.of(supported = true, deviceOn = false, preference = BubbleState.ALL))
        assertEquals("all", BubbleState.of(supported = true, deviceOn = true, preference = BubbleState.ALL))
        assertEquals("selected", BubbleState.of(supported = true, deviceOn = true, preference = BubbleState.SELECTED))
        assertEquals("none", BubbleState.of(supported = true, deviceOn = true, preference = BubbleState.NONE))
    }
}
