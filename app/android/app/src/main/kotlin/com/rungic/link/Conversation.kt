// SPDX-License-Identifier: MIT
package com.rungic.link

// A text conversation as Android's notifications know it (docs/123 “Android：对话泡泡”): the parts of
// Conversations that are plain logic, run by the JVM tests.

/** A conversation: a phone and who it is with. The same number on two phones is two conversations. */
class Conversation(val phone: String, val address: String) {
    /** Its notification's tag, its sharing shortcut and its bubble all go by this. */
    val id: String get() = "$PREFIX$phone:${key(address)}"

    companion object {
        private const val PREFIX = "conversation:"

        fun isId(id: String): Boolean = id.startsWith(PREFIX)

        fun phoneOf(id: String): String? = if (isId(id)) id.removePrefix(PREFIX).substringBefore(':') else null

        /** The address without how it was written, as the gateway and sms_text.dart's sameNumber
         * take it: +86 138 0000 0001 and 13800000001 are one conversation. A sender's name stays. */
        fun key(address: String): String {
            val bare = address.filterNot { it.isWhitespace() || it == '-' }
            if (!NUMBER.matches(bare)) return address.trim()
            return bare.removePrefix("+86").removePrefix("+").ifEmpty { bare }
        }

        private val NUMBER = Regex("""\+?\d+""")
    }
}

/** One line of a conversation's notification: a text received ([mine] false) or a reply sent from it. */
data class ConversationLine(val text: String, val at: Long, val mine: Boolean = false)

/**
 * What a conversation's notification says: the texts nobody has read yet, oldest first, and the
 * replies sent from the notification between them. [read]: they were read in the bubble, whose
 * notification stays (without it the bubble goes) but no longer shows in the shade.
 */
data class ConversationTexts(val lines: List<ConversationLine>, val read: Boolean = false) {
    /** A text came. After reading, a new list starts. The same text twice (a push, then the link) counts once. */
    fun received(line: ConversationLine): ConversationTexts = when {
        read -> ConversationTexts(listOf(line))
        line in lines -> this
        else -> ConversationTexts((lines + line).takeLast(KEEP))
    }

    fun replied(text: String, at: Long): ConversationTexts =
        copy(lines = (lines + ConversationLine(text, at, mine = true)).takeLast(KEEP))

    /** Whether the phone, on which everything up to [upTo] is read, leaves nothing here unread. */
    fun readBy(upTo: Long): Boolean = !read && lines.none { !it.mine && it.at > upTo }

    companion object {
        /** More than Android shows (Notification.MessagingStyle keeps 25). */
        const val KEEP = 25
        val NONE = ConversationTexts(emptyList())
    }
}

/** What a conversation's round picture says. */
object ConversationGlyph {
    /** The first letter of a name; for a bare number its last four digits, which tell two numbers apart. */
    fun of(title: String, address: String): String {
        val number = Conversation.key(address)
        // With several phones the title says which one after the name (sms_center.dart: “name · phone”).
        val name = title.substringBeforeLast(" · ").ifBlank { address }
        if (number.all { it.isDigit() } && Conversation.key(name) == number) return number.takeLast(4)
        val first = name.codePoints().filter { Character.isLetterOrDigit(it) }.findFirst()
        return if (first.isPresent) String(Character.toChars(first.asInt)).uppercase() else name.trim().take(1)
    }
}

/**
 * What 设置 › 后台运行 says about bubbles: `all`, `selected` (only conversations the person picked),
 * `none`, `off` (switched off for the whole device), or null where there are none to have.
 * [preference]: NotificationManager.BUBBLE_PREFERENCE_*.
 */
object BubbleState {
    fun of(supported: Boolean, deviceOn: Boolean, preference: Int): String? = when {
        !supported -> null
        !deviceOn -> "off"
        preference == ALL -> "all"
        preference == SELECTED -> "selected"
        else -> "none"
    }

    const val NONE = 0
    const val ALL = 1
    const val SELECTED = 2
}
