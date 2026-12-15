# Notixer

Notixer is an offline-first notes and knowledge management app for Android, Linux and Windows. It combines handwriting, PDF annotations, Markdown, quick to-dos and study tools, with optional self-hosted end-to-end encrypted sync.

**Platforms:** Android 8 or later (API 26), Debian 13 (amd64), and Windows (x64).

> [!NOTE]
> This project was developed with AI assistance. Review the code, features and configuration before relying on it for production use. Keep external backups of important notes.

## Library and workspace

- Create multipage notebooks with blank, ruled or grid paper; import PDFs; create Markdown text notes and checklists.
- **Today** is the start page. Resume reading, check due tasks, start a focus timer, study or open today's journal. Use **Customize Today** to reorder or hide sections on this device.
- Use **+** on phones or **New** on wide screens to create a file or import one. On the expanded navigation rail, **Pin folders** adds shortcuts to project folders. **Files** holds folders, tags, the Inbox and Trash. Use the title filter to narrow the visible list or use **Search** (**Ctrl+Shift+K**) to search content across the library. **Ctrl+K** opens the quick switcher for recent files and common commands.
- Select **To-do list** as the file type to open a dedicated task editor. Type a task and press Enter or tap **Add task**. These checkboxes also appear in **Tasks → All tasks**. Use **File menu → Export as Notixer file (.noter)** to export the list as a `.noter` file.
- Use **Select files** next to the title search, or long-press a list row or grid card. Select different file types together and move them to a folder or to Trash. **Select all visible files** respects the current filters.
- Keep several documents open in tabs. Hide or show the tab strip without closing documents or losing their state. Use the restore button or **Ctrl+Alt+T**.
- Open two views side by side or stacked, including two views of the same note. Each view keeps its own navigation position.
- The workspace uses bottom navigation on small displays and a navigation rail when there is room. The rail can collapse on wide displays. Inside a document, **Hide toolbars** gives the page more space.

## Handwriting and PDF editing

- Draw using a pressure-sensitive stylus, a desktop mouse, or optional finger drawing. Hold the stylus side button to erase temporarily, then release it to return to the selected tool.
- **Read** puts search, page navigation, bookmarks and zoom within reach. Use **Draw** for pen, highlighter, eraser, lasso and presets. **Pages** opens page management and templates. Export and file organization are in **File menu**.
- Use three customizable pen presets, a freehand highlighter, straight strokes, fixed or pressure-sensitive widths, point erasing and whole-stroke erasing.
- Open **Tool settings** to change color, stroke width, opacity, pressure behavior, eraser diameter and eraser mode. Eraser diameter is independent of pen width and also applies to the stylus side button.
- Use the lasso to select handwriting and PDF annotations together. Drag inside the selection to move it, use corner or edge grips to resize, and use the rotation grip to rotate. Each completed gesture is one undo step; cancelled gestures preserve the original content. **Transform selection** also accepts exact scale and angle values.
- Insert text and PNG/JPEG images. Select PDF text and highlight, underline or strike it through.
- Use bookmarks, PDF outlines, full-text PDF search, page duplication/reordering/copying, and custom page templates.
- Single-page view fits an unzoomed page initially. A manually chosen zoom is retained when moving to the next or previous page. Mouse/trackpad scrolling stays within the active page; use page controls or a horizontal touch swipe at fit zoom to change pages.
- The writing magnifier provides a second view over the original page.

Open **More → Settings → Keyboard shortcuts** to change tool and navigation bindings. The defaults are **Ctrl+Alt+D** for the pen, **Ctrl+Alt+H** for the highlighter, **Ctrl+Alt+E** for the eraser, and **Ctrl+Page Down / Page Up** for the next or previous page. Tooltips show the assigned keys.

## Markdown

