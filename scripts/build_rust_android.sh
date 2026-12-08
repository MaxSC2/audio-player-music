#!/usr/bin/env bash
# Build libneonwave_fp.so for all Android ABIs used by the release APK.
#
# CI runs this on an x86_64 Ubuntu runner with the Android NDK installed.
# The resulting libraries are placed in android/app/src/main/jniLibs and are
# packaged by Gradle automatically. They are intentionally not committed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JNI_DIR="$ROOT/android/app/src/main/jniLibs"

HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
  x86_64 | amd64) ;;
  *)
    echo "build_rust_android.sh needs an x86_64 host with the Android NDK." >&2
    echo "Current host: $HOST_ARCH. On ARM Termux use the documented local command." >&2
    exit 2
    ;;
esac

if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  NDK_BASE="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/android-sdk}}/ndk"
  if [[ -d "$NDK_BASE" ]]; then
    ANDROID_NDK_HOME="$(find "$NDK_BASE" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)"
  fi
fi
if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "$ANDROID_NDK_HOME" ]]; then
  echo "Android NDK not found. Set ANDROID_NDK_HOME." >&2
  exit 2
fi

TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
if [[ ! -x "$TOOLCHAIN/aarch64-linux-android21-clang" ]]; then
  echo "NDK toolchain is missing: $TOOLCHAIN" >&2
  exit 2
fi

API=21
export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-Wl,-z,max-page-size=16384"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/rust/target}"

build_abi() {
  local target="$1"
  local abi="$2"
  local clang="$3"
  local env_name="$4"

  echo "==> $abi ($target)"
  env "$env_name=$TOOLCHAIN/$clang" \
    cargo build \
      --manifest-path "$ROOT/rust/Cargo.toml" \
      --release \
      --locked \
      --target "$target"

  local source="$CARGO_TARGET_DIR/$target/release/libneonwave_fp.so"
  local destination="$JNI_DIR/$abi/libneonwave_fp.so"
  if [[ ! -s "$source" ]]; then
    echo "Missing Rust library: $source" >&2
    exit 1
  fi
  install -D -m 0644 "$source" "$destination"
  "$TOOLCHAIN/llvm-strip" --strip-unneeded "$destination"
  echo "    $(du -h "$destination" | cut -f1) $destination"
}

build_abi "aarch64-linux-android" "arm64-v8a" \
  "aarch64-linux-android${API}-clang" \
  "CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER"

build_abi "armv7-linux-androideabi" "armeabi-v7a" \
  "armv7a-linux-androideabi${API}-clang" \
  "CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER"

build_abi "x86_64-linux-android" "x86_64" \
  "x86_64-linux-android${API}-clang" \
  "CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER"

echo "Native fingerprint libraries:"
find "$JNI_DIR" -name libneonwave_fp.so -type f -print | sort
