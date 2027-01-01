package app.flytrack.feature.profile

import java.text.BreakIterator
import java.util.Locale

// Display name rules shared with iOS (docs/AIR_TIME_SPEC.md section 7). Pure.

/** Longest name the app accepts, in user-perceived characters. */
const val DISPLAY_NAME_MAX = 40

/**
 * Removes control characters and the bidirectional override / isolate marks, collapses runs of whitespace
 * to one space and trims. An empty result cannot be saved.
 */
fun cleanDisplayName(text: String): String {
    val kept = text.filterNot { c ->
        c.code in 0x200B..0x200F || c.code == 0x2060 || c.code == 0xFEFF ||
            c.code <= 0x1F || c.code == 0x7F || c.code in 0x202A..0x202E || c.code in 0x2066..0x2069
    }
    val out = StringBuilder(kept.length)
    var pendingSpace = false
    for (c in kept) {
        if (c.isWhitespace()) {
            pendingSpace = out.isNotEmpty()
        } else {
            if (pendingSpace) out.append(' ')
            pendingSpace = false
            out.append(c)
        }
    }
    return out.toString()
}

/** User-perceived characters (grapheme clusters) of [text], in order. */
internal fun graphemes(text: String): List<String> {
    val iterator = BreakIterator.getCharacterInstance(Locale.ROOT)
    iterator.setText(text)
    val out = mutableListOf<String>()
    var start = iterator.first()
    var end = iterator.next()
    while (end != BreakIterator.DONE) {
        out += text.substring(start, end)
        start = end
        end = iterator.next()
    }
    return out
}

/** The length the 40-character limit counts: user-perceived characters of the cleaned name. */
fun displayNameLength(text: String): Int = graphemes(cleanDisplayName(text)).size

/** True when the cleaned name fits the limit. */
fun isDisplayNameValid(text: String): Boolean = displayNameLength(text) in 1..DISPLAY_NAME_MAX

/**
 * The avatar initials: the first user-perceived character of the first word and, with two or more words,
 * of the last word, upper-cased. Null when the cleaned name is empty (the avatar shows the person glyph).
 */
fun initials(name: String?): String? {
    val clean = cleanDisplayName(name.orEmpty())
    if (clean.isEmpty()) return null
    val words = clean.split(' ').filter { it.isNotEmpty() }
    if (words.isEmpty()) return null
    val first = graphemes(words.first()).firstOrNull() ?: return null
    val last = if (words.size >= 2) graphemes(words.last()).firstOrNull().orEmpty() else ""
    return (first + last).uppercase(Locale.ROOT)
}
