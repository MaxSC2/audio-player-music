#!/usr/bin/env bash
# Собирает release APK и кладёт в корень проекта ровно один файл NeonWave.apk.
# На ПК: tool/build_apk.sh
# VERSION_CODE=145 tool/build_apk.sh  — переопределить versionCode.
# CI передаёт VERSION_CODE=GITHUB_RUN_NUMBER для монотонных релизов; локально
# значение по умолчанию берётся из pubspec.yaml.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ ! -f android/app/build.gradle.kts || ! -f android/settings.gradle.kts ]]; then
  tool/setup_local_android.sh
fi

PUBSPEC_VERSION_CODE="$(
  sed -nE 's/^version:[[:space:]]*[^+]+\+([0-9]+)[[:space:]]*$/\1/p' pubspec.yaml | head -n1
)"
if [[ -z "$PUBSPEC_VERSION_CODE" ]]; then
  echo "Не удалось прочитать versionCode из pubspec.yaml" >&2
  exit 1
fi
export VERSION_CODE="${VERSION_CODE:-$PUBSPEC_VERSION_CODE}"

if [[ ! -f android/app/key.properties ]]; then
  echo "ВНИМАНИЕ: key.properties не найден — APK будет подписан debug-ключом." >&2
  echo "Такую сборку нельзя установить поверх CI-релиза без удаления приложения" >&2
  echo "(удаление стирает настройки). Для обновления используйте APK из CI." >&2
fi

echo "Сборка release APK (VERSION_CODE=$VERSION_CODE)..."
flutter build apk --release

APK="build/app/outputs/flutter-apk/app-release.apk"
[[ -f "$APK" ]] || { echo "APK не найден: $APK" >&2; exit 1; }

rm -f "$ROOT/NeonWave.apk" "$ROOT/app-release.apk"
cp "$APK" "$ROOT/NeonWave.apk"
echo "Готово: $ROOT/NeonWave.apk"
ls -lh "$ROOT/NeonWave.apk"
