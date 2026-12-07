# Changelog

## 2.12.6 — Stability and export review (local candidate)

- Reserve layout space for processing-pressure notices, keeping both actions visible in compact windows.
- Expose TXT/SRT export directly in the transcript workspace, inspector and File menu; save beside the project by default with collision protection, preserve Save As, show saved paths and reveal exported files in Finder. Preserve raw files, edits and original subtitle timing.
- Flag suspicious counting, repetition and adjacent near-duplicate short segments for listening review only; never remove or replace text automatically.

## 2.12.5 — Consistent processing controls

- Reuse the full-width enhancement segmented control for processing profiles, with equal-sized buttons and matching selection styling.
- Localize model-loading acceleration guidance for internal, external and unavailable/unknown model locations. Avoid redundant caching of internal models without changing the saved preference for external models.

## 2.12.4 — Responsive processing and model startup

- Keep start, pause and stop controls exclusively in the processing inspector, even while the inspector is hidden.
- Add Gentle, Balanced and Fast CPU scheduling profiles, changeable at chunk boundaries; offer Gentle on actual macOS memory or thermal pressure. Metal and model accuracy settings remain unchanged.
- Show real verification progress and a distinct model-loading stage. Prepare the first raw chunk concurrently with engine initialization. Optional one-model SSD cache retains SHA-256 verification, preserves external originals and reserves 10 GiB of internal free space.

## 2.12.3 — Contextual search and smart scrolling

- Pin transcript search above sidebar navigation; retain surrounding transcript text and highlight each occurrence in both reading modes. Navigate matches with previous/next and keyboard shortcuts.
- Add a floating return-to-latest control and suspend automatic scrolling during manual reading or search. Preserve independent review filters.
- No changes to models, engine, or project format.

## 2.12.2 — Zero-duration segment playback

- Recover a bounded estimated listening range for raw segments with equal start/end timestamps, using nearby boundaries, a 30-second cap and a five-second fallback. Clamp to the recording and support end-of-file preview.
- Keep row and editor playback controls enabled for these records and select only one active segment when timestamps overlap. Label inferred listening ranges explicitly; preserve raw transcript timestamps, words, exports and review calculations.
- Add regression coverage for equal timestamps, overlapping segments and actual SwiftUI button clicks through isolated local mouse events.

## 2.12.1 — Shared playback and workspace notifications

- Synchronize the main and in-editor playback controls with a single AVPlayer clock and playback intent. Pause/resume from the current position when the main player is inside the edited segment; the mini-player can take over from elsewhere.
- Keep main-player seeking on the entire recording, and mini-player seeking within the edited segment. Guard asynchronous seeks with a generation so stale completions cannot override newer commands. Preserve configurable rewind, segment loop and keyboard controls.
- Dock in-app notices at the lower sidebar-adjacent corner (right in Persian, left in English), above the playback area; preserve error priority, manual dismissal, retry and transient timeouts.
- No changes to the speech engine, project format or local correction database.

## 2.12.0 — Adaptive Engine V2

- Migrate local correction memory into transactional SQLite records; keep the legacy JSON unchanged. Remove the fixed rule, observation and per-rule evidence count caps (the in-memory working set still scales with data size).
- Add explicit project domains, review-weighted ranking, conservative Persian spelling/phonetic matching with two reviewed contextual examples, and accept/dismiss/reversal feedback. Never auto-replace text.
- Add a collapsible learning dashboard and held-out project evaluation with proposal precision/recall, simulated WER and CER; report known overlap and do not train on the selected evaluation file. Scores are not calibrated probabilities.

## 2.11.0 — Adaptive corrections and timed word selection

- Select a uniquely aligned word or phrase in the native editor when clicking its original timestamp, and pause at its audio position. Safely decline ambiguous or deleted matches.
- Local incremental nearest-neighbour correction model trained on saved edits, using hashed positional context features. Rank suggestions and resolve learned conflicts only with sufficient independent contextual evidence; retain explicit user approval. Existing rules remain compatible; no acoustic model retraining.

## 2.10.2 — Follow original word timing

