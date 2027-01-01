package city.markdown.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Inbox
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.rememberDrawerState
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import city.markdown.core.Blossom
import city.markdown.core.ClientBuildInfo
import city.markdown.core.ClientGateResult
import city.markdown.core.ClientStateRules
import city.markdown.core.DeletedNoteSummary
import city.markdown.core.DeviceActor
import city.markdown.core.DeviceRosterEntry
import city.markdown.core.IdentityQR
import city.markdown.core.Note
import city.markdown.core.NoteDiff
import city.markdown.core.NoteHistoryEntry
import city.markdown.core.NoteVersion
import city.markdown.core.PublicDocument
import city.markdown.core.RelayStatus
import city.markdown.core.SyncEngine
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.launch

fun formatDate(ms: Long): String {
    val f = SimpleDateFormat("MMM d, HH:mm", Locale.US)
    return f.format(Date(ms))
}

fun formatDateWithZone(ms: Long): String {
    val f = SimpleDateFormat("MMM d, HH:mm ZZZ", Locale.US)
    return f.format(Date(ms))
}

/** Reads picked image bytes from a content URI, enforcing the 20 MiB upload limit. Returns
 *  null after reporting a human-readable message through [onError]. */
fun readPickedImageBytes(context: Context, uri: Uri, onError: (String) -> Unit): Pair<ByteArray, String?>? {
    val mime = try { context.contentResolver.getType(uri) } catch (e: Exception) { null }
    return try {
        val stream = context.contentResolver.openInputStream(uri)
        if (stream == null) {
            onError("Couldn't open the selected image.")
            return null
        }
        stream.use { input ->
            val out = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            var total = 0
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                total += read
                if (total > Blossom.MAX_BLOB_BYTES) {
                    onError("The image is larger than the 20 MiB limit.")
                    return null
                }
                out.write(buffer, 0, read)
            }
            if (total == 0) {
                onError("The image file is empty.")
                return null
            }
            out.toByteArray() to mime
        }
    } catch (e: Exception) {
        onError(e.message ?: "Couldn't read the selected image.")
        null
    }
}

/** Build label (app version + short git hash) for a device roster row (Device Roster Record informational metadata). */
fun clientBuildLabel(build: ClientBuildInfo?): String {
    if (build == null) return "no build metadata"
    return "${build.versionName} (${build.versionCode}) +${ClientStateRules.shortCommit(build.gitCommit)}"
}

/** Note Summary Sidecar gate status line derived from the computed Device Roster Record roster/gate result. */
fun clientGateStatusText(gate: ClientGateResult?): String {
    if (gate == null) return "Note summary sharing: checking…"
    if (gate.allowed) return "Note summary sharing: open — all known devices are ready and caught up"
    val detail = ClientStateRules.blockerSummary(gate)
    return if (detail.isEmpty()) "Note summary sharing: blocked" else "Note summary sharing: blocked — $detail"
}

/** Per-device readiness/caught-up/stale/blocked indicator summary. */
fun deviceStatusLabel(entry: DeviceRosterEntry): String {
    if (entry.isAgent) {
        return if (entry.forgotten) "Agent device · Forgotten" else "Agent device"
    }
    val parts = ArrayList<String>()
    parts.add(if (!entry.hasRecord) "No record" else if (entry.ready) "Ready" else "Not ready")
    parts.add(if (entry.caughtUp) "Caught up" else "Behind")
    if (entry.stale) parts.add("Stale")
    if (entry.forgotten) parts.add("Forgotten")
    if (entry.blocked) parts.add("Blocked: " + entry.reasons.joinToString(", "))
    return parts.joinToString(" · ")
}

@Composable
fun DeviceRosterSection(vm: AppViewModel, onForget: (String) -> Unit) {
    val gate = vm.clientGate
    Column(Modifier.fillMaxWidth().testTag("devices-roster")) {
        Text("Devices", fontWeight = FontWeight.Bold, fontSize = 16.sp)
        Spacer(Modifier.height(4.dp))
        Text(
            clientGateStatusText(gate),
            fontSize = 12.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.testTag("mc2-gate-status"),
        )
        if (gate == null) return@Column
        Spacer(Modifier.height(6.dp))
        val humans = gate.devices.filter { !it.isAgent }
        val agents = gate.devices.filter { it.isAgent }
        for (entry in humans) {
            DeviceRosterRow(entry, onForget)
            Spacer(Modifier.height(6.dp))
        }
        if (agents.isNotEmpty()) {
            Text("Agents", fontWeight = FontWeight.SemiBold, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.height(4.dp))
            Column(Modifier.fillMaxWidth().testTag("agents-roster")) {
                for (entry in agents) {
                    DeviceRosterRow(entry, onForget)
                    Spacer(Modifier.height(6.dp))
                }
            }
        }
        for (blocker in gate.blockers) {
            Text(
                "Blocker ${blocker.label}: ${blocker.reasons.joinToString(", ")} · ${blocker.platform ?: "unknown platform"} · " +
                    (if (blocker.versionName != null) "${blocker.versionName} (${blocker.versionCode ?: 0}) +${ClientStateRules.shortCommit(blocker.gitCommit)}" else "no build metadata") +
                    " · " + (blocker.lastSyncedAt?.let { formatDate(it) } ?: "never synced") +
                    " · caps: " + (if (blocker.capabilities.isEmpty()) "none" else blocker.capabilities.joinToString(", ")),
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.testTag("mc2-gate-blocker-${blocker.deviceId}"),
            )
            Spacer(Modifier.height(4.dp))
        }
    }
}

