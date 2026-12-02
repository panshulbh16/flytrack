package app.flytrack.feature.airtime

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.ui.theme.FlyTrackTheme
import java.util.Locale

// Airline monogram tiles (docs/AIR_TIME_SPEC.md 3.7): the two-character airline code in white on a flat
// colour. No logos and no liveries anywhere. The colour rule is pure and identical on iOS.

/** One curated airline: a plain colour close to the airline's main colour (not a logo) and its name. */
data class MonogramAirline(val name: String, val rgb: Int)

/** Curated colours, darkened where needed so white text is at least 4.5:1. */
val MONOGRAM_AIRLINES: Map<String, MonogramAirline> = mapOf(
    "6E" to MonogramAirline("IndiGo", 0x1F2F86),
    "AI" to MonogramAirline("Air India", 0xB01E2C),
    "IX" to MonogramAirline("Air India Express", 0xB8451F),
    "UK" to MonogramAirline("Vistara", 0x5B2A5E),
    "SG" to MonogramAirline("SpiceJet", 0xB5202A),
    "QP" to MonogramAirline("Akasa Air", 0x5A2D82),
    "S5" to MonogramAirline("Star Air", 0x1F5FA8),
    "I5" to MonogramAirline("AIX Connect", 0xB5121B),
    "EK" to MonogramAirline("Emirates", 0xB01226),
    "QR" to MonogramAirline("Qatar Airways", 0x5C0632),
    "EY" to MonogramAirline("Etihad Airways", 0x3D3935),
    "SV" to MonogramAirline("Saudia", 0x0B5D3B),
    "WY" to MonogramAirline("Oman Air", 0x7A1F2B),
    "TK" to MonogramAirline("Turkish Airlines", 0xB30F16),
    "SQ" to MonogramAirline("Singapore Airlines", 0x1D3A6B),
    "CX" to MonogramAirline("Cathay Pacific", 0x005D63),
    "TG" to MonogramAirline("Thai Airways", 0x4B2A7B),
    "MH" to MonogramAirline("Malaysia Airlines", 0x1A3C8F),
    "AK" to MonogramAirline("AirAsia", 0xB5121B),
    "3K" to MonogramAirline("Jetstar Asia", 0xB8400F),
    "VN" to MonogramAirline("Vietnam Airlines", 0x00607A),
    "KE" to MonogramAirline("Korean Air", 0x1B5E9E),
    "NH" to MonogramAirline("ANA", 0x13448F),
    "JL" to MonogramAirline("Japan Airlines", 0xA30018),
    "UL" to MonogramAirline("SriLankan Airlines", 0x8A1538),
    "QF" to MonogramAirline("Qantas", 0xB8001F),
    "NZ" to MonogramAirline("Air New Zealand", 0x1F1F1F),
    "ET" to MonogramAirline("Ethiopian Airlines", 0x1F6B36),
    "BA" to MonogramAirline("British Airways", 0x1B3E8A),
    "LH" to MonogramAirline("Lufthansa", 0x05164D),
    "AF" to MonogramAirline("Air France", 0x002157),
    "KL" to MonogramAirline("KLM", 0x00679A),
    "LX" to MonogramAirline("SWISS", 0xB01020),
    "VS" to MonogramAirline("Virgin Atlantic", 0xA8002A),
    "FR" to MonogramAirline("Ryanair", 0x073590),
    "U2" to MonogramAirline("easyJet", 0xB34A00),
    "AA" to MonogramAirline("American Airlines", 0x0A4F8C),
    "DL" to MonogramAirline("Delta Air Lines", 0x003A70),
    "UA" to MonogramAirline("United Airlines", 0x0033A0),
    "WN" to MonogramAirline("Southwest Airlines", 0x304CB2),
    "AC" to MonogramAirline("Air Canada", 0xB81F1A),
    "AS" to MonogramAirline("Alaska Airlines", 0x01426A),
    "B6" to MonogramAirline("JetBlue", 0x003876),
)

/** Colours for airlines outside the curated table; white text is at least 6:1 on each. */
val MONOGRAM_FALLBACK_PALETTE: List<Int> = listOf(
    0x2F4A7A, 0x3F5E8C, 0x2E6474, 0x2F6B5A, 0x4A6B3F, 0x375A5A,
    0x8A4B3A, 0x8C3F4E, 0x7A3F6B, 0x5A4585, 0x44508F, 0x4A5563,
)

/** The airline code as the tile shows it: two characters from A–Z and 0–9, upper-cased; null otherwise. */
fun monogramCode(code: String?): String? {
    val upper = code?.uppercase(Locale.ROOT) ?: return null
    if (upper.length != 2 || upper.any { it !in 'A'..'Z' && it !in '0'..'9' }) return null
    return upper
}

/** 32-bit FNV-1a of the two ASCII bytes of [code] (already validated). */
fun monogramHash(code: String): UInt {
    var h = 2166136261u
    for (c in code) {
        h = h xor c.code.toUInt()
        h *= 16777619u
    }
    return h
}

/**
 * The tile colour as 0xRRGGBB: the curated colour, else a palette colour picked by the hash of the code.
 * Null when [code] is not a two-character airline code (the generic tile is drawn).
 */
fun monogramColor(code: String?): Int? {
    val valid = monogramCode(code) ?: return null
    MONOGRAM_AIRLINES[valid]?.let { return it.rgb }
    return MONOGRAM_FALLBACK_PALETTE[(monogramHash(valid) % MONOGRAM_FALLBACK_PALETTE.size.toUInt()).toInt()]
}

/** The airline's display name: the server's name, else the curated table's, else the code; null without a code. */
fun airlineDisplayName(serverName: String?, code: String?): String? =
    serverName?.takeIf { it.isNotBlank() } ?: monogramCode(code)?.let { MONOGRAM_AIRLINES[it]?.name } ?: code?.takeIf { it.isNotBlank() }

/**
 * The tile: 40dp (radius 8, 15sp) or 28dp (radius 6, 11sp). The text is a mark, so it does not follow the
 * font-size setting, and the tile is hidden from TalkBack (the row's label names the airline).
 */
@Composable
fun AirlineMonogramTile(code: String?, modifier: Modifier = Modifier, size: Dp = 40.dp) {
    val small = size < 36.dp
    val shape = RoundedCornerShape(if (small) 6.dp else 8.dp)
    val color = monogramColor(code)
    val text = monogramCode(code)
    Box(
        modifier
            .size(size)
            .clip(shape)
            .background(if (color != null) Color(0xFF000000 or color.toLong()) else FlyTrackTheme.pearl.highlight)
            .clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        if (color != null && text != null) {
            // dp turned into sp at the current font scale: the mark keeps its size at every text size.
            val fontSize = with(LocalDensity.current) { (if (small) 11.dp else 15.dp).toSp() }
            Text(
                text = text,
                color = Color.White,
                style = TextStyle(fontFamily = FontFamily.Default, fontWeight = FontWeight.SemiBold, fontSize = fontSize),
                maxLines = 1,
                softWrap = false,
            )
        } else {
            Icon(
                painterResource(R.drawable.ic_plane),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(if (small) 16.dp else 20.dp),
            )
        }
    }
}