- Expand or collapse original word timestamps, with a persistent display preference. Follow the active word horizontally while playing or seeking, and keep the last scroll position through silence.
- Use the application typeface for localized word timestamps and preserve original timing data. No changes to the transcription engine or correction-learning behavior.

## 2.10.1 — Save and next, recent project management

- Save and edit the next chronological non-excluded segment, with playback from its start. Never advance on save failure; approval remains independent.
- Show full project paths, Finder reveal and confirmed Move to Trash for recent projects. Only the project file is trashed; media and exports are preserved. Missing entries can be removed from the recent list.

## 2.10.0 — Project workspace and scalable correction library

- Paginate correction cards (24 per page), with search and filtering across the entire library.
- Wider, redesigned sidebar with persistent project search and compact review metrics across pages.
- Playback keyboard controls: Option+Space and Option+Left/Right inside the editor; plain keys on workspace focus.
- Welcome workspace with recent saved projects, bounded local discovery in output folders, and media/project import actions. No automatic opening or changes to existing projects.

## 2.9.4 — In-editor player and focused sidebar

- Move undo and redo next to the editor header. Add a shared-player segment scrubber with elapsed/total time and configurable 0–30 second outside-click rewind (default 5), persisted locally.
- Ask for confirmation before restoring original text or excluding a segment; original audio and raw text remain intact.
- Move transcript search to the sidebar and show compact review progress there when the central review timeline is collapsed or hidden.

## 2.9.3 — Editor history and streamlined toolbar

- Per-edit-session undo/redo with Ctrl+Z/Y, Cmd+Z/Shift+Z and visible controls, including dictionary replacements. Keep the last 200 changes in memory.
- Normalize Persian search variants, highlight results, keep editing records visible and clear the query after saving a changed segment while preserving compatible status filters.
- Collapse suggestions by default; use shared styled popovers for Jump and Export, remove redundant View dropdown, and unify the workspace header controls.

## 2.9.2 — Editor controls and replacement suggestions

- Unify pause, resume with five-second rewind, and loop controls using the same button style. Resume is unavailable when click-to-pause is off.
- Show a dedicated suggestion panel with match counts and explicit one-occurrence replacement, including repeated phrases and Persian/Arabic character and whitespace variants. Conflicting rules remain suppressed; no automatic changes.

## 2.9.1 — Compact correction dictionary

- Replace full-width phrase rows with a responsive one-to-four-column card grid. Keep original and replacement readable, with compact enable/edit/delete controls and source/evidence status.
- Collapse learning settings and the add form by default to prioritize browsing.
- Edit existing phrases in a dedicated sheet without scrolling to the add form or losing search/filter position. Preserve RTL/LTR, dictionary data and learning behavior.

## 2.9.0 — Correction learning and unified workspace

- Learn independent short phrase substitutions after successful project autosave, without requiring approval. Recover earlier saved edits when a project opens or on request. Replace earlier observations when an edit changes; deduplicate examples and preserve original text.
- Redesign the local correction dictionary with native RTL/LTR inputs, metrics, search, filters, sorting, manual add/edit, enable/disable, delete confirmation and separate learning/suggestion switches. Suggestions remain opt-in per replacement.
- Use full available workspace width and consistent studio padding across models, corrections, settings, monitoring and about pages.
- Preserve v1 dictionary and project compatibility. The learner is local and rule-based, not neural retraining; this release does not add Shenava.

## 2.8.6 — Smart review and local correction dictionary

- Optional outside-click resume rewinds up to five seconds inside the current segment; explicit playback actions take precedence.
- Experimental original-word timing from Whisper token timestamps, clickable playback anchors and active-word highlighting. Older projects remain compatible and missing estimates are not fabricated.
- Local incremental phrase learner from approved edits, suggestions applied only on request, and bilingual dictionary management with add, search, disable and delete. Conflicting rules are suppressed. No neural retraining or cloud service.

## 2.8.5 — Pause on editor click

- Pause playback when clicking within an active segment text editor, then resume at the paused position with the segment play button.
- Add a persistent, optional pause-on-click control next to loop-while-editing. Automatic focus and text redraws never pause playback.
- Preserve the selected text, segment boundary and editing session; no project format changes.