- In **Edit**, choose **Mermaid diagram** beside **Code block**. Pick a template or type Mermaid in the live editor, then press the check mark. To edit an existing diagram with a live preview, select the entire fenced block first. Closing the editor cancels the change.
- In **Read**, tap a diagram for fullscreen pan and zoom. Rendering runs offline with [mermaid_flutter](https://pub.dev/packages/mermaid_flutter). Source stays in ordinary Markdown. Large diagrams are laid out in a cancellable background worker using approximate font metrics. Tap **Render diagram** to retry after cancellation. Syntax support may differ from Mermaid.js.

```mermaid
flowchart LR
  A[Write] --> B[Review]
  B --> C[Publish]
```

- Switch between editable CommonMark/GFM source and a formatted reading view with interactive checklists.
- Use **Edit** to update the title or source. Links to Markdown notes open **Read**, including links to headings. Checklist boxes remain interactive in the formatted view.
- **Tab** inserts four spaces, or indents all selected lines. **Shift+Tab** removes one indentation level. Selection direction and existing line endings are preserved.
- In both source and formatted Markdown views, **Ctrl+Plus**, **Ctrl+Minus**, and **Ctrl+0** enlarge, reduce or reset the font. Number-pad equivalents and Cmd shortcuts are supported. Toolbar controls offer the same actions. The formatted view also supports two-finger pinch zoom. Each view retains its own zoom level; zoom does not change note contents.
- Insert inline code or fenced code blocks. The code-block action safely wraps selections that already contain backticks.
- Use **Insert link** to link entire files, headings in this note or another Markdown note, or a specific PDF page. Examples: `[Section](#study-plan)`, `[Other section](notes.md#study-plan)`, `[PDF page](reference.pdf#page=12)`. PDF page numbers start at 1. Duplicate heading names receive suffixes such as `-1`.
- Open **Graph view** from **Search → Graph view** or the Markdown editor's **File menu**. Pan and zoom connections between files, search to highlight names, tap a file to open it, or tap a tag to focus its files. Search and graph options are available from the app bar; **Show tags** in **Graph options** toggles tag nodes. Multiple heading/page links to one file share a single connection; external links and embedded images are excluded.
- Assign tags through **Folders and tags** in a file's library menu or the Markdown editor's **File menu**. Tag names are matched without case differences. Automatic backlinks remain available in Markdown notes.
- Embed local PNG/JPEG/WebP/GIF images and attach local audio/video files. On Android, the image/media attachment menu can take a photo, record video or record a voice message. Import/export individual `.md` files or linked collections as ZIP archives. External images are not downloaded automatically.

## Search, tasks and journal

- **Search** searches Markdown content and PDF text with snippets. Results open at the matching source line or PDF page. Combine text, file type, folder, tag, date and task-status filters, then save them as a view. Open **More → Saved views** to switch between saved results. **Files** and **Search** can filter creation or modification dates by day or inclusive date range. Results appear while files are processed in the background. Cancelling keeps the results collected so far. A rebuildable local index reuses extracted text and checklist positions for unchanged files. PDF text search uses embedded text layers and warns when a file has more than 50 matches.
- **Tasks** shows open quick to-dos and unchecked Markdown checkboxes, including journal entries. Tap a checklist task to open its source line, or check it off directly.
- Switch between **List** and **Board** in **Tasks**. Filter by project and move the same tasks between **Planned**, **In progress**, and **Done**. Drag cards on wide screens or use **Task actions**. Starting the focus timer moves a task into progress. Moving it back to Planned pauses the timer, and completing a task keeps the time already tracked.
- Use **Create → Quick to-do** to add an item under **Tasks → Unsorted**. Expand **Project and due date** to plan it while adding it. The default shortcut is **Ctrl+Alt+N**. Earlier quick to-dos stored as single-checkbox files are copied into the collection with their status, project and due date. Their original files move to local Trash. Quick to-do files with custom content are kept in the library.
- In **Tasks**, use **Today**, **Unsorted**, **Projects**, **All tasks**, or **Completed**. Open the focus timer with the play button and choose **Stopwatch** or **Countdown** before starting. Both modes save working time to the task and continue outside the focus view. When the countdown ends, work time continues to accumulate until you pause or stop it. The task row shows the total. Open **Plan to-do** to edit a quick to-do, assign it to a project folder or set a due date. **Today** shows open to-dos due today or overdue, with the oldest due dates first. Checklists in other notes appear in **All tasks**.
- **Journal** (under **More** on phones) marks days with entries in a monthly calendar. Open a marked day in formatted Markdown and go back to the same month. **Create journal page** opens the selected day for editing without requiring any text. **Add entry** appends a time-stamped entry to the selected day and creates its Markdown note on first save. Under **Journal template**, choose a template or edit its Markdown and preview it. Templates apply when saving a new day. Journal notes participate in search, links, tags, backups and sync.
- **More → Templates** creates, edits and deletes reusable Markdown text templates. Supported placeholders are `{{date}}` (YYYY-MM-DD), `{{weekday}}`, `{{year}}` and `{{title}}`. A Markdown note's menu can save its source as a template or insert a rendered template at the cursor. Journal templates are chosen from the same collection; image attachments are not copied into text templates.
- **Files → Inbox** lists quick captures. Use **Create → Capture to Inbox** to save text or Markdown before organizing it with folders and tags. Android's Share sheet accepts shared text and URLs into the same capture dialog.
- **Files → Tags** renames tags, merges them case-insensitively, or removes a tag from every file. Corresponding saved-view filters are updated too.

Type `[[` in Markdown source for file suggestions, or `[[File title#` / `[[#` for heading suggestions. Arrow keys select, Enter inserts, and Escape dismisses suggestions. Completion inserts standard relative Markdown links, which remain stable when titles change. Literal `[[Title]]`, `[[Title#Heading]]` and `[[Title|Label]]` also render as wiki links, resolving only unique file titles; code examples stay literal. Literal title links need an unambiguous current title.

Use **Outline** in a Markdown note's menu to jump to a heading. Opening the graph from a note starts a **Local graph** showing its direct connections; switch to the full graph or choose another focus file. Select PDF text and choose **Create linked source note** to capture the quotation in Markdown with a return link to its page and searchable passage.

### Library backups

**More → Backups and recovery** creates complete checksummed snapshots of notes (including ink, attachments, tags and study state), Markdown templates, saved views and PDF templates. Automatic backups are enabled by default: while the app is running, a first check occurs after 30 seconds and further checks every 15 minutes, saving only changed nonempty libraries. The latest seven snapshots are retained locally, and the backup screen reports the last automatic result. Automatic scheduling is not an Android background service.

Export snapshots to separate storage through the system save dialog. Local snapshots alone do not protect against device loss. Restore validates archive paths, checksums and notebook payloads before importing, then adds namespaced copies; existing notes remain intact and relative links within the restored collection keep working. Templates and views are merged. Library backups are limited to 512 MB; credentials and sync secrets are excluded. Saved views, text templates and journal preferences also participate in full-library sync.

## Study covers and spaced repetition

Draw rectangular covers over questions or answers, then reveal them in study mode.

**Study today** gathers new and due covers from local notes. Reveal an answer before rating it:

| Rating | Next review |
| --- | --- |
| Forgot | 10 minutes |
| Unsure | 1 day |
| Remembered | Double the previous interval, starting at 1 day, up to 180 days |

After a successful save, reviewing advances to the next due cover. The global study queue can continue into another note. If saving fails, the current review stays open so you can retry. Assessments are stored locally and merged during sync; revealed answers are private to each view.

## Flashcards

- Choose **New file → Flashcard deck**, then add a Basic, Reverse, or Cloze learning item. A Reverse item creates two independently scheduled cards. Cloze gaps with the same number are revealed together, for example `{{c1::Rome::city}}` and `{{c1::Italy}}`.
- **Study** (under **More** on phones) combines due flashcards and PDF study covers. **Free study** shuffles active flashcards without recording ratings or changing their schedule. During a scheduled session, briefly delayed **Again** and **Hard** cards can return after the other due items. In **Settings → Study & Flashcards**, save reusable profiles and set the default for new decks on this device. Each rating can use FSRS or a custom interval in minutes, hours, or days. Apply a saved profile to an existing deck or edit that deck's settings. Changes apply to future ratings, and earlier ratings retain their parameters. Card actions can pause, resume, or explicitly reset a single schedule.
- Select text in a PDF or Markdown source and choose **Create flashcard**. The resulting card keeps its content and can link to the original document. **Search** finds flashcard fields and opens the matching item in its deck.
- Use **Flashcard file actions** to import or export UTF-8 CSV and TSV or exchange Anki decks. The Anki importer supports Legacy and current packages with Basic, Reverse and Cloze fields and recognized local images and audio. It previews the source decks and imports the selection into the open deck. The legacy Anki export carries supported card content, tags and attached media. Use `.noter` to retain review history, scheduling options and Notixer source links.

Flashcard reviews are stored as replayable events. Parallel reviews merge during library sync, and editing card content on one device can coexist with rating it on another. Older Notixer versions can store the native deck as Markdown. Update all devices before editing or reviewing synced decks to use the flashcard conflict handling.

Run `flutter test test/flashcard_benchmark_test.dart` to measure a 10,000-card archive with 1,000 ratings and deduplicated image attachments. The benchmark reports encode, decode and queue preparation times on the machine running the test.

## Templates

Save a page or an entire notebook as a local template. Cornell notes, Meeting and Weekly planner are included as starter templates. Each use creates an independent copy without folder, tags or study progress. Custom templates participate in full-library sync. Built-in starter templates are supplied with the app on every device.

## Saving, export and recovery

- Changes are saved atomically. **Ctrl+S** saves manually; **Ctrl+Z** and **Ctrl+Shift+Z** undo and redo.
- Export PDFs with or without study covers. Export complete `.noter` backups containing the document, handwriting, images, covers, tags, folder name and study history.
- Deleted notes first go to local trash. Use **Empty trash** to permanently remove the listed entries and their local version histories after confirming. Previous versions are kept in bounded local history (at most 20 versions / 512 MiB per note). Restoring creates a new note. Trash and local history do not replace external backups.
- Linux app data stays at `~/.local/share/de.noter.noter/notebooks/`. Android uses private app storage. Export `.noter` backups before uninstalling or changing devices.
- Limits: document import 256 MB; image import 32 MB; Markdown source 4 MiB; text notes with attachments 64 MiB; ZIP import/export 128 MiB / 1,000 files. Password-protected PDFs, OCR and handwriting recognition are not supported.
- The English-language update preserves existing storage paths, JSON keys, archive versions and legacy PDF study-cover identifiers. Existing note titles, folder names, tags, saved preset names and note contents are user data and are not translated automatically.

## Workspace and PDF customization

Use **More → Settings** to search for controls, choose an interface size, adjust text size, set an accent color or turn on AMOLED black for dark mode. The stylus, balanced and touch presets set the interface and PDF toolbar sizes together. The PDF size can also be changed separately. In the PDF overflow menu select **Customize toolbar** to drag, star or hide tools. Swipe from the overflow button to switch open documents.

Files supports Recent, Favorites and Pinned filters alongside the existing folder and file-type filters. In **Manage folders**, click the folder icon to style it. Use slash-separated folder names for breadcrumbs. Each folder remains independent when renamed or deleted.

## Optional end-to-end encrypted sync

Notixer works completely offline. Local documents remain accessible during sync. Open documents are deferred until a later sync. With automatic sync enabled, connection failures trigger a retry after one minute while Notixer is running. The pending list tracks files queued in this session. Transfer volume counts request and response payloads, including retries, and excludes HTTP headers. The cloud button can connect a self-hosted Notixer server running Rust/Loco and PostgreSQL with Docker Compose.

- During manual or automatic sync, use the stop icon (**Cancel sync**) in the workspace or Sync settings to interrupt network requests and queued sync work. Local writes already in progress finish safely. Completed transfers remain in place. Use **Sync now** to reconcile changes when the connection returns. Automatic sync remains enabled if previously selected.
- Note contents, titles, tags, folder names and study history are encrypted on the device. The recovery key stays on your devices. Without the key or a configured device, server data cannot be recovered.
- Concurrent document/template edits become conflict copies. Full-library sync includes quick to-dos, custom PDF and Markdown templates, journal settings, saved views, empty folders, pen presets, drawing choices, reading positions, keyboard shortcuts and persistent sidebar/Markdown zoom preferences. Update all connected devices before syncing keyboard shortcuts. Independent settings merge per key; concurrent values are preserved in visible settings conflict notes. Account credentials, OS permissions, local trash, local version history and automatic backup files remain device-specific. Selecting one note still syncs only that note.
- Quick to-do backups and sync include completed items. Sync merges separate to-dos by ID. Update the app on each connected device before syncing the new collection.
- See [Self-hosted sync server](docs/sync-server.md) for setup and operation.

See the [workspace walkthrough and acceptance checklist](docs/workspace.md) for a seeded interactive preview, the location of existing actions and the device test matrix.

## Install and build

Download Android APKs, Debian packages, Windows ZIPs and checksums from [GitHub Releases](https://github.com/Notixer-DE/Notixer/releases/latest).

Use Flutter **3.44.0** / Dart **3.12**:

```sh
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test tools
flutter analyze
flutter test
# Optional dashboard behavior checks (Node.js):
node tools/test-admin-ui.cjs
```

### Android

Requires Java 21 and Android SDK 36:

```sh
flutter build apk --release
# Or package the APK under dist/:
bash tools/build-android.sh
```

The packaging script writes `dist/notixer_<version>_preview.apk`. The release APK retains the Android application ID so existing installations can update in place.

### Debian 13 (amd64)

```sh
sudo apt-get install clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libstdc++-14-dev
bash tools/build-deb.sh
sudo apt install ./dist/notixer_2.0.0_amd64.deb
```

Installing the `notixer` package replaces the previous `noter` package and keeps the existing notebooks. Launch it from the app menu or run `notixer`.

### Windows (x64)

Generate the Windows runner from a clean checkout.

```powershell
./tools/generate-windows-runner.ps1
flutter pub get --enforce-lockfile
flutter build windows --release --no-pub
```

The runner builds `build/windows/x64/runner/Release/notixer.exe`.

### Performance probes

```sh
python3 tools/performance.py
python3 tools/ink_performance.py
python3 tools/markdown_scroll.py
```

These are headless CPU/event-loop probes, not device GPU or frame-rate guarantees. See the [UX and code audit](docs/ux-code-audit.md) for the scope, changes and remaining limitations of the English-language overhaul.

Desktop library and Markdown navigation sidebars can be hidden and restored using the sidebar button. The PDF page overview has its own toggle.


### Media library

Choose **Create → New file → Add media** to add images, videos or audio to the current folder and tag filter. Existing files can be imported on Android, Windows and Linux. Android additionally provides **Take photo**, **Record video** and **Record voice message**. Microphone access is requested only when recording starts. Cancel discards the recording; **Stop and add** stores it. Recording stops when the app enters the background, and is limited to ten minutes. Failed saves retain the pending import with a retry action. **Recover captured media** exposes captures left unfinished by a camera/app restart; imports can be retried or discarded.

Images open in a zoomable viewer. Android plays voice/audio in the app with pause and seek controls and opens video in an in-app system player. Windows/Linux use the installed default media player. Format and codec support are device-dependent. Supported containers are PNG/JPEG/WebP/GIF, MP4/MOV/WebM, and M4A/MP3/WAV/Ogg/AAC/FLAC. Library media is limited to 128 MB per file; Markdown attachments are limited to 32 MB each and 64 MB per note. Markdown uses portable image syntax and ordinary audio/video attachment links; clicking an attachment opens its viewer/player. ZIP collection export includes referenced attachments and linked standalone media.

Media is stored in version-5 notebook archives and participates in tags, folders, sync, backups, history and trash recovery. Existing PDF/Markdown archives retain their previous formats. Update every connected device to a media-aware version before using the expanded library sync.

Sync reuses local winners instead of downloading unchanged payloads, transfers up to four encrypted blocks concurrently, validates and reuses downloaded blocks, and shares one revision-list snapshot across the document and preference phases. Attachment archives have deterministic timestamps so unchanged source/attachments do not create false revisions. Automatic preference sync checks a local fingerprint before processing payloads or discovering revisions; explicit full sync always checks remote changes.

## License

Copyright (c) 2026 Notixer-DE.

Notixer is licensed under the [GNU General Public License, version 3 only (GPL-3.0-only)](LICENSE). Third-party components retain their respective licenses. Versions previously released under the MIT License remain available under their original license.

Open **Settings → Open-source licenses** to read the project and dependency notices offline. Release notes link to the exact source commit, including the build scripts used for that release.
