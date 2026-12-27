package xyz.vmflow.ui.inbox.chat

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.net.Uri
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Gesture
import androidx.compose.material.icons.filled.TouchApp
import androidx.compose.material.icons.outlined.Circle
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asAndroidPath
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import xyz.vmflow.R
import xyz.vmflow.data.ChatFiles
import xyz.vmflow.data.WhatsAppLogic
import xyz.vmflow.models.WhatsAppMessage
import java.io.File
import java.util.UUID
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

// Drawing on a picture to answer with it, as in WhatsApp and Telegram: "press here".
// The same tools, colours and sizes as on the web and iOS.

enum class MarkupTool { SELECT, PEN, ARROW, CIRCLE }

/** [points] are 0..1 of the picture, so the drawing fits the picture at any size. [tool] is never SELECT. */
data class MarkupStroke(val tool: MarkupTool, val color: Int, val points: List<Offset>)

/** Every change keeps the drawing before it, so it can be taken back and done again. */
data class MarkupHistory(
    val strokes: List<MarkupStroke> = emptyList(),
    val undo: List<List<MarkupStroke>> = emptyList(),
    val redo: List<List<MarkupStroke>> = emptyList(),
) {
    fun commit(next: List<MarkupStroke>) = MarkupHistory(next, undo + listOf(strokes), emptyList())
    fun undone() = if (undo.isEmpty()) this else MarkupHistory(undo.last(), undo.dropLast(1), redo + listOf(strokes))
    fun redone() = if (redo.isEmpty()) this else MarkupHistory(redo.last(), undo + listOf(strokes), redo.dropLast(1))
}

object Markup {
    /** Red, yellow, green, blue, white, black. */
    val colors = listOf(0xFFFF3B30, 0xFFFFCC00, 0xFF34C759, 0xFF0A84FF, 0xFFFFFFFF, 0xFF000000).map { Color(it) }

    /** A share of the picture's shorter side, so it looks the same on the phone and in the sent photo. */
    fun lineWidth(size: Size): Float = max(2f, min(size.width, size.height) * 0.012f)

    /** An arrow or a circle needs a little length; a pen tap is a dot. */
    fun isMark(stroke: MarkupStroke): Boolean {
        if (stroke.points.isEmpty()) return false
        if (stroke.tool == MarkupTool.PEN) return true
        val a = stroke.points.first()
        val b = stroke.points.last()
        return hypot(b.x - a.x, b.y - a.y) > 0.02f
    }

    fun path(stroke: MarkupStroke, size: Size): Path {
        val points = stroke.points.map { Offset(it.x * size.width, it.y * size.height) }
        val path = Path()
        val a = points.firstOrNull() ?: return path
        val b = points.last()
        when (stroke.tool) {
            MarkupTool.SELECT, MarkupTool.PEN -> {
                path.moveTo(a.x, a.y)
                if (points.size == 1) path.lineTo(a.x + 0.1f, a.y)
                points.drop(1).forEach { path.lineTo(it.x, it.y) }
            }
            MarkupTool.ARROW -> {
                val width = lineWidth(size)
                val length = hypot(b.x - a.x, b.y - a.y)
                val head = max(width * 3.5f, min(length * 0.3f, width * 7f))
                val angle = atan2(b.y - a.y, b.x - a.x)
                path.moveTo(a.x, a.y)
                path.lineTo(b.x, b.y)
                for (side in listOf(-0.5f, 0.5f)) {
                    path.moveTo(b.x, b.y)
                    path.lineTo(b.x - head * cos(angle + side), b.y - head * sin(angle + side))
                }
            }
            MarkupTool.CIRCLE -> path.addOval(
                androidx.compose.ui.geometry.Rect(min(a.x, b.x), min(a.y, b.y), max(a.x, b.x), max(a.y, b.y)),
            )
        }
        return path
    }

    /** The lines a stroke is made of, in pixels of [size]; a circle as 64 points round. */
    fun lines(stroke: MarkupStroke, size: Size): List<List<Offset>> {
        val points = stroke.points.map { Offset(it.x * size.width, it.y * size.height) }
        val a = points.firstOrNull() ?: return emptyList()
        val b = points.last()
        return when (stroke.tool) {
            MarkupTool.SELECT, MarkupTool.PEN -> listOf(points)
            MarkupTool.ARROW -> {
                val width = lineWidth(size)
                val length = hypot(b.x - a.x, b.y - a.y)
                val head = max(width * 3.5f, min(length * 0.3f, width * 7f))
                val angle = atan2(b.y - a.y, b.x - a.x)
                listOf(listOf(a, b)) + listOf(-0.5f, 0.5f).map { side ->
                    listOf(b, Offset(b.x - head * cos(angle + side), b.y - head * sin(angle + side)))
                }
            }
            MarkupTool.CIRCLE -> {
                val cx = (a.x + b.x) / 2; val cy = (a.y + b.y) / 2
                val rx = kotlin.math.abs(b.x - a.x) / 2; val ry = kotlin.math.abs(b.y - a.y) / 2
                listOf((0..64).map { i ->
                    val t = i / 64f * 2 * Math.PI.toFloat()
                    Offset(cx + rx * cos(t), cy + ry * sin(t))
                })
            }
        }
    }

