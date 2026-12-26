// SPDX-License-Identifier: MIT
package com.rungic.link

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationManager
import android.app.Person
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.content.LocusId
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.content.res.Resources
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import androidx.annotation.RequiresApi
import org.json.JSONArray
import org.json.JSONObject

/**
 * The texts' notifications (docs/123 “Android：对话泡泡”): one for each conversation, with the texts
 * nobody has read yet and 回复, and a bubble of it where the person lets Link show bubbles
 * (https://developer.android.com/develop/ui/views/notifications/bubbles). A bubble needs Android 11,
 * MessagingStyle with a Person, and a published long-lived shortcut the notification names; where
 * any of it is missing or not allowed Android shows the same notification without a bubble.
 *
 * What a notification says is kept here while the process lives and read back from the notification
 * itself afterwards, so a text that comes after Android killed the process joins the ones before it.
 *
 * Main thread only.
 */
class Conversations(private val context: Context, private val presses: LinkNotifications) {
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val prefs = context.getSharedPreferences("conversations", Context.MODE_PRIVATE)
    private val shown = HashMap<String, Shown>()

    /** Whether [id]'s bubble is open now (Bubbles). */
    var inBubble: (id: String) -> Boolean = { false }

    private data class Shown(val conversation: Conversation, val title: String, val texts: ConversationTexts)

    // ---- The paired phones, as Dart last told them (kept: a push can come before Dart runs) ----

    /** [ground]: the colour of its conversations' pictures. */
    private class Phone(val id: String, val ground: Int)

    private var phones: List<Phone> = try {
        val kept = JSONArray(prefs.getString(KEY_PHONES, "[]"))
        List(kept.length()) { kept.getJSONObject(it).run { Phone(getString("id"), getInt("ground")) } }
    } catch (e: org.json.JSONException) {
        emptyList()
    }

