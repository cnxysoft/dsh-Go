package io.github.ccch1mneyyy.dsh_app.phone

/** Present in the collapsed title and detached actions for accessibility ownership, expected to render zero-width, never used to grant access. */
internal object PhoneNotificationMarker {
    // U+2060 WORD JOINER + U+2063 INVISIBLE SEPARATOR: both are format characters expected to
    // render zero width, and neither is whitespace, a BOM, nor a combining mark, so trimming,
    // collapsing or bidi reordering cannot eat the marker. Two of them because a lone U+200B is
    // also emitted for blank notification titles and web text pipelines may fold it as spacing,
    // which would make foreign notifications look owned.
    private const val PREFIX = "\u2060\u2063" // l10n:keep accessibility ownership marker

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