    /** Index of the topmost stroke within [tolerance] pixels of [point], or -1. */
    fun hit(strokes: List<MarkupStroke>, point: Offset, size: Size, tolerance: Float): Int {
        for (index in strokes.indices.reversed()) {
            val near = lines(strokes[index], size).any { line ->
                if (line.size == 1) (point - line[0]).getDistance() <= tolerance
                else line.zipWithNext().any { (a, b) -> distance(point, a, b) <= tolerance }
            }
            if (near) return index
        }
        return -1
    }

    private fun distance(p: Offset, a: Offset, b: Offset): Float {
        val d = b - a
        val length = d.x * d.x + d.y * d.y
        val t = if (length == 0f) 0f else (((p.x - a.x) * d.x + (p.y - a.y) * d.y) / length).coerceIn(0f, 1f)
        return (p - (a + d * t)).getDistance()
    }

    /** [offset] in shares of the picture, like the points. */
    fun moved(stroke: MarkupStroke, offset: Offset) = stroke.copy(points = stroke.points.map { it + offset })

    /** Box round a stroke, with room for the line itself. */
    fun bounds(stroke: MarkupStroke, size: Size): androidx.compose.ui.geometry.Rect {
        val points = lines(stroke, size).flatten()
        val pad = lineWidth(size) / 2 + 6f
        return androidx.compose.ui.geometry.Rect(
            points.minOf { it.x } - pad, points.minOf { it.y } - pad, points.maxOf { it.x } + pad, points.maxOf { it.y } + pad,
        )
    }

    /** The picture with the drawing burnt in, as a JPEG ready to send. */
    fun render(picture: Bitmap, strokes: List<MarkupStroke>): File {
        val result = picture.copy(Bitmap.Config.ARGB_8888, true)
        val size = Size(result.width.toFloat(), result.height.toFloat())
        val canvas = android.graphics.Canvas(result)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
            strokeWidth = lineWidth(size)
        }
        strokes.forEach {
            paint.color = colors[it.color].toArgb()
            canvas.drawPath(path(it, size).asAndroidPath(), paint)
        }
        return File(ChatFiles.outgoing, "${UUID.randomUUID()}.jpg").also { file ->
            file.outputStream().use { result.compress(Bitmap.CompressFormat.JPEG, 85, it) }
        }
    }
}