## 2.8.4 — Focused review workspace

- Collapse completed transcription metrics into a small header control, with one-click restore. Active and failed processing always remain visible.
- Remove the full-width start/restart action when the processing inspector is closed; keep active stop and model setup cancellation reachable.
- Collapse or restore review filters, progress and search while preserving the editing session, selected filters and text. Main transcript actions remain available.

## 2.8.3 — Review progress timeline

- Show reviewed, remaining committed speech, edited and total speech durations, and a live review percentage.
- Add a collapsible, clickable full-audio timeline with status colors, current position, hover details and first/next unreviewed navigation.
- Count overlapping committed intervals once, distinguish editing from approval, count excluded speech as reviewed, and omit silence/untranscribed time from the percentage.
- Preserve project format and existing review state.

## 2.8.2 — Continuous transcript direction fix

- Replace long selectable SwiftUI text with a native, read-only TextKit transcript reader with explicit RTL/LTR paragraphs.
- Preserve mixed Persian/Latin letters, digits and punctuation in logical order, full-width wrapping, selection and copy; no changes to project text or exports.
- Preserve scroll and selection when newly committed segments arrive, and keep search/filter/exclusion behavior.

## 2.8.1 — Transcript editor and playback patch

- Synchronize native TextKit document and viewport widths, fix clipping of long Persian/mixed RTL text, and use the full card width for editing.
- Redesign edit actions and transport controls with responsive compact layouts.
- Toggle repeat while editing; disabling it stops at the current segment boundary without closing the editor. Preference is saved locally.
- Reuse the native project choice popover for six playback speeds, including an exact 1.25× label.
- Suppress transient success/info notices only in publication screenshot mode; normal notifications and errors remain unchanged.

## 2.8.0 — Neural audio enhancement and redesigned comparison

- Optional DeepFilterNet 3 neural denoising and experimental Hybrid engine, with the original Native DSP retained.
- Official pinned ARM64 worker, embedded model, local 48 kHz processing, compensated delay and conversion to 16 kHz for Whisper.
- Full-width native engine dropdown, equally sized strength segments, grouped additional settings and redesigned A/B comparison dialog.
- Engine settings persist with projects; legacy projects remain compatible. No Python, Rust toolchain or network needed at inference.
- Local tests cover native regression, 20 project validation checks, actual A/B recognition/playback/cancellation, stereo AAC across a 60-second chunk boundary, TXT/SRT and signed packaging. Persian accuracy and multi-hour tests are not established.

## 2.7.0 — Persian models and optional speech enhancement
- Nine registered models: three original general models and six Persian-specialized variants; checksum-pinned sources, automatic native conversion/quantization, resumable downloads and multiple model folders.
- Optional native DSP enhancement: gentle/balanced/strong noise reduction, speech clarity, volume normalization and click suppression. Compare original and enhanced audio/transcripts in a selectable 15/30/60-second sample.
- Store pipeline and engine version with enhanced projects (schema 2), preserve original timing and resume at committed checkpoints; legacy projects use Simple mode.
- Review toolbar, visible status filters, RTL search, collapsible synchronized caption above playback and compact layout.
- Repair invalid model UTF-8 bytes with visible replacement markers; report engine errors without discarding committed text.
- Tested local inference, automatic preparation, real resumed transfer, A/B playback/cancellation, stop/reopen/resume, MP4 with nonzero start and a Persian speech sample. Further accuracy/RAM benchmarks and neural denoising remain open.

## 2.6.0 — Self-contained native runtime
- Replace Python transcription and downloader orchestration with bundled Swift runtime, AVFoundation PCM decoding, and CryptoKit SHA-256 verification.
- Preserve 60-second committed chunks, resume, raw outputs, editor and waveform. No manual runtime installation.
- Validate native WAV/MP3/M4A/MP4 processing, real resumed model transfer and dependency linkage. Clean-mac acceptance test remains open; FFmpeg-only formats are not guaranteed.

