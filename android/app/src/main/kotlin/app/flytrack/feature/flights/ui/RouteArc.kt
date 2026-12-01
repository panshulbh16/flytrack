package app.flytrack.feature.flights.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.ui.motion.FlyMotion
import app.flytrack.ui.motion.rememberReducedMotion
import app.flytrack.ui.theme.FlyTrackTheme
import kotlin.math.atan2

/**
 * The hero's route line (spec 5.3): a gentle arc between two pearl airport rings, flown part solid midnight, the rest
 * dashed pearl, and the plane on the arc at [progress] (0 before departure), turned along the curve. Decorative:
 * the countdown and the times row already say it, so it is hidden from TalkBack.
 */
@Composable
fun RouteArc(
    depCode: String?,
    arrCode: String?,
    progress: Float,
    modifier: Modifier = Modifier,
    height: Dp = 48.dp,
) {
    val reduced = rememberReducedMotion()
    val animated = remember { Animatable(progress.coerceIn(0f, 1f)) }
    LaunchedEffect(progress, reduced) {
        val target = progress.coerceIn(0f, 1f)
        if (reduced) animated.snapTo(target) else animated.animateTo(target, FlyMotion.spring())
    }
    val ink = MaterialTheme.colorScheme.onSurface
    val pearl = FlyTrackTheme.pearl
    val ringFill = MaterialTheme.colorScheme.surfaceContainerLow
    val plane = painterResource(R.drawable.ic_plane)
    Column(modifier.fillMaxWidth().clearAndSetSemantics {}) {
        Canvas(Modifier.fillMaxWidth().height(height)) {
            val ring = 4.dp.toPx()
            val start = Offset(ring + 1.dp.toPx(), size.height - ring - 2.dp.toPx())
            val end = Offset(size.width - ring - 1.dp.toPx(), start.y)
            // Control point 28% of the width above the chord, clamped to the canvas.
            val lift = (size.width * 0.28f).coerceAtMost(start.y * 2f - 6.dp.toPx())
            val control = Offset(size.width / 2f, start.y - lift)
            val path = Path().apply {
                moveTo(start.x, start.y)
                quadraticTo(control.x, control.y, end.x, end.y)
            }
            val measure = PathMeasure().apply { setPath(path, false) }
            val length = measure.length
            val flownLength = length * animated.value
            // Remaining: dashed pearl.
            drawPath(
                path,
                color = pearl.accentLine,
                style = Stroke(width = 1.5.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 4.dp.toPx())), cap = StrokeCap.Round),
            )
            // Flown: solid ink.
            if (flownLength > 0f) {
                val flown = Path()
                measure.getSegment(0f, flownLength, flown, true)
                drawPath(flown, color = ink, style = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round))
            }
            for (point in listOf(start, end)) {
                drawCircle(ringFill, ring, point)
                drawCircle(pearl.accentLine, ring, point, style = Stroke(1.5.dp.toPx()))
            }
            val at = measure.getPosition(flownLength.coerceIn(0.01f, length - 0.01f))
            val tangent = measure.getTangent(flownLength.coerceIn(0.01f, length - 0.01f))
            val angle = Math.toDegrees(atan2(tangent.y, tangent.x).toDouble()).toFloat()
            val planeSize = 16.dp.toPx()
            translate(at.x - planeSize / 2, at.y - planeSize / 2) {
                // ic_plane points up; turn it to the tangent (east = 90°).
                rotate(angle + 90f, pivot = Offset(planeSize / 2, planeSize / 2)) {
                    with(plane) { draw(Size(planeSize, planeSize), colorFilter = ColorFilter.tint(ink)) }
                }
            }
        }
        if (depCode != null && arrCode != null) {
            Row(Modifier.fillMaxWidth()) {
                Text(depCode, style = FlyTrackTheme.type.caption, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.weight(1f))
                Text(arrCode, style = FlyTrackTheme.type.caption, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

/** Static arc for the empty state: decorative only. */
@Composable
fun RouteArcIllustration(modifier: Modifier = Modifier) {
    Box(modifier) { RouteArc(depCode = null, arrCode = null, progress = 0.55f, height = 96.dp) }
}
