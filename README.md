# Whisper Local

**Private transcription studio for Apple Silicon macOS.** Developed at [imoein.com](https://imoein.com/whisper-local) (project site planned).

Whisper Local is an early open-source desktop application for offline transcription, with Persian and English interfaces and native right-to-left / left-to-right layout. The current speech recognition pipeline targets Persian; the English interface does not change the recognition language.

## Features
- Native SwiftUI interface, system light/dark mode, Vazirmatn for Persian.
- Apple Metal acceleration using whisper.cpp 1.7.6; one job at a time.
- Select or drag an audio/video file, set an optional start timestamp, and choose a model.
- Small Q5, Large V3 Turbo Q5 and full Large V3 models.
- Local TXT and SRT exports with timestamps, partial results retained when stopped.
- Choose your own models/output folders. No cloud transcription API.

## Install (preview)

1. Download the Apple Silicon DMG from [Releases](https://github.com/iMoein/whisper-local/releases). Drag the app into Applications.
2. Install Python 3 and FFmpeg (including ffprobe), for example with Homebrew: `brew install python ffmpeg`. Alternatively Python from the Xcode Command Line Tools is supported.
3. Download one or more matching GGML models from [whisper.cpp models](https://huggingface.co/ggerganov/whisper.cpp/tree/main). Place the files in the folder selected in the app:
   - `ggml-small-q5_1.bin`
   - `ggml-large-v3-turbo-q5_0.bin`
   - `ggml-large-v3.bin`
4. Open Whisper Local, choose the models folder, choose the audio file, and start transcription.

Apple Silicon only. Built with deployment target macOS 14.0; older supported OS versions have not yet been tested. The preview is ad-hoc signed, **not Developer ID signed or notarized**. macOS Gatekeeper may require explicit approval in Privacy & Security. Only approve a build you trust; verify the release checksums. No need to disable Gatekeeper globally.

Models are not bundled. Large V3 requires substantial unified memory and disk space; 8 GB Macs may encounter memory pressure. Recognition can be inaccurate, especially for technical speech; review results against the source. Stop retains completed chunks, but the next run is not an automatic resume.

## Build from source

On Apple Silicon, install Xcode/Command Line Tools, CMake, Python 3 and FFmpeg. Run:

```sh
brew install cmake python ffmpeg
bash Scripts/build.sh
```

The build script fetches the upstream whisper.cpp v1.7.6 source and compiles the worker with Metal. The app, DMG, ZIP and SHA-256 checksums are generated under `build/`.

## Privacy

Audio processing runs locally. Model files must be downloaded separately. The app opens external links only when requested. Output logs and transcripts remain on the device. Do not share transcripts containing personal information without permission.

## License

Project code: [Apache-2.0](LICENSE). Third-party licenses remain unchanged: whisper.cpp (MIT), Vazirmatn (SIL OFL 1.1). See [NOTICE](NOTICE).

## فارسی

ویسپر لوکال، استودیوی متن‌باز تبدیل گفتار به متن برای مک‌های Apple Silicon است که در imoein.com توسعه یافته است. رابط کاربری فارسی و انگلیسی است؛ موتور تشخیص گفتار فعلا برای فارسی تنظیم شده است.

نسخه اولیه از بخش Releases قابل دریافت است. برای استفاده، Python 3 و FFmpeg را نصب کنید و یکی از مدل‌های GGML بالا را جداگانه دریافت کنید. مسیر پوشه مدل‌ها را داخل برنامه انتخاب کنید. پردازش صوت آفلاین انجام می‌شود و خروجی TXT و SRT در دستگاه ذخیره خواهد شد. نسخه فعلی دارای امضای محلی است و هنوز توسط اپل notarize نشده است.
