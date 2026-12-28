package app.flytrack.feature.airtime

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.ui.components.PrimaryButton
import java.time.LocalDate
import kotlinx.coroutines.CancellationException

@Composable
internal fun AirTimeReview(airTime: AirTime, year: Int, today: LocalDate) {
    val context = LocalContext.current
    val share = rememberAirTimeShare()
    var format by rememberSaveable { mutableStateOf(ReviewFormat.STORY) }
    val content = remember(context, airTime, year, today, format) {
        reviewContent(context, airTime, year, today, format)
    } ?: return
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(stringResource(R.string.passport_card_caption), Modifier.semantics { heading() },
            style = MaterialTheme.typography.titleLarge)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            ReviewFormat.entries.forEach { choice ->
                FilterChip(
                    selected = format == choice, onClick = { format = choice },
                    label = { Text(stringResource(if (choice == ReviewFormat.STORY) R.string.review_story else R.string.review_feed)) },
                )
            }
        }
        // A different chip or format must never briefly expose/share the old bitmap.
        key(content) {
            var attempt by remember { mutableStateOf(0) }
            val preview by produceState<Result<Bitmap>?>(initialValue = null, key1 = attempt) {
                value = null
                value = try {
                    Result.success(share.render(content))
                } catch (e: CancellationException) {
                    throw e
                } catch (error: Exception) {
                    Result.failure(error)
                }
            }
            val image = preview?.getOrNull()
            val description = (content.fields + content.highlights).joinToString(", ") { "${it.label} ${it.value}" }
            if (image != null) {
                Image(image.asImageBitmap(), "${content.shareText}. $description. ${content.footer}",
                    Modifier.align(Alignment.CenterHorizontally).widthIn(max = 360.dp).heightIn(max = 480.dp)
                        .aspectRatio(SHARE_CARD_WIDTH.toFloat() / format.pixelHeight)
                        .clip(RoundedCornerShape(16.dp)))
            }
            val failed = preview?.isFailure == true
            if (failed) Text(stringResource(R.string.passport_share_failed))
            PrimaryButton(
                text = stringResource(if (failed) R.string.action_retry else R.string.passport_share_action),
                onClick = { if (image == null) attempt++ else share.shareReview(content, image) },
                modifier = Modifier.fillMaxWidth(), loading = preview == null,
            )
        }
    }
}
