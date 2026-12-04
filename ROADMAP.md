# Whisper Local — Roadmap

[فارسی](#نقشه-راه-فارسی) · [Issues](https://github.com/iMoein/whisper-local/issues)

This roadmap tracks completed and planned work. Priorities may change based on testing, available time and hardware. No release dates are committed.

## Planned work

| Priority | Initiative | Tracking |
| --- | --- | --- |
| Shipped in [2.6.0](https://github.com/iMoein/whisper-local/releases/tag/v2.6.0) | Self-contained macOS application | [#1](https://github.com/iMoein/whisper-local/issues/1) |
| P1 | Expanded multilingual and Persian models | [#2](https://github.com/iMoein/whisper-local/issues/2) |
| P1 | Optional speech enhancement before transcription | [#3](https://github.com/iMoein/whisper-local/issues/3) |
| P2 | Native Windows edition and shared core | [#4](https://github.com/iMoein/whisper-local/issues/4) |

- [x] **Self-contained installation:** released in 2.6.0 with bundled Swift runtime, AVFoundation and system frameworks; no manual Python, FFmpeg or Homebrew installation. Models remain separate downloads. Follow-up validation: clean Mac/macOS 14, wider codec coverage, reproducibility and signing/notarization.
- [ ] **Model library:** validate new official and Persian-specialized models, their licenses, checksums, engine compatibility and accuracy/speed/memory benchmarks before release.
- [ ] **Speech enhancement:** default Simple mode remains unchanged; optional Enhanced mode processes audio in chunks, using conservative standard filters or a validated local neural denoiser. Provide a short A/B sample with audio and transcripts before full processing.
- [ ] **Windows edition:** investigate shared processing core, native UI, Windows x64 baseline, CPU/GPU support, portable projects, clean install and actual Windows testing. ARM64 is a separate evaluation.

### Audio processing design

```text
Simple:    source -> decode/resample -> Whisper -> commit
Enhanced:  source -> decode chunk -> enhance -> Whisper -> commit -> next chunk
Sample:    selected range -> raw and enhanced audio -> same ASR model -> A/B comparison
```

Preserve original media and timeline. Keep sample processing separate from production checkpoints. Record settings and engine versions, handle stop/resume at committed chunk boundaries, and show separate enhancement/transcription progress. Account for overlap, filter latency and edge trimming. Compare WER/CER, listening quality, runtime and memory on identical samples. Enhancement may degrade recognition on some recordings; no universal accuracy improvement is promised. All processing remains local.

## نقشه راه فارسی

این نقشه راه شامل موارد منتشرشده و برنامه‌های توسعه آینده است. اولویت‌ها پیشنهادی و بدون تاریخ انتشار قطعی هستند.

| اولویت | مسیر توسعه | پیگیری |
| --- | --- | --- |
| منتشرشده در [2.6.0](https://github.com/iMoein/whisper-local/releases/tag/v2.6.0) | برنامه مستقل از ابزارهای جانبی (Self-contained) | [#1](https://github.com/iMoein/whisper-local/issues/1) |
| P1 | مدل‌های جدید چندزبانه و تخصصی فارسی | [#2](https://github.com/iMoein/whisper-local/issues/2) |
| P1 | بهبود اختیاری صدا پیش از رونویسی | [#3](https://github.com/iMoein/whisper-local/issues/3) |
| P2 | نسخه بومی ویندوز و هسته مشترک | [#4](https://github.com/iMoein/whisper-local/issues/4) |

### بهبود صدا
- [ ] حالت ساده: پردازش مستقیم صدای اصلی بدون فیلتر بهبود.
- [ ] حالت بهبودیافته: کاهش نویز و افزایش وضوح گفتار با فیلترهای استاندارد یا موتور هوشمند محلی پس از بررسی سازگاری و مجوز.
- [ ] نمونه آزمایشی قابل انتخاب (پیشنهاد ۳۰ ثانیه)، شنیدن صدای اصلی و بهبودیافته و مقایسه متن هر دو با مدل و زبان یکسان.
- [ ] پردازش قطعه‌به‌قطعه، حفظ زمان‌بندی و فایل اصلی، توقف و ادامه امن و نمایش مرحله پردازش.
- [ ] مقایسه دقت، سرعت و مصرف حافظه؛ بدون تضمین بهبود همه فایل‌ها.

جزئیات فنی و معیار پذیرش در Issueهای مرتبط ثبت شده‌اند.