## 2.5.5 — Native transcript editing direction
- Explicit right-to-left Persian paragraph direction and right alignment independent of interface language; native left-to-right editing for English.
- Deselect via X or Escape, preserving saved edits and stopping segment playback.

## 2.5.4 — Project compatibility
- Recover bounded duration discrepancies in legacy projects without altering timestamps or transcript edits; retain strict validation for malformed projects.
- Prevent AVFoundation duration updates from overwriting the authoritative transcription timeline.
- Report specific validation errors rather than generic format errors.

## 2.5.3 — Review workflow
- Loop segment playback while editing; bounded three-second seek and pause/resume.
- Reversible exclusions, persisted action anchors and jump navigation.
- User-selected project and export destinations with repeated atomic saves and Save As; preserve raw files.

## 2.5.2 — Startup focus
- Prevent automatic selection of the masked start-time field on launch or navigation; preserve intentional focus and masked entry.

## 2.5.1 — Notifications
- Separate save status from action errors, dismissible notifications, persistent save failure indicator and retry.

## 2.5.0 — Transcript review and synchronized playback
- Persist independent approval and edited states; filter review status and display counts.
- Highlight active segments, follow audio and display synchronized captions during playback.
- Equal primary action heights and stable centered masked time input.

## 2.4.0 — Software update checks
- Optional automatic and manual GitHub stable-release checks, in-app availability notice, release notes, official installer and checksum links.
- Version ordering, asset URL validation and real GitHub API integration tested. Installation remains user-controlled.

## 2.3.0 — Consistent workspace and public release
- Always-visible navigation, unified page widths, centered masked start time, simplified About with releases and feedback links.
- Includes local 2.0–2.2 improvements: minimal grayscale/blue UI, waveform playback, continuous transcript, hardware monitoring, native file dialogs and resumable transcription projects.
- Resume at committed 60-second checkpoints; preserve edits and previous projects on restart.

## 1.7.0 — Transcription and editing studio
- Timestamp ranges, bounded segment playback, inline editing and original-text restoration.
- Atomic autosave of editable local projects, reopen, clean TXT and edited SRT export.
- Restart from the beginning with preservation of prior project and raw output.
- Tested project roundtrip, edited exports, bounded playback, timecode and layout.

## 1.6.2 — Stable resizable workspace
- Unified pane width allocation; independent sidebar and inspector visibility, resizing, and minimum content width.
- Responsive two-column time metrics in narrow windows.
- Verified 180 width allocation cases and captured 20 RTL/LTR visibility and size combinations.

## 1.6.1 — Title bar and timecode refinements
- Native title-bar accessory with app icon and name above the navigation sidebar in each interface direction.
- Single masked timecode field, automatic colon insertion and Persian/Latin digit input.
- Eight executable timecode-format and validation tests.

## 1.6.0 — Product interface polish
- Segmented, validated timecode input; Persian numeric typography and adaptive dark-mode contrast.
- Searchable language popovers, full-row model and language selectors, simplified navigation and branded workspace header.
- Redesigned model library with download-and-transcribe workflow; standalone About and product settings pages.
- Updated dark-mode screenshots and bilingual documentation.

## 1.5.0 — Native live transcription workspace
- Native macOS sidebar, customizable toolbar, split inspector and grouped settings.
- Streaming provisional segments and committed results, automatic language status, audio timeline, elapsed time and ETA.
- Transcript search, copy, auto-follow and native media playback with timestamp seeking.
- Correct Persian RTL and English LTR navigation, refreshed actual app screenshots.

## 1.4.0 — Model management and multilingual speech
- Project website moved to whisper.imoein.com.
- In-app resumable downloads, disk-space checks, SHA-256 validation and pause/retry controls.
- Speech language selection with Persian as the default and automatic detection.
- English and Persian README files and actual app screenshots.

## 1.3.0 — Public preview
- Bilingual Persian/English About dialog with imoein.com attribution and links.
- Portable model directory selection and dependency checks.
- Bundled native Metal worker, icon and Persian fonts.
- Public source release and macOS Apple Silicon build packaging.