    /** The phones paired now; a removed phone's conversations go with it. */
    fun phones(list: List<Pair<String, Int>>) {
        phones = list.map { (id, ground) -> Phone(id, ground) }
        prefs.edit().putString(KEY_PHONES, JSONArray(phones.map { JSONObject().put("id", it.id).put("ground", it.ground) }).toString()).apply()
        val gone = { id: String -> Conversation.phoneOf(id)?.let { phone -> phones.none { it.id == phone } } ?: false }
        active().keys.filter(gone).forEach(::cancel)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val old = shortcuts().map { it.id }.filter(gone)
            if (old.isNotEmpty()) shortcutManager.removeLongLivedShortcuts(old)
        }
    }

    /** The one paired phone, which a push that names none must be from; null with several. */
    val onlyPhone: String? get() = phones.singleOrNull()?.id

    // ---- What happens ----

    /** A text came at [at] (the phone's time). [title]: who it is from; null: as this conversation was last called. */
    fun received(conversation: Conversation, title: String?, text: String, at: Long) {
        val id = conversation.id
        val known = known(id)
        val name = title ?: known?.title ?: calledBefore(id) ?: conversation.address
        val before = known?.texts ?: ConversationTexts.NONE
        val texts = before.received(ConversationLine(text, at))
        if (texts == before) return
        post(id, Shown(conversation, name, texts), alert = true)
    }

    /** 回复 was sent from the notification: it says so (Android waits for that to end the field's spinner). */
    fun replied(id: String, text: String) {
        val known = known(id) ?: return cancel(id)
        post(id, known.copy(texts = known.texts.replied(text, System.currentTimeMillis())), alert = false)
    }

    /**
     * The phone says these are read: [upTo], address → the time of the conversation's last text. Their
     * notifications go, whether they were read in Link or on the phone; one whose bubble is open stays
     * for it, out of the shade.
     */
    fun readOnPhone(phone: String, upTo: Map<String, Long>) {
        val read = upTo.entries.associate { (address, at) -> Conversation(phone, address).id to at }
        for (id in active().keys) {
            val at = read[id] ?: continue
            if (known(id)?.texts?.readBy(at) != true) continue
            if (inBubble(id)) readInBubble(id) else cancel(id)
        }
    }

    /** The bubble shows the conversation: nothing of it is unread. Its notification stays, as the bubble lives by it. */
    fun readInBubble(id: String) {
        val known = known(id) ?: return
        if (!known.texts.read) post(id, known.copy(texts = known.texts.copy(read = true)), alert = false)
    }

    /** The notification was swiped away: the next text starts a new one. */
    fun dismissed(id: String) { shown.remove(id) }

    fun cancel(id: String) {
        shown.remove(id)
        manager.cancel(id, LinkNotifications.NOTIFICATION_ID)
    }

    // ---- The notification ----

    private fun post(id: String, now: Shown, alert: Boolean) {
        val conversation = now.conversation
        val info = mapOf("address" to conversation.address, "phone" to conversation.phone)
        val icon = ConversationIcon.draw(context, ConversationGlyph.of(now.title, conversation.address), ground(conversation.phone))
        val person = Person.Builder().setName(now.title).setKey(id).setIcon(icon).build()
        val style = Notification.MessagingStyle(Person.Builder().setName("我").build())
        for (line in now.texts.lines) style.addMessage(line.text, line.at, if (line.mine) null else person)
        val builder = Notification.Builder(context, LinkNotifications.SMS)
            .setSmallIcon(R.drawable.ic_stat_phone)
            .setStyle(style)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setContentIntent(presses.activity(id, KIND, LinkNotifications.OPEN, info))
            .setDeleteIntent(presses.broadcast(id, KIND, LinkNotifications.DISMISSED, info, mutable = false))
            .setAutoCancel(true)
            .setOnlyAlertOnce(!alert)
            .setWhen(now.texts.lines.last().at)
            .setShowWhen(true)
            .addAction(Notification.Action.Builder(null as Icon?, "回复", presses.broadcast(id, KIND, LinkNotifications.REPLY, info, mutable = true))
                .addRemoteInput(RemoteInput.Builder(LinkNotifications.KEY_TEXT).setLabel("短信").build())
                .setAllowGeneratedReplies(false)
                .setSemanticAction(Notification.Action.SEMANTIC_ACTION_REPLY)
                .build())
            .addExtras(Bundle().apply {
                putString(EXTRA_PHONE, conversation.phone)
                putString(EXTRA_ADDRESS, conversation.address)
                putString(EXTRA_TITLE, now.title)
                putBoolean(EXTRA_READ, now.texts.read)
            })
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            publish(id, now, person, icon)
            builder.setShortcutId(id).setLocusId(LocusId(id)).setBubbleMetadata(
                Notification.BubbleMetadata.Builder(bubble(conversation), icon)
                    .setDesiredHeight(BUBBLE_HEIGHT_DP)
                    .setSuppressNotification(now.texts.read)
                    .build())
        }
        shown[id] = now
        manager.notify(id, LinkNotifications.NOTIFICATION_ID, builder.build())
    }

    /** Opens the conversation in a bubble. Mutable, as Android requires of a bubble's intent; it is explicit. */
    private fun bubble(conversation: Conversation): android.app.PendingIntent = android.app.PendingIntent.getActivity(
        context, 0,
        Intent(context, BubbleActivity::class.java).setAction(Intent.ACTION_VIEW)
            .setData(Uri.Builder().scheme("rungiclink").authority("bubble").appendPath(conversation.id).build())
            .putExtra(EXTRA_PHONE, conversation.phone).putExtra(EXTRA_ADDRESS, conversation.address),
        android.app.PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) android.app.PendingIntent.FLAG_MUTABLE else 0))

    private fun ground(phone: String): Int = phones.firstOrNull { it.id == phone }?.ground ?: ConversationIcon.GROUND

    // ---- The shortcut Android asks of a conversation; opened (the app icon's long press), it opens the conversation ----

    private val shortcutManager get() = context.getSystemService(ShortcutManager::class.java)

    @RequiresApi(Build.VERSION_CODES.R)
    private fun publish(id: String, now: Shown, person: Person, icon: Icon) {
        try {
            shortcutManager.pushDynamicShortcut(ShortcutInfo.Builder(context, id)
                .setShortLabel(now.title.ifBlank { now.conversation.address })
                .setIcon(icon)
                .setPerson(person)
                .setLongLived(true)
                .setLocusId(LocusId(id))
                .setCategories(setOf(CATEGORY))
                .setIntent(presses.shortcutIntent(id, KIND, now.conversation))
                .build())
        } catch (e: RuntimeException) {
            // Without it the text is an ordinary notification, which is what matters.
            Log.w(TAG, "the conversation's shortcut was refused: $e")
        }
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private fun shortcuts(): List<ShortcutInfo> = try {
        shortcutManager.getShortcuts(ShortcutManager.FLAG_MATCH_DYNAMIC or ShortcutManager.FLAG_MATCH_CACHED)
    } catch (e: IllegalStateException) {
        emptyList()          // before the first unlock
    }

    private fun calledBefore(id: String): String? =
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) null else shortcuts().firstOrNull { it.id == id }?.shortLabel?.toString()

    // ---- What Android still shows ----

    private fun active(): Map<String, Notification> =
        manager.activeNotifications.filter { it.id == LinkNotifications.NOTIFICATION_ID && Conversation.isId(it.tag.orEmpty()) }
            .associate { it.tag to it.notification }

    private fun known(id: String): Shown? = shown[id] ?: active()[id]?.let(::read)?.also { shown[id] = it }

    /** Back from the notification of a process that is gone. */
    private fun read(notification: Notification): Shown? {
        val extras = notification.extras
        val conversation = Conversation(extras.getString(EXTRA_PHONE) ?: return null, extras.getString(EXTRA_ADDRESS) ?: return null)
        @Suppress("DEPRECATION")
        val messages = Notification.MessagingStyle.Message.getMessagesFromBundleArray(extras.getParcelableArray(Notification.EXTRA_MESSAGES))
        return Shown(conversation, extras.getString(EXTRA_TITLE).orEmpty(), ConversationTexts(
            messages.map { ConversationLine(it.text?.toString().orEmpty(), it.timestamp, mine = it.senderPerson == null) },
            extras.getBoolean(EXTRA_READ)))
    }

    // ---- 设置 › 后台运行 › 对话泡泡 ----

    /** BubbleState's word for this device now. */
    fun bubbles(): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val supported = bubblesSupported() && settings().resolveActivity(context.packageManager) != null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return BubbleState.of(supported, manager.areBubblesEnabled(), manager.bubblePreference)
        }
        @Suppress("DEPRECATION")
        return BubbleState.of(supported, true, if (manager.areBubblesAllowed()) BubbleState.ALL else BubbleState.NONE)
    }

    /** The device can show bubbles at all: what NotificationManagerService's BubbleExtractor asks. */
    private fun bubblesSupported(): Boolean {
        if (context.getSystemService(ActivityManager::class.java).isLowRamDevice) return false
        val flag = Resources.getSystem().getIdentifier("config_supportsBubble", "bool", "android")
        return flag == 0 || Resources.getSystem().getBoolean(flag)
    }

    /** The system's page where the person lets Link show bubbles. */
    @RequiresApi(Build.VERSION_CODES.R)
    fun settings(): Intent = Intent(Settings.ACTION_APP_NOTIFICATION_BUBBLE_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)

    companion object {
        private const val TAG = "rl-conversations"
        const val KIND = "sms"
        const val EXTRA_PHONE = "rungic.phone"
        const val EXTRA_ADDRESS = "rungic.address"
        private const val EXTRA_TITLE = "rungic.title"
        private const val EXTRA_READ = "rungic.read"
        private const val KEY_PHONES = "phones"
        private const val CATEGORY = "com.rungic.link.category.CONVERSATION"

        /** As tall as Android lets a bubble be on a phone: a conversation and the keyboard. */
        private const val BUBBLE_HEIGHT_DP = 640
    }
}

/** A conversation's round picture (the texts list has none): its glyph on its phone's colour, cut to
 * a circle by Android, which adds the app's badge. An adaptive icon: 108 dp, the middle 72 of it seen. */
object ConversationIcon {
    /** RungicColors.strong (light): the ground until Dart has told the phones. */
    val GROUND = Color.rgb(0x23, 0x26, 0x29)

    fun draw(context: Context, glyph: String, ground: Int): Icon {
        val size = (108 * context.resources.displayMetrics.density).toInt()
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(ground)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textAlign = Paint.Align.CENTER
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            textSize = size * if (glyph.length > 2) 0.215f else 0.34f
        }
        val metrics = paint.fontMetrics
        canvas.drawText(glyph, size / 2f, size / 2f - (metrics.ascent + metrics.descent) / 2, paint)
        return Icon.createWithAdaptiveBitmap(bitmap)
    }
}
