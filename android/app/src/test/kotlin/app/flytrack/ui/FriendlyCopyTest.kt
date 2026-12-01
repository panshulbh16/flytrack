package app.flytrack.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Guards for the "user friendly" pass (docs/UI_FRIENDLY_PASS.md sections 1, 2 and 9): one system font
 * with no italics, and plain words in English and Hindi. Reads the module's own files; the working
 * directory of a unit test is the module directory.
 */
class FriendlyCopyTest {

    private val kotlinSources: List<File> =
        File("src/main/kotlin").walkTopDown().filter { it.isFile && it.extension == "kt" }.toList()

    @Test
    fun `no custom fonts or italics in the app sources`() {
        assertTrue("sources not found", kotlinSources.isNotEmpty())
        val banned = listOf("FontStyle.Italic", "InstrumentSerif", "DmSans", "GoogleFont(", "FontFamily.Serif")
        val hits = kotlinSources.flatMap { file ->
            val text = file.readText()
            banned.filter { it in text }.map { "${file.path}: $it" }
        }
        assertTrue("custom fonts or italics found:\n${hits.joinToString("\n")}", hits.isEmpty())
    }

    @Test
    fun `no bundled or downloadable font resources`() {
        assertFalse("res/font must not exist", File("src/main/res/font").exists())
        assertFalse("font_certs.xml must not exist", File("src/main/res/values/font_certs.xml").exists())
    }

    @Test
    fun `wear layouts use the system font`() {
        val layouts = File("../wear/src/main/res/layout").listFiles { f -> f.extension == "xml" }.orEmpty()
        assertTrue("wear layouts not found", layouts.isNotEmpty())
        val hits = layouts.filter { Regex("""fontFamily\s*=\s*"serif"""").containsMatchIn(it.readText()) }
        assertTrue("serif in wear layouts: $hits", hits.isEmpty())
    }

    @Test
    fun `english copy uses plain words`() {
        val caseSensitive = listOf("""\bOOOI\b""", """\bET[AD]\b""").map { Regex(it) }
        val caseInsensitive = listOf(
            """push ?back""", """off-?block""", """on-?block""", """tail number""", """\bICAO\b""",
            """taxi[- ]?(in|out)""", """\binbound""", """\bsync""", """\bfeed\b""", """\barchive""",
            """\bleg(s)?\b""", """\bhops?\b""", "following", "provider", """\btakeoff""", """\baircraft\b""",
            """\buntrack""", """\banonymous\b""", """\bcloud reading""",
        ).map { Regex(it, RegexOption.IGNORE_CASE) }
        val hits = strings("values").flatMap { (name, text) ->
            (caseSensitive + caseInsensitive).filter { it.containsMatchIn(text) }.map { "$name: \"$text\" (${it.pattern})" }
        }
        assertTrue("jargon in English strings:\n${hits.joinToString("\n")}", hits.isEmpty())
    }

    @Test
    fun `hindi copy uses the glossary words`() {
        val banned = listOf(
            "पुशबैक", "टैक्सी-आउट", "टैक्सी-इन", "टेल नंबर", "ICAO", "अकाउंट", "प्लेन", "सिंक", "फ़ीड",
            "आर्काइव", "ब्लॉक टाइम", "दिखावट", "निर्धारित", "फ़ॉलो", "क्लाउड", "रिफ़्रेश", "फिर कोशिश",
        )
        val hits = strings("values-hi").flatMap { (name, text) ->
            banned.filter { word ->
                word in text && !(word == "ब्लॉक टाइम" && name.startsWith("social_crew"))
            }.map { "$name: \"$text\" ($it)" }
        }
        assertTrue("non-glossary words in Hindi strings:\n${hits.joinToString("\n")}", hits.isEmpty())
    }

    @Test
    fun `the tour strings exist in both languages`() {
        val keys = listOf(
            "tour_add_title", "tour_add_body", "tour_alerts_title", "tour_alerts_body", "tour_calendar_title",
            "tour_calendar_body", "tour_next", "tour_skip", "tour_skip_a11y", "tour_page_a11y",
        )
        for (folder in listOf("values", "values-hi")) {
            val names = strings(folder).map { it.first }.toSet()
            val missing = keys.filterNot { it in names }
            assertTrue("$folder is missing $missing", missing.isEmpty())
        }
    }

    /** Every translatable (name, text) in res/[folder]/strings*.xml, one entry per plural item. */
    private fun strings(folder: String): List<Pair<String, String>> {
        val files = File("src/main/res/$folder").listFiles { f -> f.name.startsWith("strings") && f.extension == "xml" }.orEmpty()
        assertTrue("no strings in $folder", files.isNotEmpty())
        val builder = DocumentBuilderFactory.newInstance().newDocumentBuilder()
        return files.sortedBy { it.name }.flatMap { file ->
            val root = builder.parse(file).documentElement
            val children = root.childNodes
            (0 until children.length).mapNotNull { children.item(it) as? Element }
                .filter { it.getAttribute("translatable") != "false" }
                .flatMap { element ->
                    val name = element.getAttribute("name")
                    when (element.tagName) {
                        "string" -> listOf(name to element.textContent)
                        "plurals", "string-array" -> {
                            val items = element.getElementsByTagName("item")
                            (0 until items.length).map { name to items.item(it).textContent }
                        }
                        else -> emptyList()
                    }
                }
        }
    }
}