@Composable
private fun DeviceRosterRow(entry: DeviceRosterEntry, onForget: (String) -> Unit) {
    Column(Modifier.fillMaxWidth().testTag("device-row-${entry.deviceId}")) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                entry.label + if (entry.isSelf) " (this device)" else "",
                fontWeight = FontWeight.Bold,
                fontSize = 13.sp,
                fontFamily = FontFamily.Monospace,
                modifier = Modifier.weight(1f),
            )
            if (!entry.isSelf && !entry.forgotten) {
                TextButton(
                    onClick = { onForget(entry.deviceId) },
                    modifier = Modifier.testTag("device-forget-${entry.deviceId}"),
                ) { Text("Forget") }
            }
        }
        Text(
            "${entry.platform ?: "unknown platform"} · ${clientBuildLabel(entry.build)}" +
                (if (entry.isAgent) " · ${entry.deviceId.take(8)}" else ""),
            fontSize = 12.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(
            "Caps: ${if (entry.capabilities.isEmpty()) "none" else entry.capabilities.joinToString(", ")} · Last synced: ${entry.lastSyncedAt?.let { formatDate(it) } ?: "never"}",
            fontSize = 11.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(
            deviceStatusLabel(entry),
            fontSize = 11.sp,
            color = if (entry.blocked) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
fun AppRoot(vm: AppViewModel) {
    val scope = rememberCoroutineScope()
    val eink = LocalEinkMode.current
    // System Back navigates within the app instead of finishing the activity and losing state.
    val einkDialogOpen = eink && (
        vm.showUnsavedDialog ||
            vm.showPublishConfirm ||
            vm.showPublishBlocked ||
            vm.publishingPublicNote ||
            vm.showPublishResult ||
            vm.updateState !is UpdateUiState.None
    )
    BackHandler(enabled = vm.screen != "list" && !einkDialogOpen) { vm.handleSystemBack() }
    if (eink) {
        when {
            vm.showPublishConfirm -> EinkPublishConfirmDialog(vm)
            vm.showPublishBlocked -> EinkPublishBlockedDialog(vm)
            vm.publishingPublicNote || vm.showPublishResult -> EinkPublishResultDialog(vm)
            vm.showUnsavedDialog -> EinkUnsavedDialog(vm)
            vm.updateState !is UpdateUiState.None -> EinkUpdateDialog(vm)
            else -> when (vm.screen) {
                "editor" -> EinkEditorScreen(vm, scope)
                "history" -> EinkHistoryScreen(vm)
                "settings" -> EinkSettingsScreen(vm)
                else -> EinkListScreen(vm, scope)
            }
        }
        return
    }
    when (vm.screen) {
        "editor" -> EditorScreen(vm, scope)
        "history" -> HistoryScreen(vm)
        "settings" -> SettingsScreen(vm)
        else -> ListScreen(vm, scope)
    }
    if (vm.showPublishConfirm) {
        PublishConfirmDialog(vm)
    } else if (vm.showPublishBlocked) {
        PublishBlockedDialog(vm)
    } else if (vm.publishingPublicNote || vm.showPublishResult) {
        PublishResultDialog(vm)
    } else if (vm.showUnsavedDialog) {
        AlertDialog(
            onDismissRequest = { vm.cancelPending() },
            title = { Text("Unsaved changes") },
            text = { Text("Your edits to the open note will be lost if you discard them.") },
            confirmButton = {
                TextButton(onClick = { vm.saveAndPerformPending() }, modifier = Modifier.testTag("unsaved-save")) { Text("Save") }
            },
            dismissButton = {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onClick = { vm.discardAndPerformPending() }, modifier = Modifier.testTag("unsaved-discard")) { Text("Discard", color = MaterialTheme.colorScheme.error) }
                    TextButton(onClick = { vm.cancelPending() }, modifier = Modifier.testTag("unsaved-cancel")) { Text("Cancel") }
                }
            },
        )
    } else if (vm.updateState !is UpdateUiState.None) {
        UpdateDialog(vm)
    }
}

fun apkSizeSuffix(bytes: Long): String {
    if (bytes <= 0) return ""
    return " (%.1f MB)".format(Locale.US, bytes / 1048576.0)
}

@Composable
fun PublishConfirmDialog(vm: AppViewModel) {
    val context = LocalContext.current
    val state = vm.publishState
    val comparison = vm.publishComparison
    val preview = vm.publishImagePreview
    var showDiff by remember { mutableStateOf(false) }
    fun openPublicVersion(url: String) {
        try {
            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
        } catch (e: Exception) {
            vm.statusMessage = "Couldn't open the public version link."
        }
    }
    AlertDialog(
        onDismissRequest = { vm.cancelPublishPublic() },
        modifier = Modifier.testTag("publish-confirm-dialog"),
        title = { Text("Publish note publicly?") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(vm.publishConfirmMessage)
                if (state != null) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "Last published " + formatDate(state.publishedLocallyAt) + " · event " + state.eventId.take(12),
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.testTag("publish-state-line"),
                    )
                    TextButton(
                        onClick = { openPublicVersion(PublicDocument.shareUrl(state.naddr)) },
                        modifier = Modifier.testTag("publish-view-public"),
                    ) { Text("View public version") }
                    if (comparison != null && comparison.changed) {
                        Text(
                            "Unpublished local changes: " + comparison.changes.joinToString(", ") + ".",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.error,
                            modifier = Modifier.testTag("publish-local-changes"),
                        )
                        TextButton(
                            onClick = { showDiff = !showDiff },
                            modifier = Modifier.testTag("publish-diff-toggle"),
                        ) {
                            Text(
                                "Compare with published version (+" + comparison.addedLines + " / -" + comparison.removedLines + ")",
                                fontSize = 11.sp,
                            )
                        }
                        if (showDiff) {
                            Column(Modifier.fillMaxWidth().testTag("publish-diff")) {
                                for (line in comparison.diff.take(300)) {
                                    val prefix = when (line.kind) {
                                        "added" -> "+ "
                                        "removed" -> "- "
                                        else -> "  "
                                    }
                                    Text(
                                        prefix + line.text,
                                        fontSize = 10.sp,
                                        fontFamily = FontFamily.Monospace,
                                        color = when (line.kind) {
                                            "added" -> Color(0xFF1B5E20)
                                            "removed" -> MaterialTheme.colorScheme.error
                                            else -> MaterialTheme.colorScheme.onSurfaceVariant
                                        },
                                        modifier = Modifier.testTag("publish-diff-line"),
                                    )
                                }
                                if (comparison.diff.size > 300) {
                                    Text(
                                        "… " + (comparison.diff.size - 300) + " more line(s)",
                                        fontSize = 10.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                        TextButton(
                            onClick = { vm.loadPublishedVersionIntoEditor() },
                            modifier = Modifier.testTag("publish-load-published"),
                        ) { Text("Load published version into editor") }
                    } else if (comparison != null && !comparison.changed && vm.publishMetaError == null) {
                        Text(
                            "Published version matches this saved note — no local changes.",
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.testTag("publish-local-unchanged"),
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
                Text("Details (optional)", fontWeight = FontWeight.Bold, fontSize = 12.sp)
                OutlinedTextField(
                    value = vm.publishSummary,
                    onValueChange = { vm.updatePublishMetadata(summary = it) },
                    label = { Text("Summary") },
                    placeholder = { Text("Short summary for cards and previews") },
                    modifier = Modifier.fillMaxWidth().testTag("publish-summary"),
                    textStyle = MaterialTheme.typography.bodySmall,
                )
                Spacer(Modifier.height(4.dp))
                OutlinedTextField(
                    value = vm.publishCover,
                    onValueChange = { vm.updatePublishMetadata(cover = it) },
                    label = { Text("Cover image address") },
                    placeholder = { Text("Hash-addressed Blossom image address") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth().testTag("publish-cover"),
                    textStyle = MaterialTheme.typography.bodySmall,
                )
                Spacer(Modifier.height(4.dp))
                OutlinedTextField(
                    value = vm.publishLanguage,
                    onValueChange = { vm.updatePublishMetadata(language = it) },
                    label = { Text("Language") },
                    placeholder = { Text("en") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth().testTag("publish-language"),
                    textStyle = MaterialTheme.typography.bodySmall,
                )
                Text(
                    "Two-letter ISO 639-1 code, e.g. en, de, ja. Leave empty to omit language tags.",
                    fontSize = 10.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                val metaError = vm.publishMetaError
                if (metaError != null) {
                    Text(
                        metaError,
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.testTag("publish-meta-error"),
                    )
                }
                Spacer(Modifier.height(8.dp))
                Text("Images", fontWeight = FontWeight.Bold, fontSize = 12.sp)
                if (preview.blossom.isNotEmpty()) {
                    Text(
                        preview.blossom.size.toString() + " hash-addressed Blossom image(s) detected.",
                        fontSize = 11.sp,
                        modifier = Modifier.testTag("publish-image-count"),
                    )
                    if (preview.servers.isNotEmpty()) {
                        Text("On publish they are mirrored to your Blossom servers:", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Column(Modifier.fillMaxWidth().testTag("publish-image-servers")) {
                            for (server in preview.servers) {
                                Text(
                                    "· " + server,
                                    fontSize = 10.sp,
                                    fontFamily = FontFamily.Monospace,
                                    modifier = Modifier.testTag("publish-image-server"),
                                )
                            }
                        }
                    } else {
                        Text(
                            "No Blossom servers are configured. The document can still publish, but images are not uploaded or mirrored. Add HTTPS servers in Settings → Media servers (Blossom).",
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.error,
                            modifier = Modifier.testTag("publish-image-no-servers"),
                        )
                    }
                    for ((index, ref) in preview.blossom.withIndex()) {
                        val source = ref.sources.firstOrNull() ?: ""
                        Text(
                            ref.hash.take(12) + "… " + source,
                            fontSize = 10.sp,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.testTag("publish-image-ref-" + index),
                        )
                    }
                }
                if (preview.nonBlossom.isNotEmpty()) {
                    Text(
                        preview.nonBlossom.size.toString() + " image reference(s) are not hash-addressed Blossom images. They will not be uploaded, mirrored, or copied to your Blossom servers, and readers show them as inert links.",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.testTag("publish-nonblossom-warning"),
                    )
                }
                if (preview.blossom.isEmpty() && preview.nonBlossom.isEmpty()) {
                    Text(
                        "No images detected in the body or cover field.",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.testTag("publish-image-none"),
                    )
                }
            }
        },
        confirmButton = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(
                    onClick = { vm.cancelPublishPublic() },
                    modifier = Modifier.testTag("publish-cancel"),
                ) { Text("Cancel") }
                TextButton(
                    onClick = { vm.confirmPublishPublic() },
                    enabled = vm.publishCanConfirm,
                    modifier = Modifier.testTag("publish-confirm"),
                ) { Text("Publish") }
            }
        },
        dismissButton = {},
    )
}

@Composable
fun PublishBlockedDialog(vm: AppViewModel) {
    AlertDialog(
        onDismissRequest = { vm.dismissPublishBlocked() },
        modifier = Modifier.testTag("publish-blocked-dialog"),
        title = { Text("Save your changes before publishing.") },
        text = { Text("Save the note first, then publish it publicly.") },
        confirmButton = {
            TextButton(
                onClick = { vm.dismissPublishBlocked() },
                modifier = Modifier.testTag("publish-blocked-ok"),
            ) { Text("OK") }
        },
    )
}

@Composable
fun PublishResultDialog(vm: AppViewModel) {
    val context = LocalContext.current
    val result = vm.publishResult
    val hasFailedRelays = result?.ok == true && !result.unchanged && result.relays.any { !it.ok }
    val hasFailedMedia = result?.ok == true && result.media.any { !it.ok }
    fun copyShareLink(url: String) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText("Share link", url))
        vm.markShareLinkCopied()
    }
    AlertDialog(
        onDismissRequest = { if (!vm.publishingPublicNote) vm.closePublishResult() },
        modifier = Modifier.testTag("publish-result-dialog"),
        title = {
            Text(
                when {
                    vm.publishingPublicNote -> if (vm.publishRetryingFailed) "Retrying failed destinations…" else "Publishing publicly…"
                    result?.ok == true -> if (result.unchanged) "Already published" else "Published publicly"
                    else -> "Couldn't publish"
                }
            )
        },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                if (vm.publishingPublicNote) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        LinearProgressIndicator(modifier = Modifier.width(60.dp))
                        Spacer(Modifier.width(8.dp))
                        Text(vm.publishBusyMessage, modifier = Modifier.testTag("publish-busy"))
                    }
                    val rows = vm.publishProgressRows
                    if (rows.isNotEmpty()) {
                        Spacer(Modifier.height(6.dp))
                        Column(Modifier.fillMaxWidth().testTag("publish-progress-list")) {
                            for (row in rows) {
                                val suffix = when (row.status) {
                                    "pending" -> "…"
                                    "ok" -> " ✓"
                                    else -> " ✗ " + (row.error ?: "failed")
                                }
                                Text(
                                    row.label + suffix,
                                    fontSize = 11.sp,
                                    fontFamily = FontFamily.Monospace,
                                    color = if (row.status == "error") MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface,
                                    modifier = Modifier.testTag("publish-progress-" + row.status),
                                )
                            }
                        }
                    }
                } else if (result != null) {
                    if (result.ok) {
                        if (result.unchanged) {
                            Text(
                                "Already published — no changes.",
                                modifier = Modifier.testTag("publish-unchanged"),
                            )
                        } else {
                            Text(
                                "Published to ${result.okRelayCount} of ${result.relays.size} relay(s).",
                                modifier = Modifier.testTag("publish-result-summary"),
                            )
                        }
                        Spacer(Modifier.height(4.dp))
                        PublishRelayOutcomeList(result.relays)
                        if (result.media.isNotEmpty()) {
                            Spacer(Modifier.height(6.dp))
                            Text(
                                "Media destinations (" + result.media.size + ")",
                                fontSize = 11.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Column(Modifier.fillMaxWidth().testTag("publish-media-list")) {
                                for (outcome in result.media) {
                                    val tag = if (outcome.ok) "publish-media-ok" else "publish-media-fail"
                                    val suffix = if (outcome.ok) " ✓" else " ✗ " + (outcome.error ?: "failed")
                                    Text(
                                        outcome.server + " " + outcome.sha256.take(12) + suffix,
                                        fontSize = 10.sp,
                                        fontFamily = FontFamily.Monospace,
                                        color = if (outcome.ok) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.error,
                                        modifier = Modifier.testTag(tag),
                                    )
                                }
                            }
                        }
                        if (hasFailedRelays || hasFailedMedia) {
                            Spacer(Modifier.height(4.dp))
                            val gapText = when {
                                hasFailedRelays && hasFailedMedia ->
                                    "Some relays missed this document. Retry sends the same signed event only to failed relays and retries failed media destinations."
                                hasFailedRelays ->
                                    "Some relays missed this document. Retry sends the same signed event only to failed relays."
                                else ->
                                    "Some Blossom servers missed these images. Retry mirrors the same images again."
                            }
                            Text(
                                gapText,
                                fontSize = 11.sp,
                                color = MaterialTheme.colorScheme.error,
                                modifier = Modifier.testTag("publish-gap-hint"),
                            )
                        }
                        Spacer(Modifier.height(8.dp))
                        Text("Share link", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text(
                            result.shareUrl,
                            fontSize = 11.sp,
                            fontFamily = FontFamily.Monospace,
                            modifier = Modifier.testTag("publish-share-url"),
                        )
                        TextButton(
                            onClick = { copyShareLink(result.shareUrl) },
                            modifier = Modifier.testTag("publish-copy-link"),
                        ) { Text("Copy link") }
                        Text(
                            "naddr: ${result.naddr}",
                            fontSize = 11.sp,
                            fontFamily = FontFamily.Monospace,
                            modifier = Modifier.testTag("publish-naddr"),
                        )
                        Text(
                            "event ${result.eventId}",
                            fontSize = 11.sp,
                            fontFamily = FontFamily.Monospace,
                            modifier = Modifier.testTag("publish-event-id"),
                        )
                        val retryError = vm.publishRetryError
                        if (retryError != null) {
                            Spacer(Modifier.height(4.dp))
                            Text(
                                retryError,
                                color = MaterialTheme.colorScheme.error,
                                modifier = Modifier.testTag("publish-retry-error"),
                            )
                        }
                    } else {
                        Text(
                            result.message,
                            color = MaterialTheme.colorScheme.error,
                            modifier = Modifier.testTag("publish-error"),
                        )
                        if (result.relays.isNotEmpty()) {
                            Spacer(Modifier.height(4.dp))
                            PublishRelayOutcomeList(result.relays)
                        }
                        if (result.media.isNotEmpty()) {
                            Spacer(Modifier.height(4.dp))
                            Column(Modifier.fillMaxWidth().testTag("publish-media-list")) {
                                for (outcome in result.media) {
                                    val tag = if (outcome.ok) "publish-media-ok" else "publish-media-fail"
                                    val suffix = if (outcome.ok) " ✓" else " ✗ " + (outcome.error ?: "failed")
                                    Text(
                                        outcome.server + " " + outcome.sha256.take(12) + suffix,
                                        fontSize = 10.sp,
                                        fontFamily = FontFamily.Monospace,
                                        color = if (outcome.ok) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.error,
                                        modifier = Modifier.testTag(tag),
                                    )
                                }
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            when {
                vm.publishingPublicNote -> {}
                result?.ok == true -> {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (hasFailedRelays || hasFailedMedia) {
                            TextButton(
                                onClick = { vm.retryFailedPublishRelays() },
                                modifier = Modifier.testTag("publish-retry-failed-button"),
                            ) { Text(if (hasFailedRelays) "Retry failed relays" else "Retry failed media") }
                        }
                        TextButton(
                            onClick = { vm.closePublishResult() },
                            modifier = Modifier.testTag("publish-close"),
                        ) { Text("Close") }
                    }
                }
                else -> {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        TextButton(
                            onClick = { vm.closePublishResult() },
                            modifier = Modifier.testTag("publish-close"),
                        ) { Text("Close") }
                        Button(
                            onClick = { vm.retryPublishPublic() },
                            modifier = Modifier.testTag("publish-retry"),
                        ) { Text("Try again") }
                    }
                }
            }
        },
    )
}

@Composable
fun PublishRelayOutcomeList(outcomes: List<city.markdown.core.PublicDocument.RelayOutcome>) {
    Column(Modifier.fillMaxWidth().testTag("publish-relay-list")) {
        for (outcome in outcomes) {
            Text(
                outcome.relay + if (outcome.ok) " ✓" else " ✗ " + (outcome.error ?: "failed"),
                fontSize = 11.sp,
                fontFamily = FontFamily.Monospace,
                color = if (outcome.ok) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.error,
            )
        }
    }
}

@Composable
fun UpdateDialog(vm: AppViewModel) {
    val state = vm.updateState
    if (state is UpdateUiState.None) return
    val release = when (state) {
        is UpdateUiState.Available -> state.release
        is UpdateUiState.Downloading -> state.release
        is UpdateUiState.NeedsPermission -> state.release
        is UpdateUiState.Failed -> state.release
        UpdateUiState.None -> return
    }
    val dismissible = state !is UpdateUiState.Downloading
    AlertDialog(
        onDismissRequest = { if (dismissible) vm.dismissUpdate() },
        modifier = Modifier.testTag("update-dialog"),
        title = {
            Text(
                when (state) {
                    is UpdateUiState.Available -> "Update available"
                    is UpdateUiState.Downloading -> "Downloading update"
                    is UpdateUiState.NeedsPermission -> "Allow app installs"
                    is UpdateUiState.Failed -> "Update failed"
                    UpdateUiState.None -> ""
                }
            )
        },
        text = {
            Column {
                when (state) {
                    is UpdateUiState.Available -> {
                        Text("Markdown City ${release.tag} is available${apkSizeSuffix(release.apkSizeBytes)}. Download and install the new APK?")
                    }
                    is UpdateUiState.Downloading -> {
                        val pct = state.progressPercent
                        Text(if (pct == null) "Preparing download of ${release.tag}…" else "Downloading ${release.tag}… $pct%")
                        if (pct != null) {
                            Spacer(Modifier.height(12.dp))
                            LinearProgressIndicator(progress = { pct / 100f }, modifier = Modifier.fillMaxWidth())
                        }
                    }
                    is UpdateUiState.NeedsPermission -> {
                        Text("Android needs permission to install updates from Markdown City. Open Settings, enable \"Install unknown apps\" for Markdown City, then return to the app.")
                    }
                    is UpdateUiState.Failed -> {
                        Text("Could not install ${release.tag}: ${state.message}")
                    }
                    UpdateUiState.None -> {}
                }
            }
        },
        confirmButton = {
            when (state) {
                is UpdateUiState.Available -> TextButton(onClick = { vm.downloadUpdate() }, modifier = Modifier.testTag("update-download")) { Text("Download & install") }
                is UpdateUiState.Downloading -> TextButton(onClick = { vm.dismissUpdate() }, modifier = Modifier.testTag("update-cancel")) { Text("Cancel") }
                is UpdateUiState.NeedsPermission -> TextButton(onClick = { vm.openInstallPermissionSettings() }, modifier = Modifier.testTag("update-settings")) { Text("Open settings") }
                is UpdateUiState.Failed -> TextButton(onClick = { vm.downloadUpdate() }, modifier = Modifier.testTag("update-retry")) { Text("Retry") }
                UpdateUiState.None -> {}
            }
        },
        dismissButton = {
            if (state is UpdateUiState.Available || state is UpdateUiState.NeedsPermission || state is UpdateUiState.Failed) {
                TextButton(onClick = { vm.dismissUpdate() }, modifier = Modifier.testTag("update-later")) { Text("Later") }
            }
        },
    )
}

/** Rotating refresh glyph for sync progress on standard surfaces (MC-4). E-ink screens never
 *  use this composable; they show a static "Syncing…" disabled state instead (e-ink rule R16). */
@Composable
fun RotatingSyncIcon(
    syncing: Boolean,
    contentDescription: String?,
    modifier: Modifier = Modifier,
    tint: Color = LocalContentColor.current,
) {
    val rotation = if (syncing) {
        val transition = rememberInfiniteTransition(label = "sync-spin")
        val angle by transition.animateFloat(
            initialValue = 0f,
            targetValue = 360f,
            animationSpec = infiniteRepeatable(tween(durationMillis = 900, easing = LinearEasing)),
            label = "sync-rotation",
        )
        angle
    } else 0f
    Icon(
        Icons.Filled.Refresh,
        contentDescription = contentDescription,
        tint = tint,
        modifier = modifier.graphicsLayer { rotationZ = rotation },
    )
}

@Composable
fun ListScreen(vm: AppViewModel, scope: kotlinx.coroutines.CoroutineScope) {
    var showSyncDetails by remember { mutableStateOf(false) }
    val drawerState = rememberDrawerState(DrawerValue.Closed)
    val listState = rememberLazyListState()
    BackHandler(enabled = drawerState.isOpen) { scope.launch { drawerState.close() } }
    ModalNavigationDrawer(
        drawerState = drawerState,
        drawerContent = {
            ModalDrawerSheet {
                Column(Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 20.dp)) {
                    Text("Markdown City", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                    Spacer(Modifier.height(12.dp))
                    Text(vm.statusMessage, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.testTag("status-label"))
                    Spacer(Modifier.height(2.dp))
                    Text("Last synced: ${vm.lastSyncedText}", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.testTag("last-synced-label"))
                    Text(vm.pendingText, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.testTag("pending-count-label"))
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        TextButton(
                            onClick = {
                                scope.launch { drawerState.close() }
                                showSyncDetails = true
                            },
                            modifier = Modifier.testTag("sync-details-button"),
                        ) {
                            Text("Sync details", fontSize = 12.sp, maxLines = 1)
                        }
                        if (vm.hasSyncFailures) {
                            TextButton(
                                onClick = {
                                    scope.launch { drawerState.close() }
                                    vm.syncNow(scope)
                                },
                                enabled = !vm.syncing,
                                modifier = Modifier.testTag("status-retry-button"),
                            ) {
                                Text("Retry", fontSize = 12.sp, maxLines = 1)
                            }
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    HorizontalDivider()
                    Spacer(Modifier.height(8.dp))
                    NavigationDrawerItem(
                        label = { Text(if (vm.syncing) "Syncing…" else "Sync") },
                        selected = false,
                        icon = {
                            RotatingSyncIcon(
                                syncing = vm.syncing,
                                contentDescription = null,
                            )
                        },
                        onClick = {
                            if (!vm.syncing) {
                                scope.launch { drawerState.close() }
                                vm.syncNow(scope)
                            }
                        },
                        modifier = Modifier.testTag("menu-sync").alpha(if (vm.syncing) 0.5f else 1f),
                    )
                    NavigationDrawerItem(
                        label = { Text("Inbox") },
                        selected = false,
                        icon = { Icon(Icons.Filled.Inbox, contentDescription = null) },
                        onClick = {
                            scope.launch { drawerState.close() }
                            vm.presentQuickInbox()
                        },
                        modifier = Modifier.testTag("menu-inbox"),
                    )
                    NavigationDrawerItem(
                        label = { Text(if (vm.showDeletedNotes) "Notes" else "Deleted notes") },
                        selected = vm.showDeletedNotes,
                        onClick = {
                            vm.showDeletedNotes = !vm.showDeletedNotes
                            vm.refresh()
                            scope.launch { drawerState.close() }
                        },
                        modifier = Modifier.testTag("menu-deleted"),
                    )
                    NavigationDrawerItem(
                        label = { Text("Settings") },
                        selected = false,
                        onClick = {
                            scope.launch { drawerState.close() }
                            vm.screen = "settings"
                        },
                        modifier = Modifier.testTag("menu-settings"),
                    )
                }
            }
        },
    ) {
        LaunchedEffect(vm.searchResetTick, vm.notes) {
            if (vm.notes.isNotEmpty()) {
                listState.scrollToItem(0)
            }
        }
        Scaffold { padding ->
            Column(
                Modifier
                    .fillMaxSize()
                    .padding(padding)
                    .consumeWindowInsets(padding)
                    .imePadding()
            ) {
                Surface(color = MaterialTheme.colorScheme.surface) {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        IconButton(
                            onClick = { scope.launch { drawerState.open() } },
                            modifier = Modifier.testTag("menu-button"),
                        ) {
                            Icon(Icons.Filled.Menu, contentDescription = "Menu")
                        }
                        OutlinedTextField(
                            value = vm.searchText,
                            onValueChange = { vm.searchChanged(it) },
                            modifier = Modifier.weight(1f).testTag("search-field"),
                            placeholder = { Text("Search notes") },
                            singleLine = true,
                            trailingIcon = if (vm.searchText.isNotEmpty()) {
                                {
                                    IconButton(
                                        onClick = { vm.clearSearch() },
                                        modifier = Modifier.testTag("search-clear"),
                                    ) {
                                        Icon(Icons.Filled.Close, contentDescription = "Clear search")
                                    }
                                }
                            } else {
                                null
                            },
                        )
                        IconButton(
                            onClick = { vm.syncNow(scope) },
                            enabled = !vm.syncing,
                            modifier = Modifier.testTag("toolbar-sync").alpha(if (vm.syncing) 0.5f else 1f),
                        ) {
                            RotatingSyncIcon(
                                syncing = vm.syncing,
                                contentDescription = if (vm.syncing) "Syncing" else "Sync",
                            )
                        }
                        IconButton(
                            onClick = { vm.presentQuickInbox() },
                            modifier = Modifier.testTag("inbox-quick-add-button"),
                        ) {
                            Icon(Icons.Filled.Inbox, contentDescription = "Inbox")
                        }
                        FilledIconButton(
                            onClick = { vm.newNote() },
                            modifier = Modifier.testTag("new-note"),
                            colors = IconButtonDefaults.filledIconButtonColors(
                                containerColor = MaterialTheme.colorScheme.primary,
                                contentColor = MaterialTheme.colorScheme.onPrimary,
                            ),
                        ) {
                            Icon(Icons.Filled.Add, contentDescription = "New note")
                        }
                    }
                }
                if (vm.showDeletedNotes) {
                    if (vm.deletedNotes.isEmpty()) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text("No deleted notes", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    } else {
                        LazyColumn(Modifier.fillMaxSize().padding(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            items(vm.deletedNotes, key = { it.noteId }) { summary ->
                                DeletedNoteCard(summary, onClick = { vm.openHistory(summary.noteId) })
                            }
                        }
                    }
                } else if (vm.notes.isEmpty()) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Text(if (vm.searchText.isBlank()) "No notes yet. Tap + to create one." else "No notes match your search.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                } else {
                    LazyColumn(
                        state = listState,
                        modifier = Modifier.fillMaxSize().padding(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        items(vm.notes, key = { it.id }) { note -> NoteCard(note, onClick = { vm.requestOpenNote(note.id) }) }
                    }
                }
            }
        }
    }
    if (showSyncDetails) {
        SyncDetailsDialog(vm, scope) { showSyncDetails = false }
    }
    if (vm.showQuickInbox) {
        QuickInboxDialog(vm)
    }
}

/** Quick-append inbox dialog reachable from the list without opening the inbox note. */
@Composable
private fun QuickInboxDialog(vm: AppViewModel) {
    AlertDialog(
        onDismissRequest = { vm.cancelQuickInbox() },
        modifier = Modifier.testTag("inbox-quick-add-dialog"),
        title = { Text("Add to inbox") },
        text = {
            Column {
                Text(
                    "Appends plain text to your newest inbox note, or creates one if none exists.",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = vm.quickInboxText,
                    onValueChange = { vm.quickInboxText = it },
                    label = { Text("Inbox item") },
                    placeholder = { Text("What needs routing?") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth().testTag("inbox-quick-add-field"),
                )
                if (vm.quickInboxError.isNotEmpty()) {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        vm.quickInboxError,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.testTag("inbox-quick-add-error"),
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = { vm.submitQuickInbox() },
                enabled = vm.quickInboxText.isNotBlank(),
                modifier = Modifier.testTag("inbox-quick-add-confirm"),
            ) { Text("Add") }
        },
        dismissButton = {
            TextButton(
                onClick = { vm.cancelQuickInbox() },
                modifier = Modifier.testTag("inbox-quick-add-cancel"),
            ) { Text("Cancel") }
        },
    )
}

@Composable
fun RelayStatusRow(r: RelayStatus, index: Int) {
    val icon = when {
        !r.reachable -> "✕"
        r.hasFailures -> "⚠"
        else -> "✓"
    }
    val stateLabel = when {
        !r.reachable -> "Unreachable"
        r.hasFailures -> "Partial failure"
        else -> "OK"
    }
    val dark = isSystemInDarkTheme()
    val color = when {
        !r.reachable -> MaterialTheme.colorScheme.error
        r.hasFailures -> if (dark) Color(0xFFFF9230) else Color(0xFFB45309)
        else -> if (dark) Color(0xFF30D158) else Color(0xFF1B7F3A)
    }
    val publishLine = if (r.publishAttempts == 0) "Publish: nothing pending"
        else "Publish: ${r.publishSuccesses}/${r.publishAttempts} acknowledged"
    val fetchLine = when {
        r.fetchOk -> "Fetch: ok (${r.fetchedEvents} event${if (r.fetchedEvents == 1) "" else "s"})"
        r.fetchError != null -> "Fetch: failed — ${r.fetchError}"
        else -> "Fetch: not attempted"
    }
    Row(
        Modifier.fillMaxWidth().padding(vertical = 4.dp).testTag("relay-status-$index"),
        verticalAlignment = Alignment.Top,
    ) {
        Text(icon, color = color, fontWeight = FontWeight.Bold, modifier = Modifier.width(20.dp))
        Column(Modifier.weight(1f)) {
            Text(r.relay, fontFamily = FontFamily.Monospace, fontSize = 12.sp)
            Text("$stateLabel · $publishLine", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            for (err in r.publishErrors) {
                Text("Publish error: $err", fontSize = 11.sp, color = MaterialTheme.colorScheme.error)
            }
            Text(fetchLine, fontSize = 11.sp, color = if (r.fetchOk) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.error)
        }
    }
}

@Composable
fun SyncDetailsDialog(vm: AppViewModel, scope: kotlinx.coroutines.CoroutineScope, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        modifier = Modifier.testTag("sync-details-dialog"),
        title = { Text("Sync details") },
        text = {
            Column(Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState())) {
                Text("Last synced: ${vm.lastSyncedText}", fontSize = 12.sp, modifier = Modifier.testTag("sync-details-last-synced"))
                Text(vm.pendingText, fontSize = 12.sp, modifier = Modifier.testTag("sync-details-pending"))
                Spacer(Modifier.height(6.dp))
                val summary = vm.lastSummary
                if (summary == null) {
                    Text("No sync has run yet. Local notes stay on this device until you sync.", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                } else {
                    Text(vm.summaryBase(summary), fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.height(4.dp))
                    summary.relays.forEachIndexed { idx, r ->
                        RelayStatusRow(r, idx)
                        if (idx != summary.relays.lastIndex) HorizontalDivider()
                    }
                }
            }
        },
        confirmButton = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(
                    onClick = { vm.rescanRelayHistory(scope) },
                    enabled = !vm.syncing,
                    modifier = Modifier.testTag("sync-details-rescan"),
                ) { Text("Rescan") }
                Button(
                    onClick = { vm.syncNow(scope) },
                    enabled = !vm.syncing,
                    modifier = Modifier.testTag("sync-details-retry"),
                ) { Text(if (vm.syncing) "Syncing…" else "Retry") }
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, modifier = Modifier.testTag("sync-details-close")) { Text("Close") }
        },
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun NoteCard(note: Note, onClick: () -> Unit) {
    Card(Modifier.fillMaxWidth().clickable(onClick = onClick)) {
        Column(Modifier.padding(12.dp)) {
            Text(noteDisplayTitle(note), fontWeight = FontWeight.Bold, fontSize = 18.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.testTag("note-title-${note.id}"))
            val snippet = noteBodySnippet(note.body)
            if (snippet.isNotEmpty()) {
                Spacer(Modifier.height(3.dp))
                Text(snippet, maxLines = 2, overflow = TextOverflow.Ellipsis, color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 14.sp)
            }
            Spacer(Modifier.height(4.dp))
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(formatDate(note.updatedAt), fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                if (note.tags.isNotEmpty()) {
                    Spacer(Modifier.width(6.dp))
                    // Tags wrap inside the remaining width and are capped so long/many tags cannot
                    // overflow or inflate the card.
                    FlowRow(
                        modifier = Modifier.weight(1f),
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        for (t in note.tags.take(3)) {
                            Surface(color = MaterialTheme.colorScheme.primaryContainer, shape = RoundedCornerShape(4.dp)) {
                                Text(
                                    "#$t",
                                    fontSize = 11.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.widthIn(max = 110.dp).padding(horizontal = 5.dp, vertical = 1.dp),
                                    color = MaterialTheme.colorScheme.onPrimaryContainer,
                                )
                            }
                        }
                        if (note.tags.size > 3) {
                            Text("+${note.tags.size - 3}", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(vertical = 1.dp))
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun MinimalEditorScreen(vm: AppViewModel) {
    val density = LocalDensity.current
    val focusRequester = remember { FocusRequester() }
    val keyboardController = LocalSoftwareKeyboardController.current
    val bodyRequester = remember { BringIntoViewRequester() }
    var bodyField by remember { mutableStateOf(TextFieldValue(vm.draftBody, TextRange(0))) }
    val imeBottom = WindowInsets.ime.getBottom(density)
    val markerColor = MaterialTheme.colorScheme.onSurfaceVariant
    val checkboxColor = MaterialTheme.colorScheme.primary
    val codeBackground: Color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f)
    val bodyTransformation = remember(markerColor, checkboxColor, codeBackground) {
        MarkdownSourceVisualTransformation(
            markerColor = markerColor,
            checkboxColor = checkboxColor,
            codeBackground = codeBackground,
        )
    }
    LaunchedEffect(vm.editorSession) {
        bodyField = TextFieldValue(vm.draftBody, TextRange(0))
        withFrameNanos {}
        runCatching { focusRequester.requestFocus() }
        keyboardController?.show()
        runCatching { bodyRequester.bringIntoView() }
    }
    LaunchedEffect(vm.draftBody) {
        if (bodyField.text != vm.draftBody) {
            val location = bodyField.selection.start.coerceIn(0, vm.draftBody.length)
            bodyField = bodyField.copy(text = vm.draftBody, selection = TextRange(location))
        }
    }
    LaunchedEffect(imeBottom) {
        if (imeBottom > 0) {
            withFrameNanos {}
            runCatching { bodyRequester.bringIntoView() }
        }
    }
    Scaffold(
        modifier = Modifier.fillMaxSize(),
        containerColor = MaterialTheme.colorScheme.surface,
    ) { padding ->
        BasicTextField(
            value = bodyField,
            onValueChange = {
                bodyField = it
                vm.draftBody = it.text
            },
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .consumeWindowInsets(padding)
                .imePadding()
                .focusRequester(focusRequester)
                .bringIntoViewRequester(bodyRequester)
                .testTag("body-field"),
            textStyle = MaterialTheme.typography.bodyMedium.copy(
                fontFamily = FontFamily.Monospace,
                fontSize = 14.sp,
                lineHeight = 20.sp,
                color = MaterialTheme.colorScheme.onSurface,
            ),
            visualTransformation = bodyTransformation,
            cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
            decorationBox = { innerTextField ->
                Box(Modifier.fillMaxSize().padding(horizontal = 12.dp, vertical = 8.dp)) {
                    innerTextField()
                }
            },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class, ExperimentalFoundationApi::class)
@Composable
fun EditorScreen(vm: AppViewModel, scope: kotlinx.coroutines.CoroutineScope) {
    if (!vm.readingMode) {
        MinimalEditorScreen(vm)
        return
    }
    var confirmDelete by remember { mutableStateOf(false) }
    val context = LocalContext.current
    var bodyField by remember { mutableStateOf(TextFieldValue(vm.draftBody, TextRange(vm.draftBody.length))) }
    var pickCursor by remember { mutableStateOf<Int?>(null) }
    val density = LocalDensity.current
    val tagsRequester = remember { BringIntoViewRequester() }
    val bodyRequester = remember { BringIntoViewRequester() }
    var focusedField by remember { mutableStateOf<String?>(null) }
    // Read the IME inset so the focused field is brought into view again after the keyboard opens.
    val imeBottom = WindowInsets.ime.getBottom(density)
    LaunchedEffect(focusedField, imeBottom) {
        val field = focusedField ?: return@LaunchedEffect
        withFrameNanos { }
        val requester = if (field == "tags") tagsRequester else bodyRequester
        runCatching { requester.bringIntoView() }
    }
    val einkMode = LocalEinkMode.current
    val markerColor = if (einkMode) Color.Black else MaterialTheme.colorScheme.onSurfaceVariant
    val checkboxColor = if (einkMode) Color.Black else MaterialTheme.colorScheme.primary
    val codeBackground: Color? = if (einkMode) null else MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f)
    val bodyTransformation = remember(einkMode, markerColor, checkboxColor, codeBackground) {
        MarkdownSourceVisualTransformation(
            markerColor = markerColor,
            checkboxColor = checkboxColor,
            codeBackground = codeBackground,
        )
    }
    LaunchedEffect(vm.selectedId) {
        bodyField = TextFieldValue(vm.draftBody, TextRange(vm.draftBody.length))
    }
    LaunchedEffect(vm.draftBody) {
        if (bodyField.text != vm.draftBody) {
            bodyField = TextFieldValue(vm.draftBody, TextRange(vm.draftBody.length))
        }
    }
    val imagePicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) {
            val picked = readPickedImageBytes(context, uri) { message -> vm.statusMessage = message }
            if (picked != null) vm.uploadImageForEditor(picked.first, picked.second, pickCursor)
        }
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(if (vm.readingMode) "Reading" else "Edit note", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.surface,
                    titleContentColor = MaterialTheme.colorScheme.onSurface,
                    actionIconContentColor = MaterialTheme.colorScheme.onSurface,
                ),
                navigationIcon = {
                    TextButton(onClick = { vm.requestBackToList() }) { Text("Back", color = MaterialTheme.colorScheme.onSurface, maxLines = 1) }
                },
                actions = {
                    TextButton(onClick = { vm.readingMode = !vm.readingMode }) {
                        Text(if (vm.readingMode) "Edit" else "Reading", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                    }
                    TextButton(
                        onClick = { if (vm.isDirty) vm.saveDraft() },
                        enabled = vm.isDirty && vm.selectedId != null,
                        modifier = Modifier.testTag("save-button"),
                    ) {
                        Text(
                            vm.saveButtonTitle,
                            color = if (vm.isDirty) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                        )
                    }
                    TextButton(
                        onClick = { vm.syncNow(scope) },
                        enabled = !vm.syncing,
                        modifier = Modifier.testTag("editor-sync"),
                    ) {
                        if (vm.syncing) {
                            RotatingSyncIcon(
                                syncing = true,
                                contentDescription = null,
                                modifier = Modifier.width(16.dp).height(16.dp),
                                tint = MaterialTheme.colorScheme.onSurface,
                            )
                            Spacer(Modifier.width(4.dp))
                            Text("Syncing…", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                        } else {
                            Text("Sync", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                        }
                    }
                    TextButton(onClick = { confirmDelete = true }) {
                        Text("Delete", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                    }
                }
            )
        }
    ) { padding ->
        Column(
            Modifier
                .fillMaxSize()
                .padding(padding)
                .consumeWindowInsets(padding)
                .imePadding()
                .padding(12.dp)
        ) {
            if (vm.readingMode) {
                Surface(
                    modifier = Modifier.fillMaxWidth().weight(1f).testTag("markdown-reading"),
                    color = MaterialTheme.colorScheme.surface,
                    shape = RoundedCornerShape(6.dp),
                    tonalElevation = 2.dp,
                ) {
                    if (vm.draftBody.isBlank()) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Text("Nothing to read", color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    } else {
                        MarkdownView(vm.draftBody, Modifier.fillMaxSize())
                    }
                }
                val meta = vm.selectedMeta
                if (meta != null) {
                    Spacer(Modifier.height(8.dp))
                    Surface(
                        modifier = Modifier.fillMaxWidth().testTag("ai-meta-card"),
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        shape = RoundedCornerShape(6.dp),
                    ) {
                        Column(Modifier.padding(10.dp)) {
                            Text("AI summary", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text(meta.summary, fontSize = 13.sp, modifier = Modifier.fillMaxWidth().testTag("ai-summary"))
                            if (meta.keywords.isNotEmpty()) {
                                Spacer(Modifier.height(4.dp))
                                Text("AI keywords", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                FlowRow(
                                    modifier = Modifier.fillMaxWidth().testTag("ai-keywords"),
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                    verticalArrangement = Arrangement.spacedBy(3.dp),
                                ) {
                                    for (k in meta.keywords) {
                                        Surface(color = MaterialTheme.colorScheme.tertiaryContainer, shape = RoundedCornerShape(4.dp)) {
                                            Text(k, fontSize = 12.sp, maxLines = 1, modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp))
                                        }
                                    }
                                }
                            }
                            Spacer(Modifier.height(4.dp))
                            Text("Machine-generated by ${meta.model}", fontSize = 10.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.testTag("ai-meta-model"))
                        }
                    }
                }
            } else {
                OutlinedTextField(
                    value = vm.draftTags,
                    onValueChange = { vm.draftTags = it },
                    label = { Text("Tags (comma separated)") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .bringIntoViewRequester(tagsRequester)
                        .onFocusChanged {
                            if (it.isFocused) focusedField = "tags"
                            else if (focusedField == "tags") focusedField = null
                        }
                        .testTag("tags-field"),
                )
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = bodyField,
                    onValueChange = {
                        bodyField = it
                        vm.draftBody = it.text
                    },
                    label = { Text("Markdown body") },
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f)
                        .bringIntoViewRequester(bodyRequester)
                        .onFocusChanged {
                            if (it.isFocused) focusedField = "body"
                            else if (focusedField == "body") focusedField = null
                        }
                        .testTag("body-field"),
                    textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace, fontSize = 14.sp),
                    visualTransformation = bodyTransformation,
                )
                if (vm.effectiveMediaServers.isEmpty()) {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        "Add a Blossom server in Settings → Media servers (Blossom) to upload images.",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.testTag("editor-image-guidance"),
                    )
                }
            }
            Spacer(Modifier.height(6.dp))
            val saveLabel = vm.saveStateLabel
            if (vm.selectedId != null && saveLabel.isNotEmpty()) {
                val dirty = vm.isDirty
                Surface(
                    color = if (dirty) MaterialTheme.colorScheme.errorContainer else MaterialTheme.colorScheme.secondaryContainer,
                    shape = RoundedCornerShape(4.dp),
                ) {
                    Text(
                        saveLabel,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (dirty) MaterialTheme.colorScheme.onErrorContainer else MaterialTheme.colorScheme.onSecondaryContainer,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp).testTag("save-state-label"),
                    )
                }
                Spacer(Modifier.height(4.dp))
            }
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    vm.statusMessage,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).testTag("editor-status"),
                )
                val n = vm.selectedId?.let { vm.engine.store.getNote(it) }
                if (n != null) {
                    Text(
                        "Updated ${formatDate(n.updatedAt)}",
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        softWrap = false,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                TextButton(
                    onClick = {
                        if (!vm.readingMode) {
                            pickCursor = bodyField.selection.start
                            imagePicker.launch("image/*")
                        }
                    },
                    enabled = !vm.readingMode && vm.selectedId != null && !vm.uploadingImage && vm.effectiveMediaServers.isNotEmpty(),
                    modifier = Modifier.testTag("editor-image-upload"),
                ) {
                    Text(if (vm.uploadingImage) "Uploading…" else "Image", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                }
                TextButton(
                    onClick = { vm.requestPublishPublic() },
                    enabled = vm.selectedId != null && !vm.publishingPublicNote,
                    modifier = Modifier.testTag("editor-publish"),
                ) {
                    Text("Publish", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                }
                TextButton(
                    onClick = { vm.openHistory() },
                    enabled = vm.selectedId != null,
                    modifier = Modifier.testTag("editor-history"),
                ) {
                    Text("History", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                }
            }
        }
    }
    if (confirmDelete) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text("Delete this note?") },
            text = { Text("A tombstone will be synced to other devices.") },
            confirmButton = {
                TextButton(onClick = { confirmDelete = false; vm.deleteSelected() }) { Text("Delete", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Cancel") } },
        )
    }
}

fun historyDeviceLabel(device: String, currentDevice: String): String =
    if (device == currentDevice) "This device" else device.take(8)

/** Compact Deleted notes list row; tapping opens that note's full history (resurrectable). */
@Composable
private fun DeletedNoteCard(summary: DeletedNoteSummary, onClick: () -> Unit) {
    Card(
        Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .testTag("deleted-note-${summary.noteId}")
    ) {
        Column(Modifier.padding(12.dp)) {
            Text(
                versionDisplayTitle(summary.body, summary.title),
                fontWeight = FontWeight.Bold,
                fontSize = 16.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val snippet = noteBodySnippet(summary.body)
            if (snippet.isNotEmpty()) {
                Spacer(Modifier.height(2.dp))
                Text(
                    snippet,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    fontSize = 13.sp,
                )
            }
            Spacer(Modifier.height(4.dp))
            Text(
                "Deleted ${formatDate(summary.deletedAt)}" +
                    if (summary.tags.isNotEmpty()) " · " + summary.tags.take(3).joinToString(" ") { "#$it" } else "",
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

private fun historyActionLabel(entry: NoteHistoryEntry): String = when (entry.action) {
    "created" -> "Created"
    "deleted" -> "Deleted"
    else -> "Edited"
}

private fun historyEntryTitle(entry: NoteHistoryEntry): String =
    if (entry.opKind == "delete") "Deleted note" else versionDisplayTitle(entry.body, entry.title)

private fun historyActorBuild(actor: DeviceActor): String? =
    if (actor.deviceType == "agent") actor.build?.let { clientBuildLabel(it) } else null

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HistoryScreen(vm: AppViewModel) {
    val preview = vm.historyPreviewEntry
    var showDiff by remember(preview?.opId) { mutableStateOf(false) }
    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        if (preview != null) "Version ${formatDate(preview.timestamp)}" else "History",
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.surface,
                    titleContentColor = MaterialTheme.colorScheme.onSurface,
                ),
                navigationIcon = {
                    TextButton(
                        onClick = { if (preview != null) vm.closeHistoryPreview() else vm.closeHistory() },
                        modifier = Modifier.testTag("history-back"),
                    ) {
                        Text("Back", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                    }
                },
                actions = {
                    if (preview != null) {
                        TextButton(
                            onClick = { showDiff = !showDiff },
                            modifier = Modifier.testTag("history-diff-toggle"),
                        ) {
                            Text(if (showDiff) "Preview" else "Diff", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                        }
                    }
                }
            )
        }
    ) { padding ->
        if (preview == null) {
            if (vm.historyEntries.isEmpty()) {
                Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
                    Text("No saved versions for this note.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            } else {
                LazyColumn(
                    Modifier.fillMaxSize().padding(padding).padding(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items(vm.historyEntries, key = { it.opId }) { entry ->
                        HistoryCard(
                            entry = entry,
                            actor = vm.historyActor(entry),
                            onClick = { vm.previewHistoryEntry(entry.opId) },
                        )
                    }
                }
            }
        } else {
            val actor = vm.historyActor(preview)
            val isCurrent = preview.isCurrent
            Column(Modifier.fillMaxSize().padding(padding).padding(12.dp)) {
                Surface(
                    modifier = Modifier.fillMaxWidth().weight(1f).testTag("history-preview-body"),
                    color = MaterialTheme.colorScheme.surface,
                    shape = RoundedCornerShape(6.dp),
                    tonalElevation = 2.dp,
                ) {
                    if (showDiff) {
                        HistoryDiffContent(vm.historyDiff(preview))
                    } else if (preview.opKind == "delete") {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text("This version deleted the note.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    } else if (preview.body.isBlank()) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text("Nothing to read", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    } else {
                        MarkdownView(preview.body, Modifier.fillMaxSize())
                    }
                }
                Spacer(Modifier.height(8.dp))
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            "${historyEntryTitle(preview)} · ${formatDateWithZone(preview.timestamp)} · ${actor.deviceLabel}",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                        historyActorBuild(actor)?.let { build ->
                            Text(
                                "Agent build: $build",
                                fontSize = 11.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        if (preview.opKind == "put" && preview.tags.isNotEmpty()) {
                            Text(
                                preview.tags.joinToString(" ") { "#$it" },
                                fontSize = 11.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    if (preview.opKind == "put") {
                        val canRestore = vm.historyNoteDeleted || !isCurrent
                        Button(
                            onClick = { vm.restoreHistoryEntry(preview.opId) },
                            enabled = canRestore,
                            modifier = Modifier.testTag("history-restore"),
                        ) {
                            Text(
                                when {
                                    vm.historyNoteDeleted -> "Resurrect this version"
                                    isCurrent -> "Current version"
                                    else -> "Restore this version"
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HistoryDiffContent(diff: NoteDiff) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (diff.titleBefore != diff.titleAfter) {
            Text("Title", fontWeight = FontWeight.SemiBold, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text("Before: " + diff.titleBefore.ifEmpty { "(empty)" }, fontSize = 12.sp)
            Text("After: " + diff.titleAfter.ifEmpty { "(empty)" }, fontSize = 12.sp)
        }
        if (diff.tagsBefore != diff.tagsAfter) {
            Text("Tags", fontWeight = FontWeight.SemiBold, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text("Before: " + if (diff.tagsBefore.isEmpty()) "(none)" else diff.tagsBefore.joinToString(", "), fontSize = 12.sp)
            Text("After: " + if (diff.tagsAfter.isEmpty()) "(none)" else diff.tagsAfter.joinToString(", "), fontSize = 12.sp)
        }
        Text("Body", fontWeight = FontWeight.SemiBold, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (diff.body.unified.isEmpty()) {
            Text("No body changes", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else {
            Text(diff.body.unified, fontFamily = FontFamily.Monospace, fontSize = 12.sp)
            if (diff.body.truncated) {
                Text("Diff truncated at 64 KiB", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text(
                "+${diff.body.addedLines} added · -${diff.body.removedLines} removed",
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun HistoryCard(entry: NoteHistoryEntry, actor: DeviceActor, onClick: () -> Unit) {
    Card(
        Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .testTag("history-version-${entry.opId}")
    ) {
        Column(Modifier.padding(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    historyEntryTitle(entry),
                    fontWeight = FontWeight.Bold,
                    fontSize = 18.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Surface(color = MaterialTheme.colorScheme.secondaryContainer, shape = RoundedCornerShape(4.dp)) {
                    Text(
                        historyActionLabel(entry),
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSecondaryContainer,
                        modifier = Modifier.padding(horizontal = 5.dp, vertical = 1.dp),
                    )
                }
                if (entry.isCurrent) {
                    Surface(color = MaterialTheme.colorScheme.primaryContainer, shape = RoundedCornerShape(4.dp)) {
                        Text(
                            "Current",
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onPrimaryContainer,
                            modifier = Modifier.padding(horizontal = 5.dp, vertical = 1.dp),
                        )
                    }
                }
            }
            val snippet = if (entry.opKind == "delete") "" else noteBodySnippet(entry.body)
            if (snippet.isNotEmpty()) {
                Spacer(Modifier.height(3.dp))
                Text(
                    snippet,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    fontSize = 14.sp,
                )
            }
            Spacer(Modifier.height(4.dp))
            Text(
                actor.deviceLabel,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.testTag("history-actor-${entry.opId}"),
            )
            Spacer(Modifier.height(2.dp))
            Text(
                buildString {
                    append(formatDate(entry.timestamp))
                    if (entry.superseded) append(" · Superseded")
                    historyActorBuild(actor)?.let { append(" · "); append(it) }
                    if (entry.opKind == "put") {
                        entry.tags.take(3).forEach { append("  #"); append(it) }
                        if (entry.tags.size > 3) append("  +${entry.tags.size - 3}")
                    }
                },
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
fun MediaServersSection(vm: AppViewModel) {
    var draft by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var servers by remember { mutableStateOf(vm.mediaServers) }
    val allowLoopback = vm.engine.allowLoopbackBlossom
    LaunchedEffect(vm.mediaServers.joinToString("\n")) {
        servers = vm.mediaServers
    }
    fun addServer() {
        error = null
        val normalized = Blossom.normalizeServerURL(draft, Blossom.UrlOptions(allowLoopback))
        if (normalized == null) {
            error = "Enter an HTTPS Blossom server origin with no path, query, credentials, or fragment."
            return
        }
        if (servers.contains(normalized)) {
            error = "That Blossom server is already in the list."
            return
        }
        if (servers.size >= Blossom.MAX_SERVERS) {
            error = "At most " + Blossom.MAX_SERVERS + " Blossom servers are supported."
            return
        }
        servers = servers + normalized
        draft = ""
    }
    fun moveServer(index: Int, delta: Int) {
        val target = index + delta
        if (target < 0 || target >= servers.size) return
        val copy = servers.toMutableList()
        val item = copy.removeAt(index)
        copy.add(target, item)
        servers = copy
        error = null
    }
    Column(Modifier.fillMaxWidth().testTag("media-servers-section")) {
        Text("Media servers (Blossom)", fontWeight = FontWeight.Bold, fontSize = 16.sp)
        Text(
            "Ordered HTTPS Blossom servers used for image upload and mirroring. Markdown City has no default server: upload and mirroring stay disabled until you add one. The list is shared as a NIP-B7 kind 10063 event on the next Sync.",
            fontSize = 11.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(6.dp))
        if (servers.isEmpty()) {
            Text(
                "No Blossom servers configured.",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.testTag("media-servers-empty"),
            )
        } else {
            for ((index, server) in servers.withIndex()) {
                Row(
                    Modifier.fillMaxWidth().testTag("media-server-row-" + index),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        server,
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(
                        onClick = { moveServer(index, -1) },
                        enabled = index > 0,
                        modifier = Modifier.testTag("media-server-up-" + index),
                    ) { Text("↑") }
                    TextButton(
                        onClick = { moveServer(index, 1) },
                        enabled = index < servers.size - 1,
                        modifier = Modifier.testTag("media-server-down-" + index),
                    ) { Text("↓") }
                    TextButton(
                        onClick = {
                            servers = servers.filterIndexed { i, _ -> i != index }
                            error = null
                        },
                        modifier = Modifier.testTag("media-server-remove-" + index),
                    ) { Text("Remove", color = MaterialTheme.colorScheme.error) }
                }
            }
        }
        Spacer(Modifier.height(6.dp))
        OutlinedTextField(
            value = draft,
            onValueChange = { draft = it },
            label = { Text("Add Blossom server") },
            placeholder = { Text("Secure HTTPS origin of your Blossom server") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth().testTag("media-server-url"),
            textStyle = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
        )
        Spacer(Modifier.height(4.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Button(
                onClick = { addServer() },
                enabled = draft.isNotBlank(),
                modifier = Modifier.testTag("media-server-add"),
            ) { Text("Add server") }
            Button(
                onClick = {
                    if (vm.saveMediaServers(servers)) error = null else error = vm.statusMessage
                },
                modifier = Modifier.testTag("media-server-save"),
            ) { Text("Save media servers") }
        }
        val err = error
        if (err != null) {
            Spacer(Modifier.height(4.dp))
            Text(
                err,
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.testTag("media-settings-error"),
            )
        }
        Spacer(Modifier.height(4.dp))
        Text(
            vm.mediaSyncStatusText,
            fontSize = 11.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.testTag("media-sync-status"),
        )
        Text(
            "Suggested public servers are documented in docs/PUBLIC_DOCUMENTS_IMPROVEMENTS.md. Server policies and limits vary; every upload or mirror still checks the server response and reports failures as retryable gaps.",
            fontSize = 10.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** Local editing/sync preferences (MC-2/MC-6): default Edit mode and close-triggered foreground sync. */
@Composable
private fun EditingSyncSectionStandard(vm: AppViewModel) {
    Column(Modifier.fillMaxWidth().testTag("editing-sync-settings")) {
        Text("Editing & sync", fontWeight = FontWeight.Bold, fontSize = 16.sp)
        Spacer(Modifier.height(6.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("Open notes in Edit mode", fontSize = 14.sp)
                Text(
                    "New and existing notes open in Edit mode by default. Reading-first users can turn this off to open notes in Reading mode first; the Edit/Reading picker still works either way.",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Spacer(Modifier.width(8.dp))
            Switch(
                checked = vm.openNotesInEditMode,
                onCheckedChange = { vm.setOpenNotesInEditMode(it) },
                modifier = Modifier.testTag("open-notes-in-edit-toggle"),
            )
        }
        Spacer(Modifier.height(8.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("Sync when closing edited note", fontSize = 14.sp)
                Text(
                    "Runs a foreground sync when you leave a note you changed in this session (save or new note). There is no background timer; unedited notes and discarded edits do not trigger sync. Turn off for manual-only sync.",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Spacer(Modifier.width(8.dp))
            Switch(
                checked = vm.autoSyncOnClose,
                onCheckedChange = { vm.setAutoSyncOnClose(it) },
                modifier = Modifier.testTag("auto-sync-on-close-toggle"),
            )
        }
        Spacer(Modifier.height(4.dp))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(vm: AppViewModel) {
    var importText by remember { mutableStateOf("") }
    var pendingImport by remember { mutableStateOf<String?>(null) }
    var pendingImportIsQR by remember { mutableStateOf(false) }
    var showQR by remember { mutableStateOf(false) }
    var scanningQR by remember { mutableStateOf(false) }
    var pendingQR by remember { mutableStateOf<String?>(null) }
    var pendingForget by remember { mutableStateOf<String?>(null) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    fun copyText(label: String, value: String) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText(label, value))
        vm.statusMessage = "$label copied to clipboard"
    }
    fun importQRPayload(payload: String) {
        if (vm.importIdentityFromQR(payload)) {
            vm.syncNow(scope)
        }
    }
    fun handleScanned(payload: String) {
        try {
            IdentityQR.parse(payload)
        } catch (e: Exception) {
            vm.statusMessage = "Import failed: ${e.message}"
            return
        }
        val warning = vm.importWarningMessage()
        if (warning != null) pendingQR = payload else importQRPayload(payload)
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Settings", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.surface,
                    titleContentColor = MaterialTheme.colorScheme.onSurface,
                ),
                navigationIcon = {
                    TextButton(onClick = { vm.screen = "list"; vm.refresh() }) {
                        Text("Back", color = MaterialTheme.colorScheme.onSurface, maxLines = 1)
                    }
                }
            )
        }
    ) { padding ->
        Column(
            Modifier
                .fillMaxSize()
                .padding(padding)
                .consumeWindowInsets(padding)
                .imePadding()
        ) {
            // Action feedback stays pinned above the scrollable settings so it is always visible.
            Surface(color = MaterialTheme.colorScheme.surfaceVariant, modifier = Modifier.fillMaxWidth()) {
                Text(
                    vm.statusMessage,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp).testTag("settings-status"),
                )
            }
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(12.dp)) {
                DisplayModeSectionStandard(vm)
                Spacer(Modifier.height(12.dp))
                HorizontalDivider()
                Spacer(Modifier.height(12.dp))
                EditingSyncSectionStandard(vm)
                HorizontalDivider()
                Spacer(Modifier.height(12.dp))
                Text("Sync Identity (shared between devices)", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                Spacer(Modifier.height(6.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Public key (npub):", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.weight(1f))
                    TextButton(onClick = { copyText("npub", vm.engine.npub) }, modifier = Modifier.testTag("copy-npub")) { Text("Copy") }
                }
                Text(vm.engine.npub, fontFamily = FontFamily.Monospace, fontSize = 12.sp, modifier = Modifier.testTag("npub-text"))
                Text(vm.engine.identityPubHex, fontFamily = FontFamily.Monospace, fontSize = 10.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.height(8.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Secret key (nsec):", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.width(8.dp))
                    OutlinedButton(onClick = { vm.showNsec = !vm.showNsec }) { Text(if (vm.showNsec) "Hide" else "Reveal") }
                    Spacer(Modifier.width(4.dp))
                    OutlinedButton(onClick = { copyText("nsec", vm.identityNsec) }, modifier = Modifier.testTag("copy-nsec")) { Text("Copy") }
                }
                Spacer(Modifier.height(8.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = { showQR = true }, modifier = Modifier.testTag("show-qr-button")) { Text("Show pairing QR") }
                    OutlinedButton(onClick = { scanningQR = true }, modifier = Modifier.testTag("scan-qr-button")) { Text("Scan pairing QR") }
                }
                if (vm.showNsec) {
                    Text(vm.identityNsec, fontFamily = FontFamily.Monospace, fontSize = 12.sp, modifier = Modifier.testTag("nsec-text"))
                }
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = importText,
                    onValueChange = { importText = it },
                    label = { Text("Import nsec1…, 64-char hex key, or pairing link") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth().testTag("import-nsec-field"),
                )
                Spacer(Modifier.height(4.dp))
                Button(
                    onClick = {
                        val trimmed = importText.trim()
                        if (IdentityQR.looksLikePairingPayload(trimmed)) {
                            if (vm.importWarningMessage() != null) {
                                pendingImportIsQR = true
                                pendingImport = trimmed
                            } else if (vm.importIdentityFromQR(trimmed)) {
                                importText = ""
                                vm.syncNow(scope)
                            }
                        } else {
                            // Validate the key first so invalid input shows the existing inline error without a warning.
                            val valid = try { SyncEngine.parseIdentity(trimmed); true } catch (e: Exception) { false }
                            if (!valid) {
                                vm.importIdentity(trimmed)
                            } else {
                                val warning = vm.importWarningMessage()
                                if (warning != null) pendingImport = trimmed
                                else if (vm.importIdentity(trimmed)) importText = ""
                            }
                        }
                    },
                    modifier = Modifier.testTag("import-nsec-button"),
                ) { Text("Import identity") }
                Spacer(Modifier.height(16.dp))
                HorizontalDivider()
                Spacer(Modifier.height(12.dp))
                Text("Relays (one ws:// or wss:// URL per line; optional read/write role)", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                Text("A plain URL is both inbox and outbox. Append read or write to set NIP-65 roles; the list is shared across devices.", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.height(6.dp))
                OutlinedTextField(
                    value = vm.relaysText,
                    onValueChange = { vm.relaysText = it },
                    modifier = Modifier.fillMaxWidth().height(140.dp).testTag("relays-field"),
                    textStyle = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                )
                Spacer(Modifier.height(6.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { vm.saveRelays() }) { Text("Save relays") }
                    OutlinedButton(onClick = { vm.resetRelays() }) { Text("Reset defaults") }
                }
                Spacer(Modifier.height(16.dp))
                HorizontalDivider()
                Spacer(Modifier.height(12.dp))
                MediaServersSection(vm)
                Spacer(Modifier.height(16.dp))
                HorizontalDivider()
                Spacer(Modifier.height(12.dp))
                Text("AI summaries & metadata", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                Spacer(Modifier.height(6.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("Share AI summaries across devices", fontSize = 14.sp)
                        Text(
                            "Off by default. Enabling publishes encrypted AI summaries and keywords (Note Summary Sidecars) for notes you generate them for. It requires a fresh successful sync and every known device ready for Note Summary Sidecars and caught up to the account frontier; blocked devices are listed below.",
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Spacer(Modifier.width(8.dp))
                    Switch(
                        checked = vm.metaSharingEnabled,
                        onCheckedChange = { vm.setMetaSharing(it) },
                        modifier = Modifier.testTag("meta-sharing-toggle"),
                    )
                }
                Spacer(Modifier.height(12.dp))
                HorizontalDivider()
                Spacer(Modifier.height(12.dp))
                DeviceRosterSection(vm) { pendingForget = it }
                Spacer(Modifier.height(12.dp))
                Text("Device id: ${vm.engine.deviceId}", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.height(12.dp))
            }
        }
    }
    val pending = pendingImport
    if (pending != null) {
        AlertDialog(
            onDismissRequest = {
                pendingImport = null
                pendingImportIsQR = false
                vm.statusMessage = "Identity import cancelled; current identity unchanged."
            },
            title = { Text("Import new identity?") },
            text = { Text(vm.importWarningMessage() ?: "") },
            confirmButton = {
                TextButton(
                    onClick = {
                        val isQR = pendingImportIsQR
                        pendingImport = null
                        pendingImportIsQR = false
                        if (isQR) importQRPayload(pending)
                        else if (vm.importIdentity(pending)) importText = ""
                    },
                    modifier = Modifier.testTag("import-confirm"),
                ) { Text("Import anyway", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(
                    onClick = {
                        pendingImport = null
                        pendingImportIsQR = false
                        vm.statusMessage = "Identity import cancelled; current identity unchanged."
                    },
                    modifier = Modifier.testTag("import-cancel"),
                ) { Text("Cancel") }
            },
        )
    }
    if (showQR) {
        QRCodeDialog(payload = vm.identityQRPayload(), onDismiss = { showQR = false })
    }
    if (scanningQR) {
        QRScannerDialog(
            onDismiss = { scanningQR = false },
            onScanned = { code ->
                scanningQR = false
                handleScanned(code)
            },
        )
    }
    val pendingQRValue = pendingQR
    if (pendingQRValue != null) {
        AlertDialog(
            onDismissRequest = {
                pendingQR = null
                vm.statusMessage = "Identity import cancelled; current identity unchanged."
            },
            title = { Text("Import new identity?") },
            text = { Text(vm.importWarningMessage() ?: "") },
            confirmButton = {
                TextButton(
                    onClick = {
                        pendingQR = null
                        importQRPayload(pendingQRValue)
                    },
                    modifier = Modifier.testTag("qr-import-confirm"),
                ) { Text("Import anyway", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(
                    onClick = {
                        pendingQR = null
                        vm.statusMessage = "Identity import cancelled; current identity unchanged."
                    },
                    modifier = Modifier.testTag("qr-import-cancel"),
                ) { Text("Cancel") }
            },
        )
    }
    val pendingForgetId = pendingForget
    if (pendingForgetId != null) {
        AlertDialog(
            onDismissRequest = { pendingForget = null },
            title = { Text("Forget device?") },
            text = { Text("Forget this device locally? Its record stays on relays and notes are not deleted; it is excluded from note summary sharing on this device.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        pendingForget = null
                        vm.forgetDevice(pendingForgetId)
                    },
                    modifier = Modifier.testTag("device-forget-confirm"),
                ) { Text("Forget", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(
                    onClick = { pendingForget = null },
                    modifier = Modifier.testTag("device-forget-cancel"),
                ) { Text("Cancel") }
            },
        )
    }
}
