# Whisper Local

**Open-source, private transcription studio for Apple Silicon macOS.** Developed at [imoein.com](https://imoein.com).

[فارسی](README.fa.md) · [Website](https://whisper.imoein.com) · [Releases](https://github.com/iMoein/whisper-local/releases) · [Issues](https://github.com/iMoein/whisper-local/issues)

Whisper Local converts audio and video speech to timestamped text on your Mac without a cloud transcription service. It has a bilingual, native SwiftUI interface with Persian RTL and English LTR layouts, and uses the Metal-accelerated whisper.cpp engine.

## Version 2.12.4 — Responsive processing (local development)

Choose Gentle, Balanced or Fast CPU scheduling in the processing inspector, including during transcription. macOS pressure events can prompt a switch. Startup shows checksum progress and model-loading phases; an optional one-model SSD cache can reduce repeated external-drive reads. The Stop control stays exclusively in the inspector.

## Version 2.12.3 — Contextual search and smart scrolling (local development)

Search is pinned at the top of the sidebar. Matching occurrences are highlighted in the full transcript; navigate using Previous/Next or Enter/Shift+Enter. Return to the latest segment with a floating button. Search and manual scrolling suspend automatic following.

## Version 2.12.2 — Playback for zero-duration segments

Rows with identical raw start and end times now have an explicitly estimated listening range derived from nearby timestamps. Both the row play button and mini-player remain usable, without rewriting the transcript or its original timestamps.

[Download 2.12.2](https://github.com/iMoein/whisper-local/releases/tag/v2.12.2) · [Changelog](CHANGELOG.md)

## Version 2.12.1 — Shared playback and docked notifications

The main and in-editor players share playback state and position. The main waveform addresses the entire recording; the mini-player addresses the edited segment. In-app notifications appear at the lower sidebar-adjacent corner above playback controls, following the interface direction.

[Download the patch](https://github.com/iMoein/whisper-local/releases/tag/v2.12.1) · [Changelog](CHANGELOG.md)

## Version 2.12.0 — Adaptive Engine V2

[Download 2.12.0](https://github.com/iMoein/whisper-local/releases/tag/v2.12.0) · [Technical documentation](docs/adaptive-engine-v2.md) · [Website gallery](https://whisper.imoein.com/en/)

Local SQLite memory, project domains, conservative Persian spelling/sound candidates, reviewed evidence and user feedback. The learning dashboard measures recorded decisions and evaluates independent approved project segments without importing them. No automatic changes, neural weights or calibrated confidence claims.

## Version 2.11.0 — Adaptive corrections and word selection

A local nearest-neighbour context model learns from saved correction examples and ranks suggestions; click a timed word to select its uniquely aligned edited text and pause at its audio position. No automatic changes or Whisper weight training.

## Version 2.10.2 — Follow original word timing

Collapse or expand the original word timeline, automatically follow the active word, and display timestamps in the app typeface. Correction memory remains a local suggestion system; model weights are not retrained.

## Version 2.10.1 — Faster review and recent projects

Save and edit the next segment without closing the editor manually. Recent projects show their saved path and provide Finder reveal and confirmed Move to Trash.

A paginated correction library, persistent search and review sidebar, playback keyboard shortcuts, and a welcome workspace listing recent saved projects.

The segment editor has a scrubber and adjustable automatic rewind (0–30 seconds). Restore/exclude actions require confirmation; transcript search and collapsed review progress are available in the sidebar.

Undo and redo within an editing session with Ctrl+Z/Y or Cmd+Z/Shift+Z, highlight search results, clear the query after finishing a changed edit, and expand replacement suggestions only when needed. Jump and Export use the shared popover style.

The three editing playback controls share one style. The replacement panel supports repeated phrases and common Persian/Arabic spelling variants; each click replaces one occurrence, never automatically.

Saved phrases now use a responsive 1–4-column grid with compact controls and a dedicated edit sheet, preserving the current search and filter. Learning settings and add form can be expanded as needed.

The redesigned dictionary learns multiple short substitutions after a successful project save (approval is not required). Earlier saved edits are recovered on project open or via the import button. Learning and suggestion display are independent; suggestions are never applied automatically. Native RTL/LTR fields, rule management and full-width pages match the studio. The learner remains local and rule-based.

Outside-click resume replays up to five seconds within the active segment. Experimental Whisper token-derived word timing is available for newly transcribed segments; missing timings and older projects remain untimed. The local Corrections page learns short phrase replacements from saved edits, supports manual rules and explicit suggestions. No cloud requests or neural model retraining.

Click inside an active editor to pause audio; use the segment play button to continue from the same position. The pause-on-click option can be disabled independently of looping.

Completed transcription details collapse into a header control. Review filters, progress and search can be hidden without leaving the editor; stop controls remain available while processing.

Review progress uses committed speech duration rather than record count. Approved and excluded intervals count as reviewed; edited but unapproved intervals remain pending. A clickable full-file timeline shows status, position and first/next pending navigation. Silence and untranscribed audio do not affect the review percentage.

Continuous transcript now uses a selectable native text reader with explicit RTL/LTR paragraphs, keeping original text, copy order, filters and live updates intact.

The patch fixes clipping in long Persian/mixed-direction editing, expands the editor to the full card width, adds a persistent loop-while-editing toggle and uses the same native choice popover for playback speed.

Whisper Local is publicly distributed through GitHub Releases. Feedback and bug reports are welcome through [Issues](https://github.com/iMoein/whisper-local/issues).

[Development roadmap](ROADMAP.md) · [Self-contained issue #1](https://github.com/iMoein/whisper-local/issues/1)

## Screenshots — version 2.12.0

Actual app views from an isolated demonstration workspace, free of transient notifications and personal projects. Demo transcripts and dashboard counters are illustrative, not real-world accuracy measurements.

![Timed-word editor with mini-player, correction suggestions and Save & Next](docs/screenshots/whisper-editor-en-dark.png)

![Adaptive Engine V2 local learning and evaluation dashboard](docs/screenshots/whisper-adaptive-en-dark.png)

![Recent projects with file locations and management controls](docs/screenshots/whisper-welcome-en-dark.png)

![Speech-duration review progress](docs/screenshots/whisper-review-en-dark.png)

![Model library](docs/screenshots/whisper-models-en-dark.png)

![Real original/enhanced audio sample comparison](docs/screenshots/whisper-enhancement-comparison-en-dark.png)

| Screen | Light | Dark |
| --- | --- | --- |
| Timed editor | [Light](docs/screenshots/whisper-editor-en-light.png) | [Dark](docs/screenshots/whisper-editor-en-dark.png) |
| Transcription studio | [Light](docs/screenshots/whisper-local-en-light.png) | [Dark](docs/screenshots/whisper-local-en-dark.png) |
| Recent projects | [Light](docs/screenshots/whisper-welcome-en-light.png) | [Dark](docs/screenshots/whisper-welcome-en-dark.png) |
| Review progress | [Light](docs/screenshots/whisper-review-en-light.png) | [Dark](docs/screenshots/whisper-review-en-dark.png) |
| Adaptive engine | [Light](docs/screenshots/whisper-adaptive-en-light.png) | [Dark](docs/screenshots/whisper-adaptive-en-dark.png) |
| Model library | [Light](docs/screenshots/whisper-models-en-light.png) | [Dark](docs/screenshots/whisper-models-en-dark.png) |
| Enhancement engines | [Light](docs/screenshots/whisper-enhancement-settings-en-light.png) | [Dark](docs/screenshots/whisper-enhancement-settings-en-dark.png) |
| Sample comparison | [Light](docs/screenshots/whisper-enhancement-comparison-en-light.png) | [Dark](docs/screenshots/whisper-enhancement-comparison-en-dark.png) |
| Settings | [Light](docs/screenshots/whisper-settings-en-light.png) | [Dark](docs/screenshots/whisper-settings-en-dark.png) |
| Monitoring | [Light](docs/screenshots/whisper-monitor-en-light.png) | [Dark](docs/screenshots/whisper-monitor-en-dark.png) |
| About | [Light](docs/screenshots/whisper-about-en-light.png) | [Dark](docs/screenshots/whisper-about-en-dark.png) |

[Persian screenshots](README.fa.md) · [All screenshots](docs/screenshots/) · [Website gallery](https://whisper.imoein.com/en/#screenshots)

If Whisper Local is useful, [star the project](https://github.com/iMoein/whisper-local), [share feedback](https://github.com/iMoein/whisper-local/issues/new), or [contribute](https://github.com/iMoein/whisper-local/fork).

## Features

- Minimal native SwiftUI workspace with persistent sidebar navigation, resizable settings inspector, consistent page widths and a centered masked time field.
- System light/dark appearance, Vazirmatn for Persian and San Francisco for English.
- Persian (default) or selectable speech language, including automatic detection. Interface language and speech language are independent; transcription does not translate audio.
- Import or drag/drop audio/video; single masked HH:MM:SS start-time input with validation; supports Persian and Latin digits.
- Searchable language selection and full-row model/language controls. Persian UI uses Vazirmatn for numeric counters as well as text.
- Model library, in-app downloads with pause/resume, retries, disk-space checks and SHA-256 verification. Download & transcribe downloads the selected missing model with explicit user approval, verifies it, and starts the requested transcription.
- Multiple registered model folders with a separate default download location; adding or removing references never deletes model files. Existing compatible models can be reused.
- Apple Metal acceleration; one transcription job at a time.
- Live segment previews from whisper.cpp callbacks, committed text, language detection, audio covered/remaining, wall-clock time and estimated processing time.
- Search and copy the transcript, follow live updates, seek the native media player to timestamps, and export TXT/SRT/LOG. Completed chunks remain after stopping. Provisional text may be revised before a chunk is committed.

- Real audio waveform, playback speed and volume controls, continuous transcript view and segment editing.
- On-device resource monitoring: CPU, process RSS, system memory estimate, swap, disk capacity and macOS thermal state, updated every three seconds. GPU utilization, watts and sensor temperature are not measured.

## Transcription and editing studio

Click a transcript segment or its play button to play its original time range; playback stops at the end of that segment. Pencil edits committed text, and the restore control returns it to the original. Each segment has start/end timestamps. Edits are automatically saved to a local `.whisper.json` project alongside raw TXT/SRT files. Reopen a project from File → Open project; its original media must remain accessible at the saved path. Export clean continuous TXT or edited SRT from the transcript toolbar. Stop and reopen a project, then choose Resume transcription to continue at the last committed 60-second chunk boundary, retaining previous text and edits. The incomplete chunk is reprocessed. The original source file and model must remain available. Restart from beginning preserves the previous project and creates separate output files. Segment-level timing is always retained; approximate original-word timestamps are available for segments with token timing data.

## Review and synchronized playback

Mark each committed segment as approved independently of editing. Edited and approved states are saved in the project; a subsequent edit invalidates approval. Filter by review status and track review counts. During full-file playback, the current segment is highlighted, an optional synchronized caption displays its text, and the transcript can follow audio automatically. Segment synchronization and optional original-word timing are available when word timing data exists. Save status is displayed near the project title; errors remain dismissible with a retry option for failed project saves. The masked start-time field no longer steals focus on launch.

## Review workflow and saving (2.5.3–2.5.5)

While editing a committed segment, its audio loops until Finish editing saves successfully. Pause/resume and ±3-second controls stay inside that segment. The trash control excludes a committed segment from the review list, continuous text, copy and edited TXT/SRT exports without changing the source or raw transcript. Use the Excluded filter to restore it. The Jump menu navigates to first/last segment, latest edit/approval or first unreviewed segment; explicit jumps clear filters and suspend automatic scrolling. For legacy projects without action anchors, the last matching segment is used.

First manual project save and first export of each format offer a destination. Subsequent saves overwrite the same selected file atomically; Save As chooses a new destination. Project and export paths are retained in project metadata. The original automatic checkpoint/raw files are preserved, and restart creates a new project. The native runtime in 2.6.0 removes external runtime installation.

## Software updates

From 2.4.0 onward, Whisper Local checks GitHub Releases at launch and every six hours while running (optional). Use Settings → Software update or the Whisper Local menu to check manually. A new stable release displays an in-app notification, release notes, and the official DMG download link; SHA-256 checksums are linked when available. Download in the browser, verify the checksum, save your work, quit the app and replace the old app. No silent download or installation is performed. Models and project files remain separate. Only public release metadata is requested; no audio or transcript is sent.

## Models

| Model | Initial transfer (up to) | Ready size |
| --- | ---: | ---: |
| Small Q5 | 190 MB | 190 MB |
| Large V3 Turbo Q5 | 574 MB | 574 MB |
| Large V3 Full | 3.10 GB | 3.10 GB |
| Persian V3 Turbo V4 FP16 | 1.62 GB | 1.62 GB |
| Persian V3 Turbo V4 Q5 | 1.62 GB | 574 MB |
| Persian V3 Turbo Q5 (legacy) | 574 MB | 574 MB |
| Taraneh WBase FP16 | 290 MB | 148 MB |
| Taraneh WMedium FP16 | 3.06 GB | 1.53 GB |
| Taraneh WLarge FP16 | 6.17 GB | 3.10 GB |

Choose a model and let the app handle download, verification and preparation. Source weights already present in registered folders are reused after verification. The Q5 V4 and Taraneh models are prepared locally with a bundled native quantizer/converter; initial setup may temporarily require the source plus output size. Source weights are not bundled. See [model registry](Resources/Models.json) for pinned revisions, sizes, hashes, upstream links and licenses. The original three IDs are unchanged. Existing files are located by size and verified with SHA-256 before use. Persian model choices are experimental quality options, not a measured ranking; the legacy Q5 is not V4. Full-size models can be heavy on 8 GB Macs.

## Optional audio enhancement

Enable Audio enhancement in transcription settings and select an engine: **Native DSP** (traditional filters, default when enabled), **DeepFilterNet 3** (neural denoising with the official bundled 0.5.6 ARM64 CPU worker), or **Hybrid** (both denoisers; experimental). Choose gentle, balanced or strong noise reduction; neural attenuation limits are 12, 24 and 48 dB. Optional speech clarity, volume normalization and click suppression remain available. Enhancement is off by default. The redesigned full-width engine selector and strength control match the native interface.

Compare sample lets you choose 15, 30 or 60 seconds, listen to the original and enhanced audio, and compare transcripts using the same model and language. The redesigned dialog displays the sample range, engine, speech model, language and timing. DeepFilterNet processes bounded 48 kHz mono chunks with context and delay compensation before resampling to Whisper's 16 kHz; the source remains unchanged. Projects retain their engine settings and committed checkpoints. Neural/hybrid projects require 2.8.0 or newer; earlier native DSP projects remain compatible. All processing is local, with no external runtime installation. Hybrid may over-filter speech; enhancement does not guarantee better recognition. Persian WER/CER and multi-hour benchmarking remain open. See [engine provenance and verification](docs/deepfilter-lab.md).

![Comparison dialog before processing](docs/screenshots/whisper-enhancement-empty-fa-dark.png)

[Manual model download links and original weights](https://whisper.imoein.com/en/#models)

## Install (2.6.0 and later)

1. Download the Apple Silicon DMG from [Releases](https://github.com/iMoein/whisper-local/releases), verify the provided checksum, and drag the app into Applications.
2. Open Whisper Local. The bundled native Swift runtime and whisper.cpp engine require no Python, FFmpeg, Homebrew or developer tools on the user's Mac.
3. Choose and download a model in the app, or select an existing compatible GGML model directory. Model downloads require internet; transcription is offline.
4. Choose a media file, speech language, optional starting time and output folder, then start transcription.

Apple Silicon only; the deployment target is macOS 14.0, but older target OS versions have not been independently tested. The installer is ad-hoc signed, **not Developer ID signed or notarized**. macOS Gatekeeper may require explicit approval in Privacy & Security. Only approve builds you trust; do not disable Gatekeeper globally.

Large V3 may be impractical on 8 GB Macs. Download size is not runtime memory usage. Transcription accuracy varies by language, model, sound quality and domain vocabulary. Automatic detection is performed on independent chunks. ETA is an estimate based on completed audio throughput and becomes available after sufficient audio has been processed. Transcription, waveform and playback now use macOS AVFoundation. WAV, MP3, AAC/M4A and MP4 with supported audio were tested locally. MOV and other AVFoundation-supported media are candidates; FFmpeg-only codecs/containers are not guaranteed and may need conversion. Clean installation on a separate Mac and macOS 14 has not yet been independently verified. Check results against the original audio. Stop preserves completed chunks; use Resume transcription rather than Start from beginning to continue a saved job.

## Build from source

For development/builds only, install Xcode/Command Line Tools and CMake on Apple Silicon. Run:

```sh
brew install cmake
bash Scripts/build.sh
```

The build script compiles the bundled native runtime, fetches whisper.cpp 1.7.6, the official DeepFilterNet 0.5.6 executable (pinned SHA-256), and Vazirmatn 33.003 from their upstream repositories, builds the native worker with Metal and creates the app, DMG, ZIP and SHA-256 checksums in `build/`.

## Privacy & licensing

No transcription API, account or telemetry is used by the app. Downloads fetch model files from Hugging Face; external links open only when requested. Audio, transcripts and logs remain local. Review files before sharing them.

Project code: [Apache License 2.0](LICENSE). Third-party licenses remain unchanged: whisper.cpp and DeepFilterNet (MIT), Vazirmatn (SIL OFL 1.1). See [NOTICE](NOTICE).

The [Persian README](README.fa.md) contains the same installation, feature and limitation information.

Developed at **imoein.com** · [Landing page](https://whisper.imoein.com).
