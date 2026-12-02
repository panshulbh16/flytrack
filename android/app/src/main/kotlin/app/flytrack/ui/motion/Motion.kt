package app.flytrack.ui.motion

import android.content.Context
import android.provider.Settings
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.material3.Text
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import app.flytrack.ui.theme.FlyTrackTheme

// Android motion parity with iOS Motion.swift (docs/UI_LIVELY_SPEC.md section 8.5). Compose animation only, no
// new dependencies. Every helper honours "Remove animations" (animator duration scale 0): instant or a cross-fade.

/** Shared easings and specs. */
object FlyMotion {
    val Standard = CubicBezierEasing(0.22f, 1f, 0.36f, 1f)
    val Emphasized = CubicBezierEasing(0.32f, 0.72f, 0f, 1f)

    fun <T> standard(): FiniteAnimationSpec<T> = tween(250, easing = Standard)
    fun <T> emphasized(): FiniteAnimationSpec<T> = tween(400, easing = Emphasized)

    /** Critically damped: settles without a bounce. */
    fun <T> spring(): FiniteAnimationSpec<T> = spring(dampingRatio = 1f, stiffness = Spring.StiffnessMediumLow)
    fun <T> press(): FiniteAnimationSpec<T> = tween(150, easing = Standard)
}

/** Android's "Remove animations" (animator duration scale 0). */
internal fun animationsOff(context: Context): Boolean =
    try {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    } catch (e: SecurityException) {
        false
    }

/** True while the user has turned animations off; read once per composition and again on every resume. */
@Composable
fun rememberReducedMotion(): Boolean {
    val context = LocalContext.current
    var reduced by remember { mutableStateOf(animationsOff(context)) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { reduced = animationsOff(context) }
    return reduced
}

/** Scales a pressable surface to 0.98 while pressed; nothing when animations are off. */
fun Modifier.pressScale(interaction: MutableInteractionSource): Modifier = composed {
    val reduced = rememberReducedMotion()
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed && !reduced) 0.98f else 1f, FlyMotion.press(), label = "press")
    graphicsLayer { scaleX = scale; scaleY = scale }
}

/**
 * The one live dot of a screen: a filled dot with a ring that breathes out every 1.6 s. Static when animations are
 * off, when [active] is false, or while the screen is below STARTED. Decorative: hidden from TalkBack.
 */
@Composable
fun PulsingDot(color: Color, active: Boolean, modifier: Modifier = Modifier, dotSize: Dp = 10.dp) {
    val reduced = rememberReducedMotion()
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val pulsing = active && !reduced && lifecycle.isAtLeast(Lifecycle.State.STARTED)
    Box(modifier.size(dotSize * 2.2f).clearAndSetSemantics {}, contentAlignment = Alignment.Center) {
        if (pulsing) {
            val transition = rememberInfiniteTransition(label = "pulse")
            val t by transition.animateFloat(
                initialValue = 0f,
                targetValue = 1f,
                animationSpec = infiniteRepeatable(tween(1600, easing = LinearEasing), RepeatMode.Restart),
                label = "pulse-t",
            )
            Canvas(Modifier.size(dotSize * 2.2f)) {
                val base = dotSize.toPx() / 2
                drawCircle(color.copy(alpha = 0.35f * (1f - t)), radius = base + base * 1.2f * t, style = Stroke(width = 1.5.dp.toPx()))
            }
        }
        Box(Modifier.size(dotSize).background(color, CircleShape))
    }
}

/**
 * A one-shot glow in the pearl highlight colour when [key] changes (0 → 1 → 0 over 1.2 s). Nothing on first
 * composition and nothing when animations are off.
 */
fun Modifier.highlightOnChange(key: Any?): Modifier = composed {
    val reduced = rememberReducedMotion()
    val glow = remember { Animatable(0f) }
    var first by remember { mutableStateOf(true) }
    val color = FlyTrackTheme.pearl.highlight
    LaunchedEffect(key) {
        if (first) {
            first = false
            return@LaunchedEffect
        }
        if (reduced) return@LaunchedEffect
        glow.snapTo(0f)
        glow.animateTo(1f, tween(300, easing = FlyMotion.Standard))
        glow.animateTo(0f, tween(900, easing = FlyMotion.Standard))
    }
    drawWithContent {
        if (glow.value > 0f) drawRect(color.copy(alpha = 0.6f * glow.value))
        drawContent()
    }
}

/**
 * Text whose changed characters roll in from below (only the digits that change move). Plain text when animations
 * are off. Tabular numerals keep the width steady.
 */
@Composable
fun RollingText(text: String, style: TextStyle, modifier: Modifier = Modifier, color: Color = Color.Unspecified) {
    val reduced = rememberReducedMotion()
    // Per-character rolling is only safe for ASCII (digits, "h", "m", ":"): splitting Devanagari or other scripts
    // into single chars breaks conjuncts and vowel signs. Anything else is drawn whole.
    if (reduced || text.any { it.code > 0x7F }) {
        Text(text, modifier, style = style, color = color, maxLines = 1, softWrap = false)
        return
    }
    Row(modifier.clearAndSetSemantics { contentDescription = text }) {
        text.forEachIndexed { index, char ->
            AnimatedContent(
                targetState = char,
                transitionSpec = {
                    (slideInVertically(FlyMotion.standard()) { it / 2 } + fadeIn(FlyMotion.standard()))
                        .togetherWith(slideOutVertically(FlyMotion.standard()) { -it / 2 } + fadeOut(FlyMotion.standard()))
                },
                label = "roll-$index",
            ) { c ->
                Text(c.toString(), style = style, color = color, maxLines = 1, softWrap = false)
            }
        }
    }
}

/** All haptics go through here (spec 8, haptics map). Haptics stay on with animations off: they are not motion. */
object FlyHaptics {
    fun timelineToggle(haptics: HapticFeedback) = haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
    fun beltRevealed(haptics: HapticFeedback) = haptics.performHapticFeedback(HapticFeedbackType.Confirm)
    fun liveChange(haptics: HapticFeedback) = haptics.performHapticFeedback(HapticFeedbackType.ContextClick)
    fun tracked(haptics: HapticFeedback) = haptics.performHapticFeedback(HapticFeedbackType.Confirm)
}
