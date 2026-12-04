# DeepFilterNet 3 — engine provenance and local verification

The Swift runtime uses the official upstream ARM64 executable from DeepFilterNet v0.5.6 (embedded DeepFilterNet3 CPU model). Upstream: https://github.com/Rikorose/DeepFilterNet/releases/tag/v0.5.6. Source project: https://github.com/Rikorose/DeepFilterNet.

The release API did not supply an upstream SHA-256 digest; the download script pins the SHA-256 measured on the development Mac for reproducible subsequent builds. The executable contains the pretrained model. The upstream maintainer clarified that both code and model weights are dual licensed (MIT or Apache-2.0) in November 2026: https://github.com/Rikorose/DeepFilterNet/commit/7b14b895fe7fc42cab72b4a4c1e49c982bd6404b. Whisper Local includes the official upstream binary with the MIT license and attribution.

- Native DSP remains the default. DeepFilterNet runs when Reduce noise is enabled. Hybrid also runs the existing spectral denoiser and is experimental.
- AVFoundation decodes mono PCM at 48 kHz, the neural worker compensates its delay, and AVFoundation resamples to 16 kHz. Context and flush padding are discarded. Preview and transcription use the same path.
- Strength maps to 12 / 24 / 48 dB attenuation limits. Optional clarity, normalization and declick remain available.
- Bounded chunks use a private temporary directory; cancellation terminates the child. No Python, Rust toolchain, FFmpeg or network is required to run the bundled engine.
- The lab uses a distinct bundle identifier and storage paths. Stable projects and settings are not migrated automatically.

Build locally using a signed stable 2.7.0 bundle as a resource/worker base:

```bash
bash Scripts/build-deepfilter-lab.sh '/path/to/Whisper Local.app'
```

The lab script remains available for local experiments. The official CPU worker is the reference implementation; Core ML / ANE acceleration is not implemented. Test on varied speech and long recordings before public distribution.


## Local verification (2026-12-04)

- Swift app and optimized runtime compiled for arm64, macOS 14 deployment target.
- DeepFilterNet CLI reported v0.5.6 and embedded model type deepfilternet3; minimum binary OS macOS 13; system-library-only linkage.
- Native DSP regression and 20 project validation/compatibility checks passed.
- Synthetic noisy speech: 7 s, 112000 output frames at 16 kHz for all three engines. Noise-only RMS: Native 0.008226, DeepFilterNet 0.001561, Hybrid 0.000506. Speech quality and Persian WER are not established by this synthetic test.
- Bundled Whisper Small: actual A/B recognition, final TXT/SRT, and 65.225 s stereo AAC recording split into 60 s plus 5.225 s, final checkpoint reached.
- Native UI test: preview, original/enhanced audio playback, both transcripts, cancellation, no project created; exited 0.
- Ad-hoc signed lab app passed deep signature verification. The installed app was not replaced during development.
