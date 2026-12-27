#!/bin/zsh
# Собирает MenuTidy.app и ставит в /Applications: из другой папки macOS 27 прячет и саму стрелку.
set -e
cd "${0:A:h}"
rm -rf MenuTidy.app
mkdir -p MenuTidy.app/Contents/MacOS
cp Info.plist MenuTidy.app/Contents/
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos27.0" *.swift -o MenuTidy.app/Contents/MacOS/MenuTidy
# Постоянный сертификат, если он есть. После пересборки «Универсальный доступ» всё равно может понадобиться включить заново.
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --options runtime --sign "${identity:--}" MenuTidy.app
pkill -x MenuTidy && sleep 1 || true
rm -rf /Applications/MenuTidy.app
ditto MenuTidy.app /Applications/MenuTidy.app
rm -rf MenuTidy.app
echo "Установлено: /Applications/MenuTidy.app"
