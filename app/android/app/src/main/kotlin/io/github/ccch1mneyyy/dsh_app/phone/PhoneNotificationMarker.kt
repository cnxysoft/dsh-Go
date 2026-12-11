package io.github.ccch1mneyyy.dsh_app.phone

/** Present in the collapsed title and detached actions for accessibility ownership, never visible, never used to grant access. */
internal object PhoneNotificationMarker {
    // A lone U+200B is also used for blank notification titles, so foreign notifications would
    // look owned; two adjacent format code points stay zero width and make that a non-issue.
    private const val PREFIX = "\u200B\u2060" // l10n:keep accessibility ownership marker

    fun label(text: CharSequence): String = "$PREFIX$text"

    /** App content and RemoteInput drafts are never attribution evidence. */
    fun onChrome(viewId: String?, editable: Boolean, text: CharSequence?,
                 description: CharSequence?): Boolean {
        if (editable) return false
        if (viewId == null || !viewId.startsWith("android:id/") && !viewId.startsWith("com.android.systemui:id/")) return false
        return viewId.substringAfterLast('/') in chromeSlots && (present(text) || present(description))
    }

    private val chromeSlots = setOf("title", "conversation_text_title", "conversation_title",
        "action0", "action_text", "notification_action_text", "short_critical_text")

    fun present(text: CharSequence?): Boolean = text?.startsWith(PREFIX, ignoreCase = true) == true
}
