# neonwave_fp

Небольшой Rust-крейт для акустических отпечатков NeonWave.

- `chromaprint-next` — чистый Rust-порт Chromaprint (MIT AND LGPL-2.1-or-later).
- JNI-мост для Kotlin: `AcousticFingerprintBridge`.
- Декодирование аудио делает Kotlin (`MediaExtractor` + `MediaCodec`), сюда
  приходит уже моно PCM i16.

Крейт не удаляет и не перемещает файлы. Он только считает отпечатки, сходство
и группы-кандидаты.

## Локальная проверка (Termux/ARM64)

На FAT-разделах (`/sdcard`) нельзя запускать build-скрипты, поэтому target
нужно вынести в исполняемый каталог:

```bash
export CARGO_TARGET_DIR=/data/data/com.termux/files/home/.cache/neonwave-cargo-target
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=/data/data/com.termux/files/usr/bin/clang
cargo test --manifest-path rust/Cargo.toml
cargo build --manifest-path rust/Cargo.toml --release --target aarch64-linux-android
```

## Релизная сборка

`.so` для `arm64-v8a`, `armeabi-v7a` и `x86_64` собирает CI на Ubuntu с Android
NDK:

```bash
ANDROID_NDK_HOME=/path/to/ndk bash scripts/build_rust_android.sh
```

Готовые библиотеки попадают в `android/app/src/main/jniLibs/` и не коммитятся.

## Лицензия

Код крейта распространяется вместе с исходниками репозитория. Зависимость
`chromaprint-next` лицензирована как `MIT AND LGPL-2.1-or-later`; при
распространении APK нужно сохранять возможность замены/пересборки
`libneonwave_fp.so` и прилагать соответствующие уведомления.
