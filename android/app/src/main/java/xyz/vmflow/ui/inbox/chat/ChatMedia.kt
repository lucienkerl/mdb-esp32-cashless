package xyz.vmflow.ui.inbox.chat

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.core.content.FileProvider
import coil.ImageLoader
import coil.annotation.ExperimentalCoilApi
import coil.disk.DiskCache
import coil.memory.MemoryCache
import coil.request.ImageRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import xyz.vmflow.VMflowApp
import xyz.vmflow.data.ChatFiles
import xyz.vmflow.data.ProductEditLogic
import xyz.vmflow.data.WhatsAppLogic
import xyz.vmflow.data.WhatsAppRepository
import xyz.vmflow.models.WhatsAppMessage
import java.io.File
import java.util.UUID

/** A file ready to be sent: already our own copy in [ChatFiles.outgoing]. */
data class Attachment(
    val file: File,
    /** image | video | document */
    val kind: String,
    val mimeType: String,
    val name: String,
)

class FileTooLargeException : Exception()

/** Longest side of a sent photo; WhatsApp shows no more than that. */
private const val MAX_PHOTO_SIDE = 2560

/**
 * Copies what the user picked. Must happen right away: the permission to read
 * [uri] ends with the app, but an unsent message may be delivered tomorrow.
 * Photos become upright JPEGs without the location in their metadata.
 */
suspend fun loadAttachment(context: Context, uri: Uri): Attachment = withContext(Dispatchers.IO) {
    val resolver = context.contentResolver
    val mime = resolver.getType(uri)?.lowercase() ?: "application/octet-stream"
    var name = "file"
    var size = 0L
    if (uri.scheme == "content") {
        runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                if (it.moveToFirst()) {
                    name = it.getString(0) ?: name
                    size = if (it.isNull(1)) 0 else it.getLong(1)
                }
            }
        }
    }
    if (size > WhatsAppLogic.MAX_UPLOAD_BYTES) throw FileTooLargeException()
    val kind = WhatsAppLogic.mediaKind(mime)
    if (kind == "image") {
        photoToJpeg(context, uri)?.let { jpeg ->
            return@withContext Attachment(jpeg, "image", "image/jpeg", name.substringBeforeLast('.') + ".jpg")
        }
    }
    val target = File(ChatFiles.outgoing, UUID.randomUUID().toString())
    try {
        val input = resolver.openInputStream(uri) ?: error("unreadable")
        input.use { source ->
            target.outputStream().use { sink ->
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val n = source.read(buffer)
                    if (n < 0) break
                    total += n
                    // The announced size is only a hint.
                    if (total > WhatsAppLogic.MAX_UPLOAD_BYTES) throw FileTooLargeException()
                    sink.write(buffer, 0, n)
                }
            }
        }
    } catch (e: Exception) {
        target.delete()
        throw e
    }
    // A photo this phone cannot read still goes out, as a file.
    Attachment(target, if (kind == "image") "document" else kind, mime, name)
}

internal fun photoToJpeg(context: Context, uri: Uri): File? = try {
    val resolver = context.contentResolver
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
    val decoded = if (bounds.outWidth <= 0) null else resolver.openInputStream(uri)?.use {
        BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply {
            inSampleSize = ProductEditLogic.sampleSize(bounds.outWidth, bounds.outHeight, MAX_PHOTO_SIDE)
        })
    }
    decoded?.let { bitmap ->
        val orientation = resolver.openInputStream(uri)?.use {
            runCatching {
                ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
            }.getOrNull()
        }
        val (w, h) = ProductEditLogic.scaledDimensions(bitmap.width, bitmap.height, MAX_PHOTO_SIDE)
        val matrix = Matrix().apply {
            postScale(w.toFloat() / bitmap.width, h.toFloat() / bitmap.height)
            when (orientation) {
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> postScale(-1f, 1f)
                ExifInterface.ORIENTATION_ROTATE_180 -> postRotate(180f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> postScale(1f, -1f)
                ExifInterface.ORIENTATION_TRANSPOSE -> { postRotate(90f); postScale(-1f, 1f) }
                ExifInterface.ORIENTATION_ROTATE_90 -> postRotate(90f)
                ExifInterface.ORIENTATION_TRANSVERSE -> { postRotate(270f); postScale(-1f, 1f) }
                ExifInterface.ORIENTATION_ROTATE_270 -> postRotate(270f)
            }
        }
        var result = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (result.hasAlpha()) {
            // JPEG has no transparency and would turn it black.
            val flat = Bitmap.createBitmap(result.width, result.height, Bitmap.Config.ARGB_8888)
            Canvas(flat).apply { drawColor(Color.WHITE); drawBitmap(result, 0f, 0f, null) }
            result = flat
        }
        File(ChatFiles.outgoing, "${UUID.randomUUID()}.jpg").also { file ->
            file.outputStream().use { result.compress(Bitmap.CompressFormat.JPEG, 85, it) }
        }
    }
} catch (_: Exception) {
    null
} catch (_: OutOfMemoryError) {
    null
}

