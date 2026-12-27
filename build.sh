#!/bin/zsh
# Собирает MenuTidy.app и ставит в /Applications: из другой папки macOS 27 прячет и саму стрелку.
# ./build.sh dmg — только собрать MenuTidy.dmg, ничего не устанавливая.
set -e
cd "${0:A:h}"
rm -rf MenuTidy.app
mkdir -p MenuTidy.app/Contents/MacOS
cp Info.plist MenuTidy.app/Contents/
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos27.0" *.swift -o MenuTidy.app/Contents/MacOS/MenuTidy
if [[ "$1" == dmg ]]; then
  # Для раздачи: без личного сертификата, чтобы в файл не попало имя разработчика.
  codesign --force --options runtime --sign - MenuTidy.app
  stage=$(mktemp -d)
  ditto MenuTidy.app "$stage/MenuTidy.app"
  ln -s /Applications "$stage/Applications"
  rm -f MenuTidy.dmg
  hdiutil create -quiet -volname MenuTidy -srcfolder "$stage" -format UDZO MenuTidy.dmg
  rm -rf "$stage" MenuTidy.app
  echo "Готово: $PWD/MenuTidy.dmg"
  exit
fi

# Постоянный сертификат, если он есть. После пересборки «Универсальный доступ» всё равно может понадобиться включить заново.
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --options runtime --sign "${identity:--}" MenuTidy.app
pkill -x MenuTidy && sleep 1 || true
rm -rf /Applications/MenuTidy.app
ditto MenuTidy.app /Applications/MenuTidy.app
rm -rf MenuTidy.app
echo "Установлено: /Applications/MenuTidy.app"
