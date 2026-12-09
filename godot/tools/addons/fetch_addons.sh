#!/usr/bin/env bash
# Скачивает аддоны Godot в godot/addons/. НЕ ЗАПУСКАЛСЯ — включать по одному, когда понадобится.
# После скачивания плагин всё равно выключен: Проект → Настройки проекта → Плагины → включить.
# Аддоны из godot/addons попадают в сборку — тестовые (gut) исключить в export_presets.cfg (exclude_filter += "addons/gut/*").
#
#   bash godot/tools/addons/fetch_addons.sh gut            # тесты (вместо самописных --dragtest/--uitest)
#   bash godot/tools/addons/fetch_addons.sh phantom_camera # плавная камера боя
#   bash godot/tools/addons/fetch_addons.sh beehave        # деревья поведения ИИ (чистый GDScript)
#   bash godot/tools/addons/fetch_addons.sh limboai        # то же, быстрее (GDExtension, бинарники под каждую ОС)
#
# Версия: по умолчанию последний релиз; закрепить — VERSION=v9.5.0 bash ... gut
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"   # = godot/
dest="$here/addons"
name="${1:?укажите аддон: gut | phantom_camera | beehave | limboai}"
case "$name" in
  gut)            repo="bitwes/Gut";              sub="addons/gut" ;;
  phantom_camera) repo="ramokz/phantom-camera";   sub="addons/phantom_camera" ;;
  beehave)        repo="bitbrain/beehave";        sub="addons/beehave" ;;
  limboai)        repo="limbonaut/limboai";       sub="" ;;
  *) echo "неизвестный аддон: $name"; exit 1 ;;
esac
tag="${VERSION:-$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest" | grep -m1 '"tag_name"' | cut -d'"' -f4)}"
echo "$name: $repo @ $tag"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$dest"
if [ "$name" = limboai ]; then
  url="$(curl -fsSL "https://api.github.com/repos/$repo/releases/tags/$tag" | grep -o '"browser_download_url": *"[^"]*GDExtension[^"]*\.zip"' | head -1 | cut -d'"' -f4)"
  [ -n "$url" ] || { echo "не найден GDExtension-архив в релизе $tag"; exit 1; }
  curl -fsSL "$url" -o "$tmp/a.zip"; unzip -q "$tmp/a.zip" -d "$tmp/x"
  src="$(find "$tmp/x" -type d -path '*addons/limboai' | head -1)"
else
  curl -fsSL "https://codeload.github.com/$repo/tar.gz/refs/tags/$tag" | tar -xz -C "$tmp"
  src="$(find "$tmp" -maxdepth 4 -type d -path "*/$sub" | head -1)"
fi
[ -d "$src" ] || { echo "в архиве нет папки аддона"; exit 1; }
rm -rf "$dest/$(basename "$src")"; cp -r "$src" "$dest/"
echo "$repo $tag" > "$dest/$(basename "$src")/.fetched-version"
echo "готово: $dest/$(basename "$src") (плагин выключен — включить в настройках проекта)"
