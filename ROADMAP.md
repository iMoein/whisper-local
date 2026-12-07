# Whisper Local — Roadmap

[فارسی](#نقشه-راه-فارسی) · [Issues](https://github.com/iMoein/whisper-local/issues)

Priorities may change based on testing and hardware. No release dates are committed.

| Status | Initiative | Tracking |
| --- | --- | --- |
| Shipped in [2.6.0](https://github.com/iMoein/whisper-local/releases/tag/v2.6.0) | Self-contained macOS application | [#1](https://github.com/iMoein/whisper-local/issues/1) |
| Shipped in [2.7.0](https://github.com/iMoein/whisper-local/releases/tag/v2.7.0) | Expanded model library and native preparation | [#2](https://github.com/iMoein/whisper-local/issues/2) |
| Shipped in [2.7.0](https://github.com/iMoein/whisper-local/releases/tag/v2.7.0) | Optional native DSP enhancement and A/B preview | [#3](https://github.com/iMoein/whisper-local/issues/3) |
| P1 | Clean-Mac compatibility and distribution hardening | [#5](https://github.com/iMoein/whisper-local/issues/5) |
| P1 | Persian model benchmarks, additional variants and BuzzASR compatibility | [#6](https://github.com/iMoein/whisper-local/issues/6) |
| Shipped in 2.8.0; evaluation ongoing | Neural enhancement and recognition-quality validation | [#7](https://github.com/iMoein/whisper-local/issues/7) |
| P2 | Native Windows edition and shared core | [#4](https://github.com/iMoein/whisper-local/issues/4) |

## Stability first — subsequent work

- Prioritize macOS reliability, verified exports and recognition diagnostics before expanding the product.
- Windows: preserve the existing user workflow and share the project format; no macOS rewrite.
- Improve local correction suggestions only after macOS stabilization; this is not training Whisper weights.
- Explore a small synchronized text window before macOS Now Playing. If Now Playing is later implemented, it must control only the main player, never the review loop.

## Audio processing

- [x] Simple: original audio → native decode/resample → Whisper → commit.
- [x] Enhanced: decode a bounded chunk with padding → native DSP → trim → Whisper → commit; preserve source and project pipeline.
- [x] A/B sample: shared PCM decode, original and enhanced audio/transcripts with the same model and language.
- [x] Separate processing stage, cancellation and safe resume.
- [x] Optional DeepFilterNet 3 and experimental Hybrid enhancement (2.8.0).
- [ ] Rigorous WER/CER, listening quality, memory/speed and multi-hour tests (#7).

## Models

- [x] Nine registered models, native automatic preparation for four variants, multi-folder library, pinned metadata and SHA-256 checks.
- [ ] Additional candidates, independent Persian benchmarks, clean-Mac full-download validation and optional direct hosting of prepared models (#6).

Enhancement may degrade recognition. No universal improvement or model accuracy ranking is claimed. Full-size models can be heavy on 8 GB Macs. The installer remains ad-hoc signed, not notarized.

## نقشه راه فارسی

اولویت: تثبیت نسخه مک، اعتبارسنجی خروجی و کاهش خطاهای تشخیص. پس از آن نسخه ویندوز با جریان کاری مشابه و فرمت پروژه مشترک، بهبود پیشنهادهای اصلاح محلی (نه آموزش وزن‌های Whisper)، و پنجره کوچک متن همگام با صدا بررسی می‌شوند. در صورت افزودن Now Playing، کنترل فقط به پلیر اصلی محدود خواهد بود، نه لوپ بازبینی.

| وضعیت | مسیر توسعه | پیگیری |
| --- | --- | --- |
| منتشرشده در 2.6.0 | برنامه مستقل از ابزارهای جانبی | [#1](https://github.com/iMoein/whisper-local/issues/1) |
| منتشرشده در 2.7.0 | ۹ مدل و آماده‌سازی خودکار بومی | [#2](https://github.com/iMoein/whisper-local/issues/2) |
| منتشرشده در 2.7.0 | بهبود اختیاری صدا با DSP و مقایسه نمونه | [#3](https://github.com/iMoein/whisper-local/issues/3) |
| P1 | آزمایش مک تمیز و بهبود توزیع | [#5](https://github.com/iMoein/whisper-local/issues/5) |
| P1 | بنچمارک مدل‌های فارسی و مدل‌های تکمیلی | [#6](https://github.com/iMoein/whisper-local/issues/6) |
| منتشرشده در 2.8.0؛ سنجش ادامه دارد | موتور عصبی بهبود صدا و سنجش دقت | [#7](https://github.com/iMoein/whisper-local/issues/7) |
| P2 | نسخه بومی ویندوز | [#4](https://github.com/iMoein/whisper-local/issues/4) |

حالت ساده پیش‌فرض است. تنظیمات بهبود صدا در پروژه ثبت می‌شوند، صوت اصلی تغییر نمی‌کند و ادامه پردازش از آخرین قطعه کامل انجام می‌شود. موتور عصبی اضافه شده است؛ سنجش WER/CER، آزمایش‌های چندساعته و مدل‌های تکمیلی در ایشوهای مستقل باقی مانده‌اند. بهبود دقت تضمین‌شده نیست.
