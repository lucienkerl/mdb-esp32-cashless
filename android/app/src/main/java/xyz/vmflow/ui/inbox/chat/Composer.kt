package xyz.vmflow.ui.inbox.chat

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.automirrored.outlined.InsertDriveFile
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Movie
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.PhotoCamera
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import coil.compose.AsyncImage
import xyz.vmflow.R
import xyz.vmflow.data.ChatFiles
import xyz.vmflow.data.WhatsAppLogic
import java.io.File
import java.util.UUID

/** Text field, attachments and voice recording below an open chat. */
@Composable
fun Composer(viewModel: ChatViewModel, state: ChatUiState, replyName: String?) {
    val context = LocalContext.current
    val recording by viewModel.recorder.state.collectAsState()
    val focus = remember { FocusRequester() }
    val tooLong = viewModel.draft.length > WhatsAppLogic.MAX_TEXT

    LaunchedEffect(state.replyTo?.id) {
        if (state.replyTo != null) runCatching { focus.requestFocus() }
    }

    fun startRecording() {
        if (!viewModel.recorder.start(File(ChatFiles.outgoing, "${UUID.randomUUID()}.m4a"))) {
            viewModel.notice(R.string.chat_error_mic)
        }
    }
    val microphone = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) startRecording() else viewModel.notice(R.string.chat_error_mic_denied)
    }

    Column(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainer)) {
        state.replyTo?.let { target ->
            Row(Modifier.padding(start = 12.dp, top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                QuoteBox(replyName, describe(target), Modifier.weight(1f))
                IconButton(onClick = { viewModel.reply(null) }) {
                    Icon(Icons.Default.Close, stringResource(R.string.chat_cancel_reply))
                }
            }
        }
        if (state.attachments.isNotEmpty() || state.preparing > 0) Attachments(state, viewModel::removeAttachment)

        if (recording != RecordingState.Idle) {
            RecordingBar(recording, viewModel.recorder, onSend = viewModel::sendVoice)
            return@Column
        }
        if (tooLong) {
            Text(
                stringResource(R.string.chat_error_text_too_long, WhatsAppLogic.MAX_TEXT),
                color = MaterialTheme.colorScheme.error,
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )
        }
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 8.dp),
            verticalAlignment = Alignment.Bottom,
        ) {
            AttachButton(viewModel)
            TextField(
                value = viewModel.draft,
                onValueChange = viewModel::editDraft,
                placeholder = {
                    Text(
                        stringResource(
                            if (state.attachments.isEmpty()) R.string.chat_placeholder else R.string.chat_caption_placeholder,
                        ).let { plain ->
                            // "Message to Erika"; a bare number reads badly after "to".
                            val name = state.conversation?.let(WhatsAppLogic::conversationName).orEmpty()
                            if (state.attachments.isEmpty() && name.any(Char::isLetter)) {
                                stringResource(R.string.chat_placeholder_to, name.substringBefore(' '))
                            } else plain
                        },
                    )
                },
                maxLines = 6,
                isError = tooLong,
                shape = RoundedCornerShape(24.dp),
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                colors = TextFieldDefaults.colors(
                    focusedIndicatorColor = Color.Transparent,
                    unfocusedIndicatorColor = Color.Transparent,
                    errorIndicatorColor = Color.Transparent,
                ),
                modifier = Modifier.weight(1f).focusRequester(focus),
            )
            if (viewModel.draft.isBlank() && state.attachments.isEmpty() && state.preparing == 0) {
                // Green and round like the web and iOS.
                FilledIconButton(
                    onClick = {
                        if (context.has(Manifest.permission.RECORD_AUDIO)) startRecording()
                        else microphone.launch(Manifest.permission.RECORD_AUDIO)
                    },
                    colors = IconButtonDefaults.filledIconButtonColors(containerColor = ChatGreen, contentColor = androidx.compose.ui.graphics.Color.White),
                    modifier = Modifier.padding(start = 4.dp, bottom = 4.dp),
                ) { Icon(Icons.Default.Mic, stringResource(R.string.chat_record)) }
            } else {
                FilledIconButton(
                    onClick = viewModel::send,
                    enabled = !tooLong && state.preparing == 0,
                    colors = IconButtonDefaults.filledIconButtonColors(containerColor = ChatGreen, contentColor = androidx.compose.ui.graphics.Color.White),
                    modifier = Modifier.padding(start = 4.dp, bottom = 4.dp),
                ) { Icon(Icons.AutoMirrored.Filled.Send, stringResource(R.string.action_send)) }
            }
        }
    }
}