fun chatUri(context: Context, file: File): Uri =
    FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)

/** Coil with its own cache, so signing out can remove every customer photo. */
@OptIn(ExperimentalCoilApi::class)
object ChatImages {
    private var loader: ImageLoader? = null

    fun loader(context: Context): ImageLoader = loader ?: ImageLoader.Builder(context.applicationContext)
        .memoryCache { MemoryCache.Builder(context).maxSizePercent(0.15).build() }
        .diskCache { DiskCache.Builder().directory(ChatFiles.images).maxSizeBytes(100L * 1024 * 1024).build() }
        .respectCacheHeaders(false)
        .build()
        .also { loader = it }

    fun clear() {
        val current = loader
        if (current == null) {
            ChatFiles.images.deleteRecursively()
        } else {
            current.memoryCache?.clear()
            current.diskCache?.clear()
        }
    }
}

/**
 * Request for a stored picture. Cached by its path, because the signed URL
 * changes every hour while the file never does.
 */
@Composable
fun rememberChatImage(path: String?): ImageRequest? {
    val request by produceState<ImageRequest?>(null, path) {
        value = path?.let {
            try {
                ImageRequest.Builder(VMflowApp.instance)
                    .data(WhatsAppRepository.signedUrl(it))
                    .memoryCacheKey(it)
                    .diskCacheKey(it)
                    .crossfade(true)
                    .build()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                null
            }
        }
    }
    return request
}

/** Downloads a message's file under a harmless name, for other apps. */
suspend fun downloadForSharing(message: WhatsAppMessage): File = withContext(Dispatchers.IO) {
    // Photos and videos in the format every app reads, documents untouched.
    val path = (if (message.type == "document") message.mediaPath else WhatsAppLogic.playablePath(message))
        ?: error("no file")
    val fallback = "${message.type}.${path.substringAfterLast('.', "bin")}"
    val folder = File(ChatFiles.shared, message.id.filter { it.isLetterOrDigit() || it == '-' }).apply { mkdirs() }
    // A converted file no longer fits its old name ("clip.mov").
    val name = message.fileName.takeIf { path == message.mediaPath }
    val file = File(folder, WhatsAppLogic.safeFileName(name, fallback))
    if (!file.exists()) WhatsAppRepository.download(path, file)
    file
}

private fun mimeOf(message: WhatsAppMessage): String =
    (if (message.type != "document" && message.playbackPath != null) {
        MimeTypeMap.getSingleton().getMimeTypeFromExtension(message.playbackPath.substringAfterLast('.'))
    } else {
        message.mimeType
    })?.substringBefore(';')?.trim()?.takeIf { Regex("""[\w.+-]+/[\w.+-]+""").matches(it) }
        ?: "application/octet-stream"

/** False when no app can show the file; sharing still works then. */
fun openFile(context: Context, file: File, message: WhatsAppMessage): Boolean = try {
    context.startActivity(
        Intent(Intent.ACTION_VIEW)
            .setDataAndType(chatUri(context, file), mimeOf(message))
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
    )
    true
} catch (_: ActivityNotFoundException) {
    false
}

fun shareFile(context: Context, file: File, message: WhatsAppMessage) {
    val uri = chatUri(context, file)
    val send = Intent(Intent.ACTION_SEND).setType(mimeOf(message)).putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    // Needed for the preview in Android's share sheet.
    send.clipData = ClipData.newUri(context.contentResolver, file.name, uri)
    context.startActivity(Intent.createChooser(send, null))
}
