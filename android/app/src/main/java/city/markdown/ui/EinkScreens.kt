package city.markdown.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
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
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import city.markdown.core.Blossom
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
import kotlinx.coroutines.CoroutineScope

/** E-ink entry point for the note list. Menu and sync details are static full-screen panels
 *  instead of an animated navigation drawer. */
@Composable
fun EinkListScreen(vm: AppViewModel, scope: CoroutineScope) {
    var menuOpen by remember { mutableStateOf(false) }
    var showSyncDetails by remember { mutableStateOf(false) }
    if (vm.showQuickInbox) {
        EinkQuickInboxDialog(vm)
        return
    }
    if (showSyncDetails) {
        EinkSyncDetailsScreen(vm, scope, onBack = { showSyncDetails = false })
        return
    }
    if (menuOpen) {
        EinkMenuScreen(
            vm = vm,
            scope = scope,
            onClose = { menuOpen = false },
            onOpenSyncDetails = { showSyncDetails = true },
        )
        return
    }
    EinkListMain(vm, scope, onMenu = { menuOpen = true })
}

/** Static high-contrast quick-append inbox dialog; no animation. */
@Composable
private fun EinkQuickInboxDialog(vm: AppViewModel) {
    EinkDialogScreen(
        title = "Add to inbox",
        message = "Appends plain text to your newest inbox note, or creates one if none exists.",
        modifier = Modifier.testTag("inbox-quick-add-dialog"),
        onBack = { vm.cancelQuickInbox() },
        actions = listOf(
            EinkDialogAction(label = "Cancel", onClick = { vm.cancelQuickInbox() }, testTag = "inbox-quick-add-cancel"),
            EinkDialogAction(
                label = "Add",
                onClick = { vm.submitQuickInbox() },
                primary = true,
                enabled = vm.quickInboxText.isNotBlank(),
                testTag = "inbox-quick-add-confirm",
            ),
        ),
        extraContent = {
            EinkTextField(
                value = vm.quickInboxText,
                onValueChange = { vm.quickInboxText = it },
                label = "Inbox item",
                placeholder = "What needs routing?",
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
                modifierForField = Modifier.testTag("inbox-quick-add-field"),
            )
            if (vm.quickInboxError.isNotEmpty()) {
                Spacer(Modifier.height(8.dp))
                Text(
                    vm.quickInboxError,
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.Black,
                    modifier = Modifier.testTag("inbox-quick-add-error"),
                )
            }
        },
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun EinkListMain(vm: AppViewModel, scope: CoroutineScope, onMenu: () -> Unit) {
    var searchFocused by remember { mutableStateOf(false) }
    val focusRequester = remember { FocusRequester() }
    val keyHandle = remember { EinkPageKeyHandle() }
    val density = LocalDensity.current
    val listFooterHeight = einkListFooterHeight()
    val buttonRowHeight = einkButtonRowHeight()
    val paginationRowHeight = einkPaginationRowHeight()
    val rowHeight = einkNoteRowHeight()
    LaunchedEffect(Unit) { runCatching { focusRequester.requestFocus() } }
    EinkScreen(
        modifier = Modifier
            .focusRequester(focusRequester)
            .focusable()
            .onPreviewKeyEvent { event ->
                if (searchFocused) {
                    false
                } else {
                    val dir = einkPageKeyDirection(event, includeSpace = false)
                    if (dir == 0) {
                        false
                    } else {
                        if (dir > 0) keyHandle.next?.invoke() else keyHandle.prev?.invoke()
                        true
                    }
                }
            },
    ) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            EinkButton(
                text = "Menu",
                onClick = onMenu,
                modifier = Modifier.testTag("menu-button").semantics { contentDescription = "Menu" },
            )
            EinkTextField(
                value = vm.searchText,
                onValueChange = { vm.searchChanged(it) },
                modifier = Modifier.weight(1f).onFocusChanged { searchFocused = it.isFocused },
                modifierForField = Modifier.testTag("search-field"),
                placeholder = "Search notes",
                singleLine = true,
            )
            if (vm.searchText.isNotEmpty()) {
                EinkButton(
                    text = "Clear",
                    onClick = { vm.clearSearch() },
                    modifier = Modifier
                        .testTag("search-clear")
                        .semantics { contentDescription = "Clear search" },
                )
            }
        }
        HorizontalDivider(color = Color.Black, thickness = 2.dp)
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val footerPx = with(density) { listFooterHeight.toPx() }
            val verticalPaddingPx = with(density) { 16.dp.toPx() }
            val rowHeightPx = with(density) { rowHeight.toPx() }
            val spacingPx = with(density) { 8.dp.toPx() }
            val availableHeightPx = (constraints.maxHeight - footerPx - verticalPaddingPx).coerceAtLeast(1f)
            val perPage = maxOf(1, ((availableHeightPx + spacingPx) / (rowHeightPx + spacingPx)).toInt())
            val showingDeleted = vm.showDeletedNotes
            val totalCount = if (showingDeleted) vm.deletedNotes.size else vm.notes.size
            val totalPages = if (totalCount == 0) 0 else (totalCount + perPage - 1) / perPage
            val page = vm.listPage.coerceIn(0, maxOf(0, totalPages - 1))
            keyHandle.prev = if (page > 0) { { vm.listPage = page - 1 } } else null
            keyHandle.next = if (page < totalPages - 1) { { vm.listPage = page + 1 } } else null
            Column(Modifier.fillMaxSize()) {
                Box(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 8.dp, vertical = 8.dp)) {
                    if (totalCount == 0) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text(
                                if (showingDeleted) "No deleted notes"
                                else if (vm.searchText.isBlank()) "No notes yet. Tap + New note to create one."
                                else "No notes match your search.",
                                fontSize = 16.sp,
                                lineHeight = 23.sp,
                                fontWeight = FontWeight.Medium,
                                color = Color.Black,
                                textAlign = TextAlign.Center,
                            )
                        }
                    } else if (showingDeleted) {
                        val pageDeleted = vm.deletedNotes.drop(page * perPage).take(perPage)
                        Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            pageDeleted.forEach { summary ->
                                EinkDeletedNoteCard(summary, rowHeight, onClick = { vm.openHistory(summary.noteId) })
                            }
                        }
                    } else {
                        val pageNotes = vm.notes.drop(page * perPage).take(perPage)
                        Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            pageNotes.forEach { note ->
                                EinkNoteCard(note, rowHeight, onClick = { vm.requestOpenNote(note.id) })
                            }
                        }
                    }
                }
                HorizontalDivider(color = Color.Black, thickness = 1.dp)
                Column(
                    Modifier
                        .fillMaxWidth()
                        .height(listFooterHeight)
                        .padding(horizontal = 8.dp, vertical = 6.dp)
                ) {
                    Row(
                        Modifier.fillMaxWidth().height(buttonRowHeight),
                        horizontalArrangement = Arrangement.End,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        EinkButton(
                            text = if (vm.syncing) "Syncing…" else "Sync",
                            onClick = { vm.syncNow(scope) },
                            enabled = !vm.syncing,
                            modifier = Modifier.testTag("list-sync"),
                        )
                        Spacer(Modifier.width(8.dp))
                        EinkButton(
                            text = "Inbox",
                            onClick = { vm.presentQuickInbox() },
                            modifier = Modifier.testTag("list-inbox"),
                        )
                        Spacer(Modifier.width(8.dp))
                        EinkButton(
                            text = "+ New note",
                            onClick = { vm.newNote() },
                            primary = true,
                            modifier = Modifier.testTag("new-note"),
                        )
                        Spacer(Modifier.width(8.dp))
                        EinkButton(
                            text = if (vm.showDeletedNotes) "Notes" else "Deleted",
                            onClick = {
                                vm.showDeletedNotes = !vm.showDeletedNotes
                                vm.listPage = 0
                                vm.refresh()
                            },
                            modifier = Modifier.testTag("history-deleted-toggle"),
                        )
                    }
                    Spacer(Modifier.height(8.dp))
                    Row(
                        Modifier.fillMaxWidth().height(paginationRowHeight),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(Modifier.weight(1f).padding(end = 6.dp)) {
                            EinkButton(
                                text = "Prev",
                                onClick = { if (page > 0) vm.listPage = page - 1 },
                                enabled = page > 0,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .testTag("eink-list-prev")
                                    .semantics { contentDescription = "Previous page" },
                            )
                        }
                        Text(
                            text = if (totalPages > 0) "Page ${page + 1} of $totalPages" else "No notes",
                            fontSize = 15.sp,
                            lineHeight = 20.sp,
                            fontWeight = FontWeight.Medium,
                            color = Color.Black,
                            textAlign = TextAlign.Center,
                            maxLines = 2,
                            modifier = Modifier.weight(1.2f).testTag("eink-list-page"),
                        )
                        Box(Modifier.weight(1f).padding(start = 6.dp)) {
                            EinkButton(
                                text = "Next",
                                onClick = { if (page < totalPages - 1) vm.listPage = page + 1 },
                                enabled = page < totalPages - 1,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .testTag("eink-list-next")
                                    .semantics { contentDescription = "Next page" },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun EinkDeletedNoteCard(summary: DeletedNoteSummary, height: Dp, onClick: () -> Unit) {
    val shape = RoundedCornerShape(4.dp)
    val interaction = remember { MutableInteractionSource() }
    Box(
        Modifier
            .fillMaxWidth()
            .height(height)
            .background(Color.White, shape)
            .border(2.dp, Color.Black, shape)
            .clickable(indication = null, interactionSource = interaction, onClick = onClick)
            .testTag("deleted-note-${summary.noteId}")
            .padding(horizontal = 12.dp, vertical = 10.dp)
    ) {
        Column(Modifier.fillMaxSize()) {
            Text(
                versionDisplayTitle(summary.body, summary.title),
                fontWeight = FontWeight.Bold,
                fontSize = 18.sp,
                lineHeight = 22.sp,
                color = Color.Black,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(2.dp))
            Text(
                noteBodySnippet(summary.body).ifEmpty { " " },
                fontSize = 15.sp,
                lineHeight = 19.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
                minLines = 2,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(2.dp))
            Text(
                "Deleted ${formatDate(summary.deletedAt)}",
                fontSize = 14.sp,
                lineHeight = 18.sp,
                color = Color.Black,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun EinkNoteCard(note: Note, height: Dp, onClick: () -> Unit) {
    val shape = RoundedCornerShape(4.dp)
    val interaction = remember { MutableInteractionSource() }
    Box(
        Modifier
            .fillMaxWidth()
            .height(height)
            .background(Color.White, shape)
            .border(2.dp, Color.Black, shape)
            .clickable(indication = null, interactionSource = interaction, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp)
    ) {
        Column(Modifier.fillMaxSize()) {
            Text(
                noteDisplayTitle(note),
                fontWeight = FontWeight.Bold,
                fontSize = 18.sp,
                lineHeight = 22.sp,
                color = Color.Black,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.testTag("note-title-${note.id}"),
            )
            Spacer(Modifier.height(2.dp))
            Text(
                noteBodySnippet(note.body).ifEmpty { " " },
                fontSize = 15.sp,
                lineHeight = 19.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
                minLines = 2,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(2.dp))
            val meta = buildString {
                append(formatDate(note.updatedAt))
                note.tags.take(3).forEach { tag ->
                    append("  #")
                    append(tag)
                }
                if (note.tags.size > 3) append("  +${note.tags.size - 3}")
            }
            Text(
                meta,
                fontSize = 14.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.Normal,
                color = Color.Black,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun EinkMenuScreen(
    vm: AppViewModel,
    scope: CoroutineScope,
    onClose: () -> Unit,
    onOpenSyncDetails: () -> Unit,
) {
    BackHandler(onBack = onClose)
    EinkScreen {
        EinkTopBar(
            title = "Markdown City",
            navigation = { EinkButton("Close", onClick = onClose, modifier = Modifier.testTag("menu-close")) },
        )
        Column(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState(), flingBehavior = NoFlingBehavior)
                .padding(16.dp),
        ) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .border(2.dp, Color.Black, RoundedCornerShape(6.dp))
                    .padding(12.dp)
            ) {
                Text(
                    vm.statusMessage,
                    fontSize = 15.sp,
                    lineHeight = 21.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    maxLines = 4,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.fillMaxWidth().testTag("status-label"),
                )
                Spacer(Modifier.height(6.dp))
                Text(
                    "Last synced: ${vm.lastSyncedText}",
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.testTag("last-synced-label"),
                )
                Text(
                    vm.pendingText,
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.testTag("pending-count-label"),
                )
                Spacer(Modifier.height(8.dp))
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    EinkButton(
                        text = "Sync details",
                        onClick = onOpenSyncDetails,
                        modifier = Modifier.testTag("sync-details-button"),
                    )
                    if (vm.hasSyncFailures) {
                        EinkButton(
                            text = "Retry",
                            onClick = { vm.syncNow(scope) },
                            enabled = !vm.syncing,
                            modifier = Modifier.testTag("status-retry-button"),
                        )
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
            EinkButton(
                text = if (vm.syncing) "Syncing…" else "Sync",
                onClick = {
                    onClose()
                    vm.syncNow(scope)
                },
                enabled = !vm.syncing,
                modifier = Modifier.fillMaxWidth().testTag("menu-sync"),
            )
            Spacer(Modifier.height(8.dp))
            EinkButton(
                text = "Inbox",
                onClick = {
                    onClose()
                    vm.presentQuickInbox()
                },
                modifier = Modifier.fillMaxWidth().testTag("menu-inbox"),
            )
            Spacer(Modifier.height(8.dp))
            EinkButton(
                text = "Settings",
                onClick = {
                    onClose()
                    vm.screen = "settings"
                },
                modifier = Modifier.fillMaxWidth().testTag("menu-settings"),
            )
        }
    }
}

@Composable
private fun EinkSyncDetailsScreen(vm: AppViewModel, scope: CoroutineScope, onBack: () -> Unit) {
    BackHandler(onBack = onBack)
    EinkScreen {
        EinkTopBar(
            title = "Sync details",
            navigation = { EinkButton("Back", onClick = onBack, modifier = Modifier.testTag("sync-details-close")) },
        )
        Column(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState(), flingBehavior = NoFlingBehavior)
                .padding(12.dp),
        ) {
            Text(
                "Last synced: ${vm.lastSyncedText}",
                fontSize = 15.sp,
                lineHeight = 21.sp,
                fontWeight = FontWeight.Bold,
                color = Color.Black,
                modifier = Modifier.testTag("sync-details-last-synced"),
            )
            Text(
                vm.pendingText,
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
                modifier = Modifier.testTag("sync-details-pending"),
            )
            Spacer(Modifier.height(8.dp))
            val summary = vm.lastSummary
            if (summary == null) {
                Text(
                    "No sync has run yet. Local notes stay on this device until you sync.",
                    fontSize = 15.sp,
                    lineHeight = 22.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                )
            } else {
                Text(
                    vm.summaryBase(summary),
                    fontSize = 14.sp,
                    lineHeight = 21.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                )
                Spacer(Modifier.height(8.dp))
                summary.relays.forEachIndexed { idx, relay ->
                    EinkRelayStatusRow(relay, idx)
                    if (idx != summary.relays.lastIndex) {
                        HorizontalDivider(color = Color.Black, thickness = 1.dp)
                    }
                }
            }
        }
        HorizontalDivider(color = Color.Black, thickness = 1.dp)
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
        ) {
            EinkButton(
                text = "Rescan history",
                onClick = { vm.rescanRelayHistory(scope) },
                enabled = !vm.syncing,
                modifier = Modifier.testTag("sync-details-rescan"),
            )
            EinkButton(
                text = if (vm.syncing) "Syncing…" else "Sync now",
                onClick = { vm.syncNow(scope) },
                enabled = !vm.syncing,
                primary = true,
                modifier = Modifier.testTag("sync-details-retry"),
            )
        }
    }
}

@Composable
private fun EinkRelayStatusRow(relay: RelayStatus, index: Int) {
    val icon = when {
        !relay.reachable -> "✕"
        relay.hasFailures -> "!"
        else -> "✓"
    }
    val stateLabel = when {
        !relay.reachable -> "Unreachable"
        relay.hasFailures -> "Partial failure"
        else -> "OK"
    }
    val publishLine = if (relay.publishAttempts == 0) "Publish: nothing pending"
    else "Publish: ${relay.publishSuccesses}/${relay.publishAttempts} acknowledged"
    val fetchLine = when {
        relay.fetchOk -> "Fetch: ok (${relay.fetchedEvents} event${if (relay.fetchedEvents == 1) "" else "s"})"
        relay.fetchError != null -> "Fetch: failed — ${relay.fetchError}"
        else -> "Fetch: not attempted"
    }
    val emphasis = if (!relay.reachable || relay.hasFailures || !relay.fetchOk) FontWeight.Bold else FontWeight.Medium
    Row(
        Modifier.fillMaxWidth().padding(vertical = 6.dp).testTag("relay-status-$index"),
        verticalAlignment = Alignment.Top,
    ) {
        Text(icon, fontSize = 16.sp, lineHeight = 21.sp, fontWeight = FontWeight.Bold, color = Color.Black, modifier = Modifier.width(22.dp))
        Column(Modifier.weight(1f)) {
            Text(
                wrapLongToken(relay.relay, 36),
                fontFamily = FontFamily.Monospace,
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
            )
            Text(
                "$stateLabel · $publishLine",
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = emphasis,
                color = Color.Black,
            )
            for (err in relay.publishErrors) {
                Text(
                    "Publish error: $err",
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.Black,
                )
            }
            Text(
                fetchLine,
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = emphasis,
                color = Color.Black,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun EinkMinimalEditorScreen(vm: AppViewModel) {
    val focusRequester = remember { FocusRequester() }
    val keyboardController = LocalSoftwareKeyboardController.current
    val bodyRequester = remember { BringIntoViewRequester() }
    var bodyField by remember { mutableStateOf(TextFieldValue(vm.draftBody, TextRange(0))) }
    val bodyTransformation = remember {
        MarkdownSourceVisualTransformation(
            markerColor = Color.Black,
            checkboxColor = Color.Black,
            codeBackground = null,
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
    EinkScreen {
        BasicTextField(
            value = bodyField,
            onValueChange = {
                bodyField = it
                vm.draftBody = it.text
            },
            modifier = Modifier
                .fillMaxSize()
                .focusRequester(focusRequester)
                .bringIntoViewRequester(bodyRequester)
                .testTag("body-field"),
            textStyle = TextStyle(
                color = Color.Black,
                fontSize = 16.sp,
                lineHeight = 24.sp,
                fontFamily = FontFamily.Monospace,
                fontWeight = FontWeight.Medium,
            ),
            visualTransformation = bodyTransformation,
            cursorBrush = SolidColor(Color.Black),
            decorationBox = { innerTextField ->
                Box(Modifier.fillMaxSize().padding(horizontal = 12.dp, vertical = 8.dp)) {
                    innerTextField()
                }
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun EinkEditorScreen(vm: AppViewModel, scope: CoroutineScope) {
    if (!vm.readingMode) {
        EinkMinimalEditorScreen(vm)
        return
    }
    var confirmDelete by remember { mutableStateOf(false) }
    var showDisplayPanel by remember { mutableStateOf(false) }
    val context = LocalContext.current
    // E-ink stays pure black/white: no code background fill, markers/checkboxes in black.
    val bodyTransformation = remember {
        MarkdownSourceVisualTransformation(
            markerColor = Color.Black,
            checkboxColor = Color.Black,
            codeBackground = null,
        )
    }
    val imagePicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) {
            val picked = readPickedImageBytes(context, uri) { message -> vm.statusMessage = message }
            if (picked != null) vm.uploadImageForEditor(picked.first, picked.second, null)
        }
    }
    if (confirmDelete) {
        EinkDialogScreen(
            title = "Delete this note?",
            message = "A tombstone will be synced to other devices.",
            onBack = { confirmDelete = false },
            actions = listOf(
                EinkDialogAction(label = "Cancel", onClick = { confirmDelete = false }, testTag = "eink-delete-cancel"),
                EinkDialogAction(
                    label = "Delete",
                    onClick = {
                        confirmDelete = false
                        vm.deleteSelected()
                    },
                    primary = true,
                    testTag = "eink-delete-confirm",
                ),
            ),
        )
        return
    }
    if (vm.readingMode && showDisplayPanel) {
        EinkDisplayPanel(vm, onClose = { showDisplayPanel = false })
        return
    }
    EinkScreen {
        if (vm.readingMode) {
            EinkTopBar(
                title = "Reading",
                navigation = {
                    EinkButton(
                        text = "Back",
                        onClick = { vm.requestBackToList() },
                        modifier = Modifier.testTag("editor-back"),
                    )
                },
                actions = {
                    EinkButton(
                        text = "Display",
                        onClick = { showDisplayPanel = true },
                        modifier = Modifier.testTag("editor-display"),
                    )
                    EinkButton(
                        text = "History",
                        onClick = { vm.openHistory() },
                        modifier = Modifier.testTag("editor-history"),
                    )
                    EinkButton(
                        text = "Publish",
                        onClick = { vm.requestPublishPublic() },
                        enabled = !vm.publishingPublicNote,
                        modifier = Modifier.testTag("editor-publish"),
                    )
                    EinkButton(
                        text = "Edit",
                        onClick = { vm.applyReadingMode(false) },
                        modifier = Modifier.testTag("editor-edit-mode"),
                    )
                },
            )
            EinkReaderPage(
                markdown = vm.draftBody,
                textSizeSp = vm.readerTextSize,
                lineSpacingTenths = vm.readerLineSpacingTenths,
                marginDp = vm.readerMargin,
                anchorBlock = vm.readerAnchorBlock,
                anchorOffset = vm.readerAnchorOffset,
                onAnchorChange = vm::setReaderAnchor,
                modifier = Modifier.weight(1f).fillMaxWidth().testTag("markdown-reading"),
            )
            val meta = vm.selectedMeta
            if (meta != null) {
                HorizontalDivider(color = Color.Black, thickness = 1.dp)
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp).testTag("ai-meta-card"),
                ) {
                    Text("AI summary", fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Bold, color = Color.Black)
                    Text(
                        meta.summary,
                        fontSize = 14.sp,
                        lineHeight = 20.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color.Black,
                        maxLines = 6,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.testTag("ai-summary"),
                    )
                    if (meta.keywords.isNotEmpty()) {
                        Spacer(Modifier.height(4.dp))
                        Text("AI keywords", fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Bold, color = Color.Black)
                        FlowRow(
                            modifier = Modifier.fillMaxWidth().testTag("ai-keywords"),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            for (k in meta.keywords) {
                                Surface(
                                    color = Color.White,
                                    shape = RoundedCornerShape(4.dp),
                                    border = BorderStroke(1.dp, Color.Black),
                                ) {
                                    Text(k, fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.Medium, color = Color.Black, modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp))
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(4.dp))
                    Text("Machine-generated by ${meta.model}", fontSize = 11.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium, color = Color.Black, modifier = Modifier.testTag("ai-meta-model"))
                }
            }
        } else {
            EinkTopBar(
                title = "Edit note",
                navigation = {
                    EinkButton(
                        text = "Back",
                        onClick = { vm.requestBackToList() },
                        modifier = Modifier.testTag("editor-back"),
                    )
                },
                actions = {
                    EinkButton(
                        text = vm.saveButtonTitle,
                        onClick = { if (vm.isDirty) vm.saveDraft() },
                        enabled = vm.isDirty && vm.selectedId != null,
                        primary = vm.isDirty,
                        modifier = Modifier.testTag("save-button"),
                    )
                    EinkButton(
                        text = "Reading",
                        onClick = { vm.applyReadingMode(true) },
                        modifier = Modifier.testTag("editor-reading-mode"),
                    )
                    EinkButton(
                        text = "History",
                        onClick = { vm.openHistory() },
                        modifier = Modifier.testTag("editor-history"),
                    )
                    EinkButton(
                        text = if (vm.syncing) "Syncing…" else "Sync",
                        onClick = { vm.syncNow(scope) },
                        enabled = !vm.syncing,
                        modifier = Modifier.testTag("editor-sync"),
                    )
                    EinkButton(
                        text = "Publish",
                        onClick = { vm.requestPublishPublic() },
                        enabled = !vm.publishingPublicNote,
                        modifier = Modifier.testTag("editor-publish"),
                    )
                    EinkButton(
                        text = "Delete",
                        onClick = { confirmDelete = true },
                        modifier = Modifier.testTag("editor-delete"),
                    )
                },
            )
            Column(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp)) {
                EinkTextField(
                    value = vm.draftTags,
                    onValueChange = { vm.draftTags = it },
                    label = "Tags (comma separated)",
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                    modifierForField = Modifier.testTag("tags-field"),
                )
                Spacer(Modifier.height(8.dp))
                Column(Modifier.weight(1f).fillMaxWidth()) {
                    Text(
                        "Markdown body",
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color.Black,
                        modifier = Modifier.padding(bottom = 4.dp),
                    )
                    val shape = RoundedCornerShape(6.dp)
                    BasicTextField(
                        value = vm.draftBody,
                        onValueChange = { vm.draftBody = it },
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .background(Color.White, shape)
                            .border(2.dp, Color.Black, shape)
                            .padding(10.dp)
                            .testTag("body-field"),
                        textStyle = TextStyle(
                            color = Color.Black,
                            fontSize = 16.sp,
                            lineHeight = 24.sp,
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.Medium,
                        ),
                        visualTransformation = bodyTransformation,
                        cursorBrush = SolidColor(Color.Black),
                    )
                }
            }
            HorizontalDivider(color = Color.Black, thickness = 1.dp)
            Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp)) {
                val saveLabel = vm.saveStateLabel
                if (vm.selectedId != null && saveLabel.isNotEmpty()) {
                    Text(
                        saveLabel,
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color.Black,
                        modifier = Modifier
                            .border(1.dp, Color.Black, RoundedCornerShape(4.dp))
                            .padding(horizontal = 6.dp, vertical = 2.dp)
                            .testTag("save-state-label"),
                    )
                    Spacer(Modifier.height(4.dp))
                }
                Text(
                    vm.statusMessage,
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.fillMaxWidth().testTag("editor-status"),
                )
                Spacer(Modifier.height(2.dp))
                val note = vm.selectedId?.let { vm.engine.store.getNote(it) }
                Text(
                    if (note != null) "Updated ${formatDate(note.updatedAt)}" else "Not saved yet",
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Normal,
                    color = Color.Black,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (!vm.readingMode) {
                    Spacer(Modifier.height(6.dp))
                    EinkButton(
                        text = if (vm.uploadingImage) "Uploading…" else "Upload image",
                        onClick = { imagePicker.launch("image/*") },
                        enabled = vm.selectedId != null && !vm.uploadingImage && vm.effectiveMediaServers.isNotEmpty(),
                        modifier = Modifier.testTag("editor-image-upload"),
                    )
                    if (vm.effectiveMediaServers.isEmpty()) {
                        Spacer(Modifier.height(2.dp))
                        Text(
                            "Add a Blossom server in Settings → Media servers (Blossom) to upload images.",
                            fontSize = 14.sp,
                            lineHeight = 19.sp,
                            fontWeight = FontWeight.Medium,
                            color = Color.Black,
                            modifier = Modifier.testTag("editor-image-guidance"),
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun EinkMediaServersSection(vm: AppViewModel) {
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
        Text("Media servers (Blossom)", fontWeight = FontWeight.Bold, fontSize = 18.sp, lineHeight = 24.sp, color = Color.Black)
        Text(
            "Ordered HTTPS Blossom servers used for image upload and mirroring. Markdown City has no default server: upload and mirroring stay disabled until you add one. The list is shared as a NIP-B7 kind 10063 event on the next Sync.",
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
        )
        Spacer(Modifier.height(8.dp))
        if (servers.isEmpty()) {
            Text(
                "No Blossom servers configured.",
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
                modifier = Modifier.testTag("media-servers-empty"),
            )
        } else {
            for ((index, server) in servers.withIndex()) {
                Column(Modifier.fillMaxWidth().testTag("media-server-row-" + index)) {
                    Text(
                        server,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 14.sp,
                        lineHeight = 20.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color.Black,
                    )
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        EinkButton(
                            text = "↑",
                            onClick = { moveServer(index, -1) },
                            enabled = index > 0,
                            modifier = Modifier.testTag("media-server-up-" + index),
                        )
                        EinkButton(
                            text = "↓",
                            onClick = { moveServer(index, 1) },
                            enabled = index < servers.size - 1,
                            modifier = Modifier.testTag("media-server-down-" + index),
                        )
                        EinkButton(
                            text = "Remove",
                            onClick = {
                                servers = servers.filterIndexed { i, _ -> i != index }
                                error = null
                            },
                            modifier = Modifier.testTag("media-server-remove-" + index),
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
            }
        }
        EinkTextField(
            value = draft,
            onValueChange = { draft = it },
            label = "Add Blossom server",
            placeholder = "Secure HTTPS origin of your Blossom server",
            singleLine = false,
            textStyle = TextStyle(
                color = Color.Black,
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontFamily = FontFamily.Monospace,
                fontWeight = FontWeight.Medium,
            ),
            modifier = Modifier.fillMaxWidth(),
            modifierForField = Modifier.testTag("media-server-url"),
        )
        Spacer(Modifier.height(8.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            EinkButton(
                text = "Add server",
                onClick = { addServer() },
                enabled = draft.isNotBlank(),
                modifier = Modifier.testTag("media-server-add"),
            )
            EinkButton(
                text = "Save media servers",
                onClick = {
                    if (vm.saveMediaServers(servers)) error = null else error = vm.statusMessage
                },
                primary = true,
                modifier = Modifier.testTag("media-server-save"),
            )
        }
        val err = error
        if (err != null) {
            Spacer(Modifier.height(4.dp))
            Text(
                err,
                fontSize = 14.sp,
                lineHeight = 19.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
                modifier = Modifier.testTag("media-settings-error"),
            )
        }
        Spacer(Modifier.height(4.dp))
        Text(
            vm.mediaSyncStatusText,
            fontSize = 14.sp,
            lineHeight = 19.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
            modifier = Modifier.testTag("media-sync-status"),
        )
        Text(
            "Suggested public servers are documented in docs/PUBLIC_DOCUMENTS_IMPROVEMENTS.md. Server policies and limits vary; every upload or mirror still checks the server response and reports failures as retryable gaps.",
            fontSize = 13.sp,
            lineHeight = 18.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
        )
    }
}

@Composable
fun EinkSettingsScreen(vm: AppViewModel) {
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
    if (showQR) {
        QRCodeDialog(payload = vm.identityQRPayload(), onDismiss = { showQR = false })
        return
    }
    if (scanningQR) {
        QRScannerDialog(
            onDismiss = { scanningQR = false },
            onScanned = { code ->
                scanningQR = false
                handleScanned(code)
            },
        )
        return
    }
    val pendingQRValue = pendingQR
    if (pendingQRValue != null) {
        val cancelQRImport = {
            pendingQR = null
            vm.statusMessage = "Identity import cancelled; current identity unchanged."
        }
        EinkDialogScreen(
            title = "Import new identity?",
            message = vm.importWarningMessage() ?: "",
            onBack = cancelQRImport,
            actions = listOf(
                EinkDialogAction(label = "Cancel", onClick = cancelQRImport, testTag = "qr-import-cancel"),
                EinkDialogAction(
                    label = "Import anyway",
                    onClick = {
                        pendingQR = null
                        importQRPayload(pendingQRValue)
                    },
                    primary = true,
                    testTag = "qr-import-confirm",
                ),
            ),
        )
        return
    }
    val pending = pendingImport
    if (pending != null) {
        val cancelImport = {
            pendingImport = null
            pendingImportIsQR = false
            vm.statusMessage = "Identity import cancelled; current identity unchanged."
        }
        val pendingIsQR = pendingImportIsQR
        EinkDialogScreen(
            title = "Import new identity?",
            message = vm.importWarningMessage() ?: "",
            onBack = cancelImport,
            actions = listOf(
                EinkDialogAction(label = "Cancel", onClick = cancelImport, testTag = "import-cancel"),
                EinkDialogAction(
                    label = "Import anyway",
                    onClick = {
                        pendingImport = null
                        pendingImportIsQR = false
                        if (pendingIsQR) importQRPayload(pending)
                        else if (vm.importIdentity(pending)) importText = ""
                    },
                    primary = true,
                    testTag = "import-confirm",
                ),
            ),
        )
        return
    }
    val pendingForgetId = pendingForget
    if (pendingForgetId != null) {
        val cancelForget = { pendingForget = null }
        EinkDialogScreen(
            title = "Forget device?",
            message = "Forget this device locally? Its record stays on relays and notes are not deleted; it is excluded from note summary sharing on this device.",
            onBack = cancelForget,
            actions = listOf(
                EinkDialogAction(label = "Cancel", onClick = cancelForget, testTag = "eink-device-forget-cancel"),
                EinkDialogAction(
                    label = "Forget",
                    onClick = {
                        pendingForget = null
                        vm.forgetDevice(pendingForgetId)
                    },
                    primary = true,
                    testTag = "eink-device-forget-confirm",
                ),
            ),
        )
        return
    }
    EinkScreen {
        EinkTopBar(
            title = "Settings",
            navigation = {
                EinkButton(
                    text = "Back",
                    onClick = {
                        vm.screen = "list"
                        vm.refresh()
                    },
                    modifier = Modifier.testTag("settings-back"),
                )
            },
        )
        Text(
            vm.statusMessage,
            fontSize = 14.sp,
            lineHeight = 19.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp).testTag("settings-status"),
        )
        HorizontalDivider(color = Color.Black, thickness = 1.dp)
        Column(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState(), flingBehavior = NoFlingBehavior)
                .padding(12.dp),
        ) {
            EinkDisplayModeSection(vm)
            Spacer(Modifier.height(16.dp))
            HorizontalDivider(color = Color.Black, thickness = 1.dp)
            Spacer(Modifier.height(16.dp))
            EinkEditingSyncSection(vm)
            Spacer(Modifier.height(16.dp))
            HorizontalDivider(color = Color.Black, thickness = 1.dp)
            Spacer(Modifier.height(16.dp))
            Text("Sync Identity (shared between devices)", fontWeight = FontWeight.Bold, fontSize = 18.sp, lineHeight = 24.sp, color = Color.Black)
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Public key (npub):", fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium, color = Color.Black, modifier = Modifier.weight(1f))
                EinkButton("Copy", onClick = { copyText("npub", vm.engine.npub) }, modifier = Modifier.testTag("copy-npub"))
            }
            Text(
                wrapLongToken(vm.engine.npub),
                fontFamily = FontFamily.Monospace,
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
                modifier = Modifier.testTag("npub-text"),
            )
            Spacer(Modifier.height(4.dp))
            Text(
                wrapLongToken(vm.engine.identityPubHex),
                fontFamily = FontFamily.Monospace,
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
            )
            Spacer(Modifier.height(10.dp))
            EinkButton(
                text = if (vm.showNsec) "Hide secret key" else "Reveal secret key",
                onClick = { vm.showNsec = !vm.showNsec },
                modifier = Modifier.testTag("toggle-nsec"),
            )
            Spacer(Modifier.height(6.dp))
            EinkButton(
                text = "Copy secret key",
                onClick = { copyText("nsec", vm.identityNsec) },
                modifier = Modifier.testTag("copy-nsec"),
            )
            if (vm.showNsec) {
                Spacer(Modifier.height(6.dp))
                Text(
                    wrapLongToken(vm.identityNsec),
                    fontFamily = FontFamily.Monospace,
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    modifier = Modifier.testTag("nsec-text"),
                )
            }
            Spacer(Modifier.height(10.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                EinkButton("Show pairing QR", onClick = { showQR = true }, modifier = Modifier.testTag("show-qr-button"))
                EinkButton("Scan pairing QR", onClick = { scanningQR = true }, modifier = Modifier.testTag("scan-qr-button"))
            }
            Spacer(Modifier.height(12.dp))
            EinkTextField(
                value = importText,
                onValueChange = { importText = it },
                label = "Import nsec1…, 64-char hex key, or pairing link",
                singleLine = false,
                modifier = Modifier.fillMaxWidth(),
                modifierForField = Modifier.testTag("import-nsec-field"),
            )
            Spacer(Modifier.height(8.dp))
            EinkButton(
                text = "Import identity",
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
                        val valid = try {
                            SyncEngine.parseIdentity(trimmed)
                            true
                        } catch (e: Exception) {
                            false
                        }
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
            )
            Spacer(Modifier.height(16.dp))
            HorizontalDivider(color = Color.Black, thickness = 1.dp)
            Spacer(Modifier.height(12.dp))
            Text("Relays (one ws:// or wss:// URL per line; optional read/write role)", fontWeight = FontWeight.Bold, fontSize = 18.sp, lineHeight = 24.sp, color = Color.Black)
            Text(
                "A plain URL is both inbox and outbox. Append read or write to set NIP-65 roles; the list is shared across devices.",
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
            )
            Spacer(Modifier.height(8.dp))
            EinkTextField(
                value = vm.relaysText,
                onValueChange = { vm.relaysText = it },
                singleLine = false,
                textStyle = TextStyle(
                    color = Color.Black,
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Medium,
                ),
                modifier = Modifier.fillMaxWidth(),
                modifierForField = Modifier.height(180.dp).testTag("relays-field"),
            )
            Spacer(Modifier.height(8.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                EinkButton("Save relays", onClick = { vm.saveRelays() }, primary = true, modifier = Modifier.testTag("save-relays"))
                EinkButton("Reset defaults", onClick = { vm.resetRelays() }, modifier = Modifier.testTag("reset-relays"))
            }
            Spacer(Modifier.height(16.dp))
            HorizontalDivider(color = Color.Black, thickness = 1.dp)
            Spacer(Modifier.height(12.dp))
            EinkMediaServersSection(vm)
            Spacer(Modifier.height(16.dp))
            HorizontalDivider(color = Color.Black, thickness = 1.dp)
            Spacer(Modifier.height(12.dp))
            Text("AI summaries & metadata", fontWeight = FontWeight.Bold, fontSize = 18.sp, lineHeight = 24.sp, color = Color.Black)
            Spacer(Modifier.height(6.dp))
            Text(
                "Off by default. Enabling publishes encrypted AI summaries and keywords (Note Summary Sidecars) for notes you generate them for. It requires a fresh successful sync and every known device ready for Note Summary Sidecars and caught up to the account frontier; blocked devices are listed below.",
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
            )
            Spacer(Modifier.height(8.dp))
            EinkButton(
                text = if (vm.metaSharingEnabled) "Share AI summaries: On" else "Share AI summaries: Off",
                onClick = { vm.setMetaSharing(!vm.metaSharingEnabled) },
                primary = vm.metaSharingEnabled,
                modifier = Modifier.testTag("meta-sharing-toggle"),
            )
            Spacer(Modifier.height(16.dp))
            HorizontalDivider(color = Color.Black, thickness = 1.dp)
            Spacer(Modifier.height(12.dp))
            EinkDeviceRosterSection(vm, onForget = { pendingForget = it })
            Spacer(Modifier.height(16.dp))
            Text(
                "Device id: " + wrapLongToken(vm.engine.deviceId),
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
            )
            Spacer(Modifier.height(12.dp))
        }
    }
}

@Composable
private fun EinkDeviceRosterSection(vm: AppViewModel, onForget: (String) -> Unit) {
    val gate = vm.clientGate
    Column(Modifier.fillMaxWidth().testTag("devices-roster")) {
        Text("Devices", fontWeight = FontWeight.Bold, fontSize = 18.sp, lineHeight = 24.sp, color = Color.Black)
        Spacer(Modifier.height(6.dp))
        Text(
            clientGateStatusText(gate),
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
            modifier = Modifier.testTag("mc2-gate-status"),
        )
        if (gate == null) return@Column
        Spacer(Modifier.height(8.dp))
        val humans = gate.devices.filter { !it.isAgent }
        val agents = gate.devices.filter { it.isAgent }
        for (entry in humans) {
            EinkDeviceRow(entry, onForget)
            Spacer(Modifier.height(8.dp))
        }
        if (agents.isNotEmpty()) {
            Text("Agents", fontWeight = FontWeight.Bold, fontSize = 16.sp, lineHeight = 22.sp, color = Color.Black)
            Spacer(Modifier.height(4.dp))
            Column(Modifier.fillMaxWidth().testTag("agents-roster")) {
                for (entry in agents) {
                    EinkDeviceRow(entry, onForget)
                    Spacer(Modifier.height(8.dp))
                }
            }
        }
        for (blocker in gate.blockers) {
            Text(
                "Blocker ${blocker.label}: ${blocker.reasons.joinToString(", ")} · ${blocker.platform ?: "unknown platform"} · " +
                    (if (blocker.versionName != null) "${blocker.versionName} (${blocker.versionCode ?: 0}) +${ClientStateRules.shortCommit(blocker.gitCommit)}" else "no build metadata") +
                    " · " + (blocker.lastSyncedAt?.let { formatDate(it) } ?: "never synced") +
                    " · caps: " + (if (blocker.capabilities.isEmpty()) "none" else blocker.capabilities.joinToString(", ")),
                fontSize = 14.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Bold,
                color = Color.Black,
                modifier = Modifier.testTag("mc2-gate-blocker-${blocker.deviceId}"),
            )
            Spacer(Modifier.height(4.dp))
        }
    }
}

@Composable
private fun EinkDeviceRow(entry: DeviceRosterEntry, onForget: (String) -> Unit) {
    Column(Modifier.fillMaxWidth().testTag("device-row-${entry.deviceId}")) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                entry.label + if (entry.isSelf) " (this device)" else "",
                fontWeight = FontWeight.Bold,
                fontSize = 15.sp,
                lineHeight = 21.sp,
                fontFamily = FontFamily.Monospace,
                color = Color.Black,
                modifier = Modifier.weight(1f),
            )
            if (!entry.isSelf && !entry.forgotten) {
                EinkButton(
                    text = "Forget",
                    onClick = { onForget(entry.deviceId) },
                    modifier = Modifier.testTag("device-forget-${entry.deviceId}"),
                )
            }
        }
        Text(
            "${entry.platform ?: "unknown platform"} · ${clientBuildLabel(entry.build)}" +
                (if (entry.isAgent) " · ${entry.deviceId.take(8)}" else ""),
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
        )
        Text(
            "Caps: ${if (entry.capabilities.isEmpty()) "none" else entry.capabilities.joinToString(", ")} · Last synced: ${entry.lastSyncedAt?.let { formatDate(it) } ?: "never"}",
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
        )
        Text(
            deviceStatusLabel(entry),
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = if (entry.blocked) FontWeight.Bold else FontWeight.Medium,
            color = Color.Black,
        )
    }
}

/** Static high-contrast editing/sync preferences (MC-2/MC-6): default Edit mode and close-triggered foreground sync. */
@Composable
private fun EinkEditingSyncSection(vm: AppViewModel) {
    Column(
        Modifier
            .fillMaxWidth()
            .border(2.dp, Color.Black, RoundedCornerShape(6.dp))
            .padding(12.dp)
            .testTag("editing-sync-settings")
    ) {
        Text("Editing & sync", fontSize = 18.sp, lineHeight = 24.sp, fontWeight = FontWeight.Bold, color = Color.Black)
        Spacer(Modifier.height(6.dp))
        Text("Open notes in Edit mode", fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.Bold, color = Color.Black)
        Text(
            "New and existing notes open in Edit mode by default. Reading-first users can turn this off to open notes in Reading mode first; the Edit/Reading picker still works either way.",
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
        )
        Spacer(Modifier.height(6.dp))
        EinkButton(
            text = if (vm.openNotesInEditMode) "Open notes in Edit mode: On" else "Open notes in Edit mode: Off",
            onClick = { vm.setOpenNotesInEditMode(!vm.openNotesInEditMode) },
            primary = vm.openNotesInEditMode,
            modifier = Modifier.fillMaxWidth().testTag("open-notes-in-edit-toggle"),
        )
        Spacer(Modifier.height(12.dp))
        Text("Sync when closing edited note", fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.Bold, color = Color.Black)
        Text(
            "Runs a foreground sync when you leave a note you changed in this session (save or new note). There is no background timer; unedited notes and discarded edits do not trigger sync. Turn off for manual-only sync.",
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
        )
        Spacer(Modifier.height(6.dp))
        EinkButton(
            text = if (vm.autoSyncOnClose) "Sync on close: On" else "Sync on close: Off",
            onClick = { vm.setAutoSyncOnClose(!vm.autoSyncOnClose) },
            primary = vm.autoSyncOnClose,
            modifier = Modifier.fillMaxWidth().testTag("auto-sync-on-close-toggle"),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun EinkDisplayModeSection(vm: AppViewModel) {
    Column(
        Modifier
            .fillMaxWidth()
            .border(2.dp, Color.Black, RoundedCornerShape(6.dp))
            .padding(12.dp)
    ) {
        Text("Display", fontSize = 18.sp, lineHeight = 24.sp, fontWeight = FontWeight.Bold, color = Color.Black)
        Spacer(Modifier.height(6.dp))
        Text(
            "E-ink mode uses pure black and white, static screens, paginated reading, and no animations. Auto selects it on e-ink readers.",
            fontSize = 14.sp,
            lineHeight = 21.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
        )
        Spacer(Modifier.height(6.dp))
        Text(vm.autoDetectionLabel, fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.Bold, color = Color.Black)
        Text(
            "Current mode: ${if (vm.einkActive) "E-ink" else "Standard"}",
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
            modifier = Modifier.testTag("current-display-mode"),
        )
        Spacer(Modifier.height(10.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            DisplayMode.entries.forEach { mode ->
                val selected = vm.displayMode == mode
                EinkButton(
                    text = (if (selected) "✓ " else "") + mode.label,
                    onClick = { vm.selectDisplayMode(mode) },
                    primary = selected,
                    modifier = Modifier.testTag("display-mode-${mode.key}"),
                )
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(
            "Selected mode is remembered across launches.",
            fontSize = 14.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Normal,
            color = Color.Black,
        )
    }
}

/** Display-mode chooser shown in the standard (non e-ink) Settings screen. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun DisplayModeSectionStandard(vm: AppViewModel) {
    Column(Modifier.fillMaxWidth()) {
        Text("Display", fontWeight = FontWeight.Bold, fontSize = 16.sp)
        Spacer(Modifier.height(4.dp))
        Text(
            "E-ink mode uses pure black and white, static screens, paginated reading, and no animations. Auto selects it on e-ink readers.",
            fontSize = 12.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(4.dp))
        Text(vm.autoDetectionLabel, fontSize = 12.sp, fontWeight = FontWeight.Bold)
        Text(
            "Current mode: ${if (vm.einkActive) "E-ink" else "Standard"}",
            fontSize = 12.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.testTag("current-display-mode"),
        )
        Spacer(Modifier.height(6.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            DisplayMode.entries.forEach { mode ->
                val selected = vm.displayMode == mode
                val label = (if (selected) "✓ " else "") + mode.label
                if (selected) {
                    Button(onClick = { vm.selectDisplayMode(mode) }, modifier = Modifier.testTag("display-mode-${mode.key}")) {
                        Text(label)
                    }
                } else {
                    OutlinedButton(onClick = { vm.selectDisplayMode(mode) }, modifier = Modifier.testTag("display-mode-${mode.key}")) {
                        Text(label)
                    }
                }
            }
        }
        Spacer(Modifier.height(8.dp))
    }
}

/** Full-screen static prompt for a downloadable GitHub Release APK in e-ink mode. */
@Composable
fun EinkUpdateDialog(vm: AppViewModel) {
    val state = vm.updateState
    if (state is UpdateUiState.None) return
    val release = when (state) {
        is UpdateUiState.Available -> state.release
        is UpdateUiState.Downloading -> state.release
        is UpdateUiState.NeedsPermission -> state.release
        is UpdateUiState.Failed -> state.release
        UpdateUiState.None -> return
    }
    val title: String
    val message: String
    val actions: List<EinkDialogAction>
    when (state) {
        is UpdateUiState.Available -> {
            title = "Update available"
            message = "Markdown City ${release.tag} is available${apkSizeSuffix(release.apkSizeBytes)}. Download and install the new APK?"
            actions = listOf(
                EinkDialogAction(label = "Download & install", onClick = { vm.downloadUpdate() }, primary = true, testTag = "update-download"),
                EinkDialogAction(label = "Later", onClick = { vm.dismissUpdate() }, testTag = "update-later"),
            )
        }
        is UpdateUiState.Downloading -> {
            title = "Downloading update"
            val pct = state.progressPercent
            message = if (pct == null) "Preparing download of ${release.tag}…" else "Downloading ${release.tag}… $pct%"
            actions = listOf(
                EinkDialogAction(label = "Cancel", onClick = { vm.dismissUpdate() }, testTag = "update-cancel"),
            )
        }
        is UpdateUiState.NeedsPermission -> {
            title = "Allow app installs"
            message = "Android needs permission to install updates from Markdown City. Open Settings, enable \"Install unknown apps\" for Markdown City, then return to the app."
            actions = listOf(
                EinkDialogAction(label = "Open settings", onClick = { vm.openInstallPermissionSettings() }, primary = true, testTag = "update-settings"),
                EinkDialogAction(label = "Later", onClick = { vm.dismissUpdate() }, testTag = "update-later"),
            )
        }
        is UpdateUiState.Failed -> {
            title = "Update failed"
            message = "Could not install ${release.tag}: ${state.message}"
            actions = listOf(
                EinkDialogAction(label = "Retry", onClick = { vm.downloadUpdate() }, primary = true, testTag = "update-retry"),
                EinkDialogAction(label = "Later", onClick = { vm.dismissUpdate() }, testTag = "update-later"),
            )
        }
        UpdateUiState.None -> return
    }
    EinkDialogScreen(
        title = title,
        message = message,
        onBack = { vm.dismissUpdate() },
        actions = actions,
    )
}

/** Full-screen static confirmation dialog for unsaved changes in e-ink mode. */
@Composable
fun EinkUnsavedDialog(vm: AppViewModel) {
    EinkDialogScreen(
        title = "Unsaved changes",
        message = "Your edits to the open note will be lost if you discard them.",
        onBack = { vm.cancelPending() },
        actions = listOf(
            EinkDialogAction(label = "Save", onClick = { vm.saveAndPerformPending() }, primary = true, testTag = "unsaved-save"),
            EinkDialogAction(label = "Discard", onClick = { vm.discardAndPerformPending() }, testTag = "unsaved-discard"),
            EinkDialogAction(label = "Cancel", onClick = { vm.cancelPending() }, testTag = "unsaved-cancel"),
        ),
    )
}

private fun einkHistoryActionLabel(entry: NoteHistoryEntry): String = when (entry.action) {
    "created" -> "Created"
    "deleted" -> "Deleted"
    else -> "Edited"
}

private fun einkHistoryTitle(entry: NoteHistoryEntry): String =
    if (entry.opKind == "delete") "Deleted note" else versionDisplayTitle(entry.body, entry.title)

private fun einkHistoryDiffMarkdown(diff: NoteDiff): String = buildString {
    if (diff.titleBefore != diff.titleAfter) {
        append("Title before: ").append(diff.titleBefore.ifEmpty { "(empty)" }).append("\n\n")
        append("Title after: ").append(diff.titleAfter.ifEmpty { "(empty)" }).append("\n\n")
    }
    if (diff.tagsBefore != diff.tagsAfter) {
        append("Tags before: ").append(if (diff.tagsBefore.isEmpty()) "(none)" else diff.tagsBefore.joinToString(", ")).append("\n\n")
        append("Tags after: ").append(if (diff.tagsAfter.isEmpty()) "(none)" else diff.tagsAfter.joinToString(", ")).append("\n\n")
    }
    if (diff.body.unified.isEmpty()) {
        append("No body changes")
    } else {
        append("```diff\n")
        append(diff.body.unified)
        append("\n```\n")
        if (diff.body.truncated) append("\nDiff truncated at 64 KiB\n")
        append("\n+${diff.body.addedLines} added · -${diff.body.removedLines} removed")
    }
}

/** E-ink note history: paginated static list of all operations (compact actor · action · time
 *  rows) followed by a paginated preview/diff with Restore/Resurrect. No dialogs or animations. */
@Composable
fun EinkHistoryScreen(vm: AppViewModel) {
    // Kept here so returning from the preview stays on the same list page.
    var page by remember { mutableStateOf(0) }
    val preview = vm.historyPreviewEntry
    if (preview != null) {
        EinkHistoryPreview(vm, preview)
    } else {
        EinkHistoryList(vm, page, onPageChange = { page = it })
    }
}

@Composable
private fun EinkHistoryPreview(vm: AppViewModel, entry: NoteHistoryEntry) {
    val actor = vm.historyActor(entry)
    val isCurrent = entry.isCurrent
    var showDiff by remember(entry.opId) { mutableStateOf(false) }
    var anchorBlock by remember(entry.opId, showDiff) { mutableStateOf(0) }
    var anchorOffset by remember(entry.opId, showDiff) { mutableStateOf(0) }
    val canRestore = entry.opKind == "put" && (vm.historyNoteDeleted || !isCurrent)
    EinkScreen {
        EinkTopBar(
            title = "Version ${formatDate(entry.timestamp)}",
            navigation = {
                EinkButton(
                    text = "Back",
                    onClick = { vm.closeHistoryPreview() },
                    modifier = Modifier.testTag("history-preview-back"),
                )
            },
            actions = {
                EinkButton(
                    text = if (showDiff) "Preview" else "Diff",
                    onClick = { showDiff = !showDiff },
                    modifier = Modifier.testTag("history-diff-toggle"),
                )
                if (entry.opKind == "put") {
                    EinkButton(
                        text = when {
                            vm.historyNoteDeleted -> "Resurrect this version"
                            isCurrent -> "Current version"
                            else -> "Restore this version"
                        },
                        onClick = { vm.restoreHistoryEntry(entry.opId) },
                        enabled = canRestore,
                        primary = canRestore,
                        modifier = Modifier.testTag("history-restore"),
                    )
                }
            },
        )
        val build = if (actor.deviceType == "agent") actor.build?.let { clientBuildLabel(it) } else null
        val tags = if (entry.opKind == "put") entry.tags.joinToString(" ") { "#$it" } else ""
        val meta = buildString {
            append(einkHistoryTitle(entry))
            append(" · ")
            append(actor.deviceLabel)
            if (build != null) {
                append(" · ")
                append(build)
            }
            if (tags.isNotEmpty()) {
                append(" · ")
                append(tags)
            }
        }
        Text(
            meta,
            fontSize = 14.sp,
            lineHeight = 19.sp,
            fontWeight = FontWeight.Medium,
            color = Color.Black,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp),
        )
        HorizontalDivider(color = Color.Black, thickness = 1.dp)
        val markdown = when {
            showDiff -> einkHistoryDiffMarkdown(vm.historyDiff(entry))
            entry.opKind == "delete" -> "This version deleted the note."
            entry.body.isBlank() -> "Nothing to read"
            else -> entry.body
        }
        EinkReaderPage(
            markdown = markdown,
            textSizeSp = vm.readerTextSize,
            lineSpacingTenths = vm.readerLineSpacingTenths,
            marginDp = vm.readerMargin,
            anchorBlock = anchorBlock,
            anchorOffset = anchorOffset,
            onAnchorChange = { b, o -> anchorBlock = b; anchorOffset = o },
            modifier = Modifier.weight(1f).fillMaxWidth().testTag("history-preview-body"),
        )
    }
}

@Composable
private fun EinkHistoryList(vm: AppViewModel, page: Int, onPageChange: (Int) -> Unit) {
    val focusRequester = remember { FocusRequester() }
    val keyHandle = remember { EinkPageKeyHandle() }
    val density = LocalDensity.current
    val footerHeight = einkPaginationFooterHeight()
    val rowHeight = einkNoteRowHeight()
    LaunchedEffect(Unit) { runCatching { focusRequester.requestFocus() } }
    EinkScreen(
        modifier = Modifier
            .focusRequester(focusRequester)
            .focusable()
            .onPreviewKeyEvent { event ->
                val dir = einkPageKeyDirection(event, includeSpace = false)
                if (dir == 0) {
                    false
                } else {
                    if (dir > 0) keyHandle.next?.invoke() else keyHandle.prev?.invoke()
                    true
                }
            },
    ) {
        EinkTopBar(
            title = "History",
            navigation = {
                EinkButton(
                    text = "Back",
                    onClick = { vm.closeHistory() },
                    modifier = Modifier.testTag("history-back"),
                )
            },
        )
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val footerPx = with(density) { footerHeight.toPx() }
            val verticalPaddingPx = with(density) { 16.dp.toPx() }
            val rowHeightPx = with(density) { rowHeight.toPx() }
            val spacingPx = with(density) { 8.dp.toPx() }
            val availableHeightPx = (constraints.maxHeight - footerPx - verticalPaddingPx).coerceAtLeast(1f)
            val perPage = maxOf(1, ((availableHeightPx + spacingPx) / (rowHeightPx + spacingPx)).toInt())
            val totalPages = if (vm.historyEntries.isEmpty()) 0 else (vm.historyEntries.size + perPage - 1) / perPage
            val currentPage = page.coerceIn(0, maxOf(0, totalPages - 1))
            keyHandle.prev = if (currentPage > 0) { { onPageChange(currentPage - 1) } } else null
            keyHandle.next = if (currentPage < totalPages - 1) { { onPageChange(currentPage + 1) } } else null
            Column(Modifier.fillMaxSize()) {
                Box(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 8.dp, vertical = 8.dp)) {
                    if (vm.historyEntries.isEmpty()) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text(
                                "No saved versions for this note.",
                                fontSize = 16.sp,
                                lineHeight = 23.sp,
                                fontWeight = FontWeight.Medium,
                                color = Color.Black,
                                textAlign = TextAlign.Center,
                            )
                        }
                    } else {
                        val pageEntries = vm.historyEntries.drop(currentPage * perPage).take(perPage)
                        Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            pageEntries.forEach { entry ->
                                EinkHistoryCard(
                                    entry = entry,
                                    actor = vm.historyActor(entry),
                                    height = rowHeight,
                                    onClick = { vm.previewHistoryEntry(entry.opId) },
                                )
                            }
                        }
                    }
                }
                HorizontalDivider(color = Color.Black, thickness = 1.dp)
                EinkPaginationFooter(
                    pageIndex = currentPage,
                    pageCount = totalPages,
                    height = footerHeight,
                    prevEnabled = currentPage > 0,
                    nextEnabled = currentPage < totalPages - 1,
                    onPrev = { if (currentPage > 0) onPageChange(currentPage - 1) },
                    onNext = { if (currentPage < totalPages - 1) onPageChange(currentPage + 1) },
                    prevTag = "history-prev",
                    nextTag = "history-next",
                    indicatorTag = "history-page",
                )
            }
        }
    }
}

@Composable
fun EinkPublishConfirmDialog(vm: AppViewModel) {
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
    EinkDialogScreen(
        title = "Publish note publicly?",
        message = vm.publishConfirmMessage,
        onBack = { vm.cancelPublishPublic() },
        actions = listOf(
            EinkDialogAction(label = "Cancel", onClick = { vm.cancelPublishPublic() }, testTag = "publish-cancel"),
            EinkDialogAction(
                label = "Publish",
                onClick = { vm.confirmPublishPublic() },
                primary = true,
                enabled = vm.publishCanConfirm,
                testTag = "publish-confirm",
            ),
        ),
        extraContent = {
            if (state != null) {
                Text(
                    "Last published " + formatDate(state.publishedLocallyAt) + " · event " + state.eventId.take(12),
                    fontSize = 13.sp,
                    lineHeight = 18.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    modifier = Modifier.testTag("publish-state-line"),
                )
                EinkButton(
                    text = "View public version",
                    onClick = { openPublicVersion(PublicDocument.shareUrl(state.naddr)) },
                    modifier = Modifier.testTag("publish-view-public"),
                )
                if (comparison != null && comparison.changed) {
                    Text(
                        "Unpublished local changes: " + comparison.changes.joinToString(", ") + ".",
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color.Black,
                        modifier = Modifier.testTag("publish-local-changes"),
                    )
                    EinkButton(
                        text = if (showDiff) "Hide comparison" else "Compare with published version (+" + comparison.addedLines + " / -" + comparison.removedLines + ")",
                        onClick = { showDiff = !showDiff },
                        modifier = Modifier.testTag("publish-diff-toggle"),
                    )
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
                                    fontFamily = FontFamily.Monospace,
                                    fontSize = 12.sp,
                                    lineHeight = 17.sp,
                                    color = Color.Black,
                                    modifier = Modifier.testTag("publish-diff-line"),
                                )
                            }
                            if (comparison.diff.size > 300) {
                                Text(
                                    "… " + (comparison.diff.size - 300) + " more line(s)",
                                    fontSize = 13.sp,
                                    lineHeight = 18.sp,
                                    color = Color.Black,
                                )
                            }
                        }
                    }
                    EinkButton(
                        text = "Load published version into editor",
                        onClick = { vm.loadPublishedVersionIntoEditor() },
                        modifier = Modifier.testTag("publish-load-published"),
                    )
                } else if (comparison != null && !comparison.changed && vm.publishMetaError == null) {
                    Text(
                        "Published version matches this saved note — no local changes.",
                        fontSize = 13.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color.Black,
                        modifier = Modifier.testTag("publish-local-unchanged"),
                    )
                }
                Spacer(Modifier.height(4.dp))
            }
            Text("Details (optional)", fontWeight = FontWeight.Bold, fontSize = 16.sp, lineHeight = 21.sp, color = Color.Black)
            EinkTextField(
                value = vm.publishSummary,
                onValueChange = { vm.updatePublishMetadata(summary = it) },
                label = "Summary",
                placeholder = "Short summary for cards and previews",
                singleLine = false,
                modifier = Modifier.fillMaxWidth(),
                modifierForField = Modifier.testTag("publish-summary"),
            )
            Spacer(Modifier.height(4.dp))
            EinkTextField(
                value = vm.publishCover,
                onValueChange = { vm.updatePublishMetadata(cover = it) },
                label = "Cover image address",
                placeholder = "Hash-addressed Blossom image address",
                singleLine = false,
                textStyle = TextStyle(
                    color = Color.Black,
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Medium,
                ),
                modifier = Modifier.fillMaxWidth(),
                modifierForField = Modifier.testTag("publish-cover"),
            )
            Spacer(Modifier.height(4.dp))
            EinkTextField(
                value = vm.publishLanguage,
                onValueChange = { vm.updatePublishMetadata(language = it) },
                label = "Language",
                placeholder = "en",
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
                modifierForField = Modifier.testTag("publish-language"),
            )
            Text(
                "Two-letter ISO 639-1 code, e.g. en, de, ja. Leave empty to omit language tags.",
                fontSize = 13.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.Medium,
                color = Color.Black,
            )
            val metaError = vm.publishMetaError
            if (metaError != null) {
                Text(
                    metaError,
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    modifier = Modifier.testTag("publish-meta-error"),
                )
            }
            Spacer(Modifier.height(4.dp))
            Text("Images", fontWeight = FontWeight.Bold, fontSize = 16.sp, lineHeight = 21.sp, color = Color.Black)
            if (preview.blossom.isNotEmpty()) {
                Text(
                    preview.blossom.size.toString() + " hash-addressed Blossom image(s) detected.",
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    modifier = Modifier.testTag("publish-image-count"),
                )
                if (preview.servers.isNotEmpty()) {
                    Text(
                        "On publish they are mirrored to your Blossom servers:",
                        fontSize = 13.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color.Black,
                    )
                    for (server in preview.servers) {
                        Text(
                            "· " + server,
                            fontFamily = FontFamily.Monospace,
                            fontSize = 13.sp,
                            lineHeight = 18.sp,
                            color = Color.Black,
                            modifier = Modifier.testTag("publish-image-server"),
                        )
                    }
                } else {
                    Text(
                        "No Blossom servers are configured. The document can still publish, but images are not uploaded or mirrored. Add HTTPS servers in Settings → Media servers (Blossom).",
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color.Black,
                        modifier = Modifier.testTag("publish-image-no-servers"),
                    )
                }
                for ((index, ref) in preview.blossom.withIndex()) {
                    val source = ref.sources.firstOrNull() ?: ""
                    Text(
                        ref.hash.take(12) + "… " + source,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                        lineHeight = 17.sp,
                        color = Color.Black,
                        modifier = Modifier.testTag("publish-image-ref-" + index),
                    )
                }
            }
            if (preview.nonBlossom.isNotEmpty()) {
                Text(
                    preview.nonBlossom.size.toString() + " image reference(s) are not hash-addressed Blossom images. They will not be uploaded, mirrored, or copied to your Blossom servers, and readers show them as inert links.",
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    modifier = Modifier.testTag("publish-nonblossom-warning"),
                )
            }
            if (preview.blossom.isEmpty() && preview.nonBlossom.isEmpty()) {
                Text(
                    "No images detected in the body or cover field.",
                    fontSize = 13.sp,
                    lineHeight = 18.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    modifier = Modifier.testTag("publish-image-none"),
                )
            }
        },
    )
}

@Composable
fun EinkPublishBlockedDialog(vm: AppViewModel) {
    EinkDialogScreen(
        title = "Save your changes before publishing.",
        message = "Save the note first, then publish it publicly.",
        onBack = { vm.dismissPublishBlocked() },
        actions = listOf(
            EinkDialogAction(
                label = "OK",
                onClick = { vm.dismissPublishBlocked() },
                primary = true,
                testTag = "publish-blocked-ok",
            ),
        ),
    )
}

@Composable
fun EinkPublishResultDialog(vm: AppViewModel) {
    val context = LocalContext.current
    val result = vm.publishResult
    if (vm.publishingPublicNote) {
        EinkDialogScreen(
            title = if (vm.publishRetryingFailed) "Retrying failed destinations…" else "Publishing publicly…",
            message = vm.publishBusyMessage,
            onBack = null,
            actions = emptyList(),
            extraContent = {
                Text(
                    vm.publishBusyMessage,
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.Black,
                    modifier = Modifier.testTag("publish-busy"),
                )
                val rows = vm.publishProgressRows
                if (rows.isNotEmpty()) {
                    Spacer(Modifier.height(4.dp))
                    Column(Modifier.fillMaxWidth().testTag("publish-progress-list")) {
                        for (row in rows) {
                            val suffix = when (row.status) {
                                "pending" -> "…"
                                "ok" -> " ✓"
                                else -> " ✗ " + (row.error ?: "failed")
                            }
                            Text(
                                row.label + suffix,
                                fontFamily = FontFamily.Monospace,
                                fontSize = 13.sp,
                                lineHeight = 18.sp,
                                color = Color.Black,
                                modifier = Modifier.testTag("publish-progress-" + row.status),
                            )
                        }
                    }
                }
            },
        )
        return
    }
    if (result == null) return
    if (result.ok) {
        val hasFailedRelays = !result.unchanged && result.relays.any { !it.ok }
        val hasFailedMedia = result.media.any { !it.ok }
        val actions = ArrayList<EinkDialogAction>()
        actions.add(
            EinkDialogAction(
                label = "Copy link",
                onClick = {
                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    cm.setPrimaryClip(ClipData.newPlainText("Share link", result.shareUrl))
                    vm.markShareLinkCopied()
                },
                testTag = "publish-copy-link",
            )
        )
        if (hasFailedRelays || hasFailedMedia) {
            actions.add(
                EinkDialogAction(
                    label = if (hasFailedRelays) "Retry failed relays" else "Retry failed media",
                    onClick = { vm.retryFailedPublishRelays() },
                    testTag = "publish-retry-failed-button",
                )
            )
        }
        actions.add(
            EinkDialogAction(
                label = "Close",
                onClick = { vm.closePublishResult() },
                primary = true,
                testTag = "publish-close",
            )
        )
        val summaryText = if (result.unchanged) {
            "Already published — no changes."
        } else {
            "Published to " + result.okRelayCount + " of " + result.relays.size + " relay(s)."
        }
        EinkDialogScreen(
            title = if (result.unchanged) "Already published" else "Published publicly",
            message = summaryText,
            onBack = { vm.closePublishResult() },
            actions = actions,
            extraContent = {
                if (result.unchanged) {
                    Text(
                        "Already published — no changes.",
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        color = Color.Black,
                        modifier = Modifier.testTag("publish-unchanged"),
                    )
                    Spacer(Modifier.height(4.dp))
                }
                Column(Modifier.fillMaxWidth().testTag("publish-relay-list")) {
                    for (outcome in result.relays) {
                        Text(
                            outcome.relay + if (outcome.ok) " ✓" else " ✗ " + (outcome.error ?: "failed"),
                            fontSize = 14.sp,
                            lineHeight = 19.sp,
                            color = Color.Black,
                        )
                    }
                }
                if (result.media.isNotEmpty()) {
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "Media destinations (" + result.media.size + ")",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color.Black,
                    )
                    Column(Modifier.fillMaxWidth().testTag("publish-media-list")) {
                        for (outcome in result.media) {
                            val tag = if (outcome.ok) "publish-media-ok" else "publish-media-fail"
                            val suffix = if (outcome.ok) " ✓" else " ✗ " + (outcome.error ?: "failed")
                            Text(
                                outcome.server + " " + outcome.sha256.take(12) + suffix,
                                fontFamily = FontFamily.Monospace,
                                fontSize = 13.sp,
                                lineHeight = 18.sp,
                                color = Color.Black,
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
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        color = Color.Black,
                        modifier = Modifier.testTag("publish-gap-hint"),
                    )
                }
                Spacer(Modifier.height(8.dp))
                Text("Share link", fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Color.Black)
                Text(
                    result.shareUrl,
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    color = Color.Black,
                    modifier = Modifier.testTag("publish-share-url"),
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    "naddr: " + wrapLongToken(result.naddr),
                    fontFamily = FontFamily.Monospace,
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    color = Color.Black,
                    modifier = Modifier.testTag("publish-naddr"),
                )
                Text(
                    "event: " + wrapLongToken(result.eventId),
                    fontFamily = FontFamily.Monospace,
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    color = Color.Black,
                    modifier = Modifier.testTag("publish-event-id"),
                )
                val retryError = vm.publishRetryError
                if (retryError != null) {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        retryError,
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        color = Color.Black,
                        modifier = Modifier.testTag("publish-retry-error"),
                    )
                }
            },
        )
    } else {
        EinkDialogScreen(
            title = "Couldn't publish",
            message = result.message,
            onBack = { vm.closePublishResult() },
            actions = listOf(
                EinkDialogAction(label = "Close", onClick = { vm.closePublishResult() }, testTag = "publish-close"),
                EinkDialogAction(
                    label = "Try again",
                    onClick = { vm.retryPublishPublic() },
                    primary = true,
                    testTag = "publish-retry",
                ),
            ),
            extraContent = {
                if (result.relays.isNotEmpty()) {
                    Column(Modifier.fillMaxWidth().testTag("publish-relay-list")) {
                        for (outcome in result.relays) {
                            Text(
                                outcome.relay + if (outcome.ok) " ✓" else " ✗ " + (outcome.error ?: "failed"),
                                fontSize = 14.sp,
                                lineHeight = 19.sp,
                                color = Color.Black,
                            )
                        }
                    }
                }
                if (result.media.isNotEmpty()) {
                    Spacer(Modifier.height(6.dp))
                    Column(Modifier.fillMaxWidth().testTag("publish-media-list")) {
                        for (outcome in result.media) {
                            val tag = if (outcome.ok) "publish-media-ok" else "publish-media-fail"
                            val suffix = if (outcome.ok) " ✓" else " ✗ " + (outcome.error ?: "failed")
                            Text(
                                outcome.server + " " + outcome.sha256.take(12) + suffix,
                                fontFamily = FontFamily.Monospace,
                                fontSize = 13.sp,
                                lineHeight = 18.sp,
                                color = Color.Black,
                                modifier = Modifier.testTag(tag),
                            )
                        }
                    }
                }
            },
        )
    }
}

@Composable
private fun EinkHistoryCard(entry: NoteHistoryEntry, actor: DeviceActor, height: Dp, onClick: () -> Unit) {
    val shape = RoundedCornerShape(4.dp)
    val interaction = remember { MutableInteractionSource() }
    Box(
        Modifier
            .fillMaxWidth()
            .height(height)
            .background(Color.White, shape)
            .border(2.dp, Color.Black, shape)
            .clickable(indication = null, interactionSource = interaction, onClick = onClick)
            .testTag("history-version-${entry.opId}")
            .padding(horizontal = 12.dp, vertical = 10.dp)
    ) {
        Column(Modifier.fillMaxSize()) {
            Text(
                einkHistoryTitle(entry) + if (entry.isCurrent) " · Current" else " · Superseded",
                fontWeight = FontWeight.Bold,
                fontSize = 18.sp,
                lineHeight = 22.sp,
                color = Color.Black,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(2.dp))
            Text(
                "${actor.deviceLabel} · ${einkHistoryActionLabel(entry)} · ${formatDate(entry.timestamp)}",
                fontSize = 14.sp,
                lineHeight = 18.sp,
                fontWeight = if (entry.isCurrent) FontWeight.Bold else FontWeight.Normal,
                color = Color.Black,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.testTag("history-actor-${entry.opId}"),
            )
        }
    }
}