private fun Context.has(permission: String) =
    ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

@Composable
private fun AttachButton(viewModel: ChatViewModel) {
    val context = LocalContext.current
    var open by remember { mutableStateOf(false) }

    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(10)) {
        viewModel.attach(context, it)
    }
    val documents = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) {
        viewModel.attach(context, it)
    }
    // Saveable: Android may end the app while the camera is in front.
    var capture by rememberSaveable { mutableStateOf<String?>(null) }
    val camera = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) {
        // Some camera apps report "cancelled" although they saved the picture.
        val file = capture?.let(::File)
        if (file != null && file.length() > 0) viewModel.attach(context, listOf(Uri.fromFile(file)))
        capture = null
    }
    fun takePicture() {
        val file = File(ChatFiles.camera, "${UUID.randomUUID()}.jpg")
        capture = file.path
        runCatching { camera.launch(chatUri(context, file)) }.onFailure { viewModel.notice(R.string.chat_error_camera) }
    }
    // The app declares CAMERA (barcode scanner), so the camera app only opens once it is granted.
    val cameraPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) takePicture() else viewModel.notice(R.string.chat_error_camera)
    }

    Box(Modifier.padding(bottom = 4.dp)) {
        IconButton(onClick = { open = true }) { Icon(Icons.Default.Add, stringResource(R.string.chat_attach)) }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            @Composable
            fun item(icon: ImageVector, label: Int, onClick: () -> Unit) = DropdownMenuItem(
                text = { Text(stringResource(label)) },
                leadingIcon = { Icon(icon, contentDescription = null) },
                onClick = {
                    open = false
                    onClick()
                },
            )
            item(Icons.Outlined.Image, R.string.chat_attach_photo) {
                photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
            }
            item(Icons.Outlined.PhotoCamera, R.string.chat_attach_camera) {
                if (context.has(Manifest.permission.CAMERA)) takePicture()
                else cameraPermission.launch(Manifest.permission.CAMERA)
            }
            item(Icons.AutoMirrored.Outlined.InsertDriveFile, R.string.chat_attach_document) {
                documents.launch(arrayOf("*/*"))
            }
        }
    }
}

@Composable
private fun Attachments(state: ChatUiState, onRemove: (Attachment) -> Unit) {
    val context = LocalContext.current
    Row(
        modifier = Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        state.attachments.forEach { a ->
            Box(
                Modifier.size(88.dp).clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.surfaceContainerHighest),
            ) {
                if (a.kind == "image") {
                    AsyncImage(
                        model = a.file,
                        imageLoader = ChatImages.loader(context),
                        contentDescription = a.name,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize(),
                    )
                } else {
                    Column(
                        Modifier.fillMaxSize().padding(8.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center,
                    ) {
                        Icon(
                            if (a.kind == "video") Icons.Default.Movie else Icons.AutoMirrored.Outlined.InsertDriveFile,
                            contentDescription = null,
                        )
                        Text(a.name, style = MaterialTheme.typography.labelSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
                IconButton(
                    onClick = { onRemove(a) },
                    colors = IconButtonDefaults.iconButtonColors(
                        containerColor = Color.Black.copy(alpha = 0.55f), contentColor = Color.White,
                    ),
                    modifier = Modifier.align(Alignment.TopEnd).padding(2.dp).size(28.dp),
                ) { Icon(Icons.Default.Close, stringResource(R.string.chat_remove_attachment), Modifier.size(16.dp)) }
            }
        }
        if (state.preparing > 0) CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.dp)
    }
}