/** Draw on [message]'s picture and send it back as an answer to it. */
@Composable
fun MarkupEditor(message: WhatsAppMessage, local: File?, onSend: (File, String) -> Unit, onClose: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var picture by remember { mutableStateOf<Bitmap?>(null) }
    var failed by remember { mutableStateOf(false) }
    var tool by remember { mutableStateOf(MarkupTool.PEN) }
    var color by remember { mutableIntStateOf(0) }
    var history by remember { mutableStateOf(MarkupHistory()) }
    val strokes = history.strokes
    var current by remember { mutableStateOf<MarkupStroke?>(null) }
    // With "select": the stroke picked to move, recolour or delete, and where it is while dragged.
    var pickedStroke by remember { mutableIntStateOf(-1) }
    var dragged by remember { mutableStateOf<List<MarkupStroke>?>(null) }
    val pickColor = { index: Int ->
        color = index
        val chosen = history.strokes.getOrNull(pickedStroke)
        if (chosen != null && chosen.color != index) {
            history = history.commit(history.strokes.mapIndexed { i, s -> if (i == pickedStroke) s.copy(color = index) else s })
        }
    }
    var caption by remember { mutableStateOf("") }
    var confirmDiscard by remember { mutableStateOf(false) }
    var sending by remember { mutableStateOf(false) }
    val close = { if (strokes.isEmpty()) onClose() else confirmDiscard = true }

    LaunchedEffect(message.id) {
        picture = try {
            withContext(Dispatchers.IO) {
                // Upright and at most as large as a sent photo, like a picked one.
                val source = local ?: downloadForSharing(message)
                val jpeg = photoToJpeg(context, Uri.fromFile(source))
                jpeg?.let { BitmapFactory.decodeFile(it.path).also { _ -> it.delete() } }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        }
        failed = picture == null
    }

    Dialog(
        onDismissRequest = close,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        Column(Modifier.fillMaxSize().background(Color.Black)) {
            // The dialog has its own window: read focus and keyboard from inside it.
            val focus = LocalFocusManager.current
            val keyboard = LocalSoftwareKeyboardController.current
            Row(
                modifier = Modifier.fillMaxWidth().statusBarsPadding().padding(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val iconColors = IconButtonDefaults.iconButtonColors(contentColor = Color.White, disabledContentColor = Color.White.copy(alpha = 0.3f))
                IconButton(onClick = close, colors = iconColors) { Icon(Icons.Default.Close, stringResource(R.string.action_cancel)) }
                Text(
                    stringResource(R.string.chat_draw),
                    color = Color.White,
                    style = androidx.compose.material3.MaterialTheme.typography.titleMedium,
                    modifier = Modifier.weight(1f).padding(start = 4.dp),
                )
                if (pickedStroke in strokes.indices) {
                    IconButton(
                        onClick = { history = history.commit(strokes.filterIndexed { i, _ -> i != pickedStroke }); pickedStroke = -1 },
                        colors = IconButtonDefaults.iconButtonColors(contentColor = Color(0xFFFF453A)),
                    ) { Icon(Icons.Default.Delete, stringResource(R.string.chat_draw_delete)) }
                }
                IconButton(onClick = { pickedStroke = -1; history = history.undone() }, enabled = history.undo.isNotEmpty(), colors = iconColors) {
                    Icon(Icons.AutoMirrored.Filled.Undo, stringResource(R.string.chat_draw_undo))
                }
                IconButton(onClick = { pickedStroke = -1; history = history.redone() }, enabled = history.redo.isNotEmpty(), colors = iconColors) {
                    Icon(Icons.AutoMirrored.Filled.Redo, stringResource(R.string.chat_draw_redo))
                }
            }
            BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().padding(vertical = 8.dp), contentAlignment = Alignment.Center) {
                val bitmap = picture
                when {
                    bitmap != null -> {
                        val density = LocalDensity.current
                        val boxW = constraints.maxWidth.toFloat()
                        val boxH = constraints.maxHeight.toFloat()
                        val scale = min(boxW / bitmap.width, boxH / bitmap.height)
                        val w = bitmap.width * scale
                        val h = bitmap.height * scale
                        val image = remember(bitmap) { bitmap.asImageBitmap() }
                        val label = stringResource(R.string.chat_draw_canvas)
                        Box(
                            Modifier
                                .size(with(density) { w.toDp() }, with(density) { h.toDp() })
                                .semantics { contentDescription = label }
                                .pointerInput(tool, color) {
                                    awaitEachGesture {
                                        val down = awaitFirstDown()
                                        focus.clearFocus()
                                        keyboard?.hide()
                                        fun at(p: Offset) = Offset((p.x / size.width).coerceIn(0f, 1f), (p.y / size.height).coerceIn(0f, 1f))
                                        if (tool == MarkupTool.SELECT) {
                                            val area = Size(size.width.toFloat(), size.height.toFloat())
                                            val base = history.strokes
                                            val picked = Markup.hit(base, down.position, area, 22.dp.toPx())
                                            pickedStroke = picked
                                            down.consume()
                                            var moved = false
                                            while (true) {
                                                val event = awaitPointerEvent()
                                                val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                                if (!change.pressed) break
                                                if (picked >= 0) {
                                                    val d = change.position - down.position
                                                    if (d != Offset.Zero) moved = true
                                                    val offset = Offset(d.x / area.width, d.y / area.height)
                                                    dragged = base.mapIndexed { i, s -> if (i == picked) Markup.moved(s, offset) else s }
                                                }
                                                change.consume()
                                            }
                                            dragged?.let { if (moved) history = history.commit(it) }
                                            dragged = null
                                            return@awaitEachGesture
                                        }
                                        val start = at(down.position)
                                        current = MarkupStroke(tool, color, listOf(start))
                                        down.consume()
                                        while (true) {
                                            val event = awaitPointerEvent()
                                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                            if (!change.pressed) break
                                            val p = at(change.position)
                                            current = current?.let {
                                                if (tool == MarkupTool.PEN) it.copy(points = it.points + p)
                                                else it.copy(points = listOf(it.points.first(), p))
                                            }
                                            change.consume()
                                        }
                                        current?.let { if (Markup.isMark(it)) history = history.commit(history.strokes + it) }
                                        current = null
                                    }
                                },
                        ) {
                            Image(image, contentDescription = null, modifier = Modifier.fillMaxSize())
                            Canvas(Modifier.fillMaxSize()) {
                                val style = Stroke(width = Markup.lineWidth(size), cap = StrokeCap.Round, join = StrokeJoin.Round)
                                val shown = dragged ?: strokes
                                (shown + listOfNotNull(current)).forEach {
                                    drawPath(Markup.path(it, size), Markup.colors[it.color], style = style)
                                }
                                shown.getOrNull(pickedStroke)?.let {
                                    val box = Markup.bounds(it, size)
                                    drawRect(
                                        Color.White, box.topLeft, box.size,
                                        style = Stroke(width = 1.5.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(18f, 12f))),
                                    )
                                }
                            }
                        }
                    }
                    failed -> Text(stringResource(R.string.chat_media_failed), color = Color.White)
                    else -> CircularProgressIndicator(color = Color.White)
                }
            }
            if (picture != null) {
                Column(
                    Modifier.fillMaxWidth().background(Color.Black.copy(alpha = 0.7f)).navigationBarsPadding().imePadding()
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        MarkupTool.entries.forEach { item ->
                            val chosen = tool == item
                            val label = stringResource(
                                when (item) {
                                    MarkupTool.SELECT -> R.string.chat_draw_select
                                    MarkupTool.PEN -> R.string.chat_draw_pen
                                    MarkupTool.ARROW -> R.string.chat_draw_arrow
                                    MarkupTool.CIRCLE -> R.string.chat_draw_circle
                                },
                            )
                            Box(
                                Modifier.size(36.dp).background(if (chosen) Color.White else Color.White.copy(alpha = 0.12f), CircleShape)
                                    .clickable { tool = item; if (item != MarkupTool.SELECT) pickedStroke = -1 }
                                    .semantics { contentDescription = label; selected = chosen },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    when (item) {
                                        MarkupTool.SELECT -> Icons.Default.TouchApp
                                        MarkupTool.PEN -> Icons.Default.Gesture
                                        MarkupTool.ARROW -> Icons.AutoMirrored.Filled.ArrowForward
                                        MarkupTool.CIRCLE -> Icons.Outlined.Circle
                                    },
                                    contentDescription = null,
                                    tint = if (chosen) Color.Black else Color.White,
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                        }
                        Spacer(Modifier.weight(1f).size(4.dp))
                        val names = listOf(
                            R.string.chat_draw_red, R.string.chat_draw_yellow, R.string.chat_draw_green,
                            R.string.chat_draw_blue, R.string.chat_draw_white, R.string.chat_draw_black,
                        ).map { stringResource(it) }
                        Markup.colors.forEachIndexed { index, c ->
                            val chosen = color == index
                            Box(
                                Modifier.size(28.dp).border(if (chosen) 2.dp else 0.dp, if (chosen) Color.White else Color.Transparent, CircleShape)
                                    .padding(3.dp).background(c, CircleShape).border(1.dp, Color.White.copy(alpha = 0.6f), CircleShape)
                                    .clickable { pickColor(index) }
                                    .semantics { contentDescription = names[index]; selected = chosen },
                            )
                        }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(
                            value = caption,
                            onValueChange = { caption = it },
                            placeholder = { Text(stringResource(R.string.chat_caption_placeholder)) },
                            maxLines = 4,
                            modifier = Modifier.weight(1f),
                            colors = OutlinedTextFieldDefaults.colors(
                                focusedTextColor = Color.White, unfocusedTextColor = Color.White,
                                focusedBorderColor = Color.White.copy(alpha = 0.6f), unfocusedBorderColor = Color.White.copy(alpha = 0.3f),
                                cursorColor = Color.White,
                                focusedPlaceholderColor = Color.White.copy(alpha = 0.5f), unfocusedPlaceholderColor = Color.White.copy(alpha = 0.5f),
                            ),
                        )
                        FilledIconButton(
                            onClick = {
                                val bitmap = picture ?: return@FilledIconButton
                                sending = true
                                scope.launch {
                                    val file = withContext(Dispatchers.Default) { runCatching { Markup.render(bitmap, strokes) }.getOrNull() }
                                    sending = false
                                    if (file != null) onSend(file, caption.trim()) else failed = true
                                }
                            },
                            enabled = strokes.isNotEmpty() && !sending && caption.trim().length <= WhatsAppLogic.MAX_CAPTION,
                            colors = IconButtonDefaults.filledIconButtonColors(containerColor = ChatGreen, contentColor = Color.White),
                            modifier = Modifier.size(48.dp),
                        ) {
                            if (sending) CircularProgressIndicator(Modifier.size(20.dp), color = Color.White, strokeWidth = 2.dp)
                            else Icon(Icons.AutoMirrored.Filled.Send, stringResource(R.string.chat_draw_send))
                        }
                    }
                }
            }
        }
        if (confirmDiscard) {
            AlertDialog(
                onDismissRequest = { confirmDiscard = false },
                title = { Text(stringResource(R.string.chat_draw_discard)) },
                confirmButton = { TextButton(onClick = { confirmDiscard = false; onClose() }) { Text(stringResource(R.string.chat_draw_discard_action)) } },
                dismissButton = { TextButton(onClick = { confirmDiscard = false }) { Text(stringResource(R.string.action_cancel)) } },
            )
        }
    }
}
