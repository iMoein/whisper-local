# Whisper Local

**Private, on-device transcription and editing for Apple Silicon Macs.**

[فارسی](README.fa.md) · [Website](https://whisper.imoein.com/en/) · [Changelog](CHANGELOG.md) · [Report an issue](https://github.com/iMoein/whisper-local/issues)

[![Download latest release](https://img.shields.io/github/v/release/iMoein/whisper-local?label=Download&style=flat-square)](https://github.com/iMoein/whisper-local/releases/latest)
[![License](https://img.shields.io/github/license/iMoein/whisper-local?style=flat-square)](LICENSE)

Turn audio and video into timestamped text, review it against the original recording, and export your work without sending recordings to a cloud transcription service. A native SwiftUI interface supports Persian RTL and English LTR; whisper.cpp runs locally with Apple Metal acceleration.

## Download and install

**[Download Whisper Local 2.12.6 for Apple Silicon](https://github.com/iMoein/whisper-local/releases/tag/v2.12.6)** · [All releases](https://github.com/iMoein/whisper-local/releases)

- Apple Silicon (ARM64); macOS 14.0 deployment target. Intel and Windows are not supported by this release.
- No Python, FFmpeg, Homebrew or developer tools required for installation.
- Models are separate downloads; internet is required to obtain them, not to transcribe.

1. Download the DMG and its SHA-256 manifest from the release, verify the checksum, and drag the app into Applications.
2. Open the app and download a model, or register an existing compatible model folder.
3. Choose an audio or video file, speech language and optional start time, then start transcription.

The app is locally (ad-hoc) signed, not Developer ID signed or notarized. macOS may require explicit approval in Privacy & Security. Only approve trusted builds; do not disable Gatekeeper globally. Clean installation on macOS 14 and a separate Mac has not been independently verified.

## What's new in 2.12.6

- **Reliable exports:** direct TXT and SRT buttons in the transcript workspace, processing inspector and File menu. Files are saved beside the project by default; Save As and Finder reveal remain available. Unrelated existing files are protected.
- **Compact-window stability:** processing-pressure notices retain their full text and both actions in Persian and English. Processing power changes only after user confirmation.
- **Transcript review:** suspicious counting, repetition and adjacent near-duplicate short records are marked for listening review. These indicators never automatically delete, merge or replace text or timestamps.
- Existing contextual search, smart scrolling, processing profiles and verified model cache remain available. The recognition engine, playback and project format are unchanged.

Validation covers direct exports from saved projects and fresh Metal transcription, Persian UTF-8 edits, exclusions and original timestamps. VLC recognized the SRT as SubRip, but full visual playback and native Save As confirmation remain unverified. Recognition hallucinations are not eliminated by this update.

[Full release history](CHANGELOG.md)

## Features

| Area | Capabilities |
| --- | --- |
| Transcription | Local Metal acceleration, live segments, language detection, checkpoints, elapsed time and ETA |
| Editing | Timestamped segment playback, looping, mini-player, undo/redo, save-and-next, approximate original word timing |
| Review | Approve or exclude segments, duration-based review progress, continuous text, contextual search, suspicious-pattern review hints |
| Corrections | Local rule and context suggestions from saved edits; never applied automatically |
| Audio | Native DSP, DeepFilterNet 3 or experimental Hybrid; listen to and compare original/enhanced samples |
| Models | Multiple folders, resumable downloads, SHA-256 verification, local model preparation |
| Projects | Reopen saved .whisper.json projects, resume at committed checkpoints, direct TXT/SRT export, separate LOG |
| Interface | Persian/English, RTL/LTR, light/dark, resizable sidebar, CPU/memory/swap/thermal monitoring |

## Screenshots — version 2.12.0

The following gallery shows actual app screens from an earlier release, using isolated demonstration data. Counters and transcripts are illustrative, not accuracy benchmarks.

![Whisper Local timed-word editor](docs/screenshots/whisper-editor-en-dark.png)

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

[Persian screenshots](README.fa.md) · [Full gallery](docs/screenshots/)

## Working with transcripts

Use Command+F to search, Enter or Shift+Enter to navigate matches. Review filters remain independent of text search. Click a segment to listen to its time range; edit and save locally or move to the next segment. Exclusion is reversible and does not change original media or raw text. Editing an approved segment resets its approval.

Completed chunks are saved to a .whisper.json project. Resume continues from the last committed 60-second boundary, reprocessing only the incomplete chunk; keep the source media and model available. Restart creates a separate project. Use the TXT and SRT toolbar buttons to save edited output beside the project, or choose Save As from the File menu. The folder button reveals the outputs in Finder. Excluded records are omitted; original timing is retained. Word timings are approximate and only available when the source has timing data.

## Performance and privacy

Gentle reduces CPU threads and scheduling priority, adding short breaks between chunks. Balanced is the default; Fast prioritizes CPU work. Metal stays enabled in all three modes. Lower CPU pressure does not guarantee lower GPU or model memory usage. Large models may be demanding on 8 GB Macs.

Optional model caching keeps at most one verified model on internal storage, leaving original files unchanged and reserving 10 GiB of free space when creating the cache. Internal models load directly. The first use may take longer; subsequent startup savings depend on storage and model. The cache can be cleared in settings.

Audio enhancement is optional and off by default. Choose Native DSP, DeepFilterNet 3 or Hybrid and compare 15-, 30- or 60-second samples. Enhancement may not improve accuracy. The adaptive correction system is local, not Whisper weight training. Independent Persian accuracy benchmarks and multi-hour tests remain open. See [adaptive engine documentation](docs/adaptive-engine-v2.md) and [audio engine details](docs/deepfilter-lab.md).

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

[Manual model downloads](https://whisper.imoein.com/en/#models)

## Updates and support

The app optionally checks public GitHub release metadata and links to the official installer; it does not install silently. Save projects and quit before replacing the app. Models and project files remain separate. Transcription accuracy varies; review output against the recording. Supported formats depend on AVFoundation; not every codec or container is supported.

If Whisper Local helps you, [star the repository](https://github.com/iMoein/whisper-local), [report a problem or suggest a feature](https://github.com/iMoein/whisper-local/issues), or [contribute](https://github.com/iMoein/whisper-local/fork). See the [roadmap](ROADMAP.md).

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
