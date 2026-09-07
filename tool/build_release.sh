#!/usr/bin/env bash
#
# Собирает релизные артефакты текущей версии из pubspec.yaml и раскладывает их
# в releases/<versionName>+<versionCode>/. Что за файлы и куда их девать —
# releases/README.md.
#
# Запуск из корня проекта:  bash tool/build_release.sh
#
# Демон Gradle останавливается между сборками намеренно: название приложения
# зависит от переменной окружения LOMBARD_STORE, а демон запоминает окружение
# на старте — без остановки вторая сборка получила бы название первой.
set -e
cd "$(dirname "$0")/.."

VER=$(grep '^version:' pubspec.yaml | sed 's/version: *//')   # 2.1.0+13
NAME=$(echo "$VER" | cut -d+ -f1)                             # 2.1.0
CODE=$(echo "$VER" | cut -d+ -f2)                             # 13
DIR="releases/$VER"
OUT_B=build/app/outputs/bundle/release
OUT_A=build/app/outputs/flutter-apk

mkdir -p "$DIR"
echo "=== цель: $DIR (версия $NAME, сборка $CODE) ==="

(cd android && ./gradlew --stop) || true

echo "=== 1/3 AAB для Google Play ==="
unset LOMBARD_STORE
flutter build appbundle --release
cp "$OUT_B/app-release.aab" "$DIR/lombardspb-$NAME-$CODE-google.aab"

(cd android && ./gradlew --stop) || true

echo "=== 2/3 AAB для RuStore ==="
export LOMBARD_STORE=rustore
flutter build appbundle --release
cp "$OUT_B/app-release.aab" "$DIR/lombardspb-$NAME-$CODE-rustore.aab"

echo "=== 3/3 универсальный APK для RuStore и раздачи тестировщикам ==="
flutter build apk --release
cp "$OUT_A/app-release.apk" "$DIR/lombardspb-$NAME-$CODE-rustore.apk"

echo "=== контрольные суммы ==="
( cd "$DIR" && sha256sum ./*.aab ./*.apk > SHA256SUMS.txt && cat SHA256SUMS.txt )
ls -la "$DIR"
echo "=== DONE ==="
