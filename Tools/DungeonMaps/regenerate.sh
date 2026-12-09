#!/usr/bin/env bash
# Rebuilds FireDungeonMap/Data.lua from the installed WoW Forever client.
# Run from Git Bash after a game patch. Needs: git, curl, dotnet 10 SDK, Python 3 + Pillow.
# Downloads (git-ignored): deps/ (TACTSharp, WoWDBDefs), listfile.csv; extracted files go to raw/ and ex/.
set -euo pipefail
cd "$(dirname "$0")"

BUILD=$(grep '|wowf$' "/c/Program Files (x86)/World of Warcraft/.build.info" | awk -F'|' '{print $(NF-1)}')
echo "Forever build: $BUILD"

mkdir -p deps raw ex
[ -d deps/TACTSharp ] || git clone -q --depth 1 https://github.com/wowdev/TACTSharp.git deps/TACTSharp
# TACTSharp also targets .NET 11; build only for 10.
sed -i 's#<TargetFrameworks>net10.0;net11.0</TargetFrameworks>#<TargetFrameworks>net10.0</TargetFrameworks>#' deps/TACTSharp/TACTSharp/TACTSharp.csproj
if [ -d deps/WoWDBDefs ]; then git -C deps/WoWDBDefs pull -q; else git clone -q --depth 1 https://github.com/wowdev/WoWDBDefs.git deps/WoWDBDefs; fi
[ -f listfile.csv ] && [ -z "$(find listfile.csv -mtime +7)" ] || curl -sL -o listfile.csv https://github.com/wowdev/wow-listfile/releases/latest/download/community-listfile.csv

dotnet build dump -v q -nologo
DUMP=dump/bin/Debug/net10.0/Dump.exe
for t in Map WMOMinimapTexture WMOAreaTable AreaTable; do "$DUMP" db2 $t ex/$t.csv; done

cd py
python gen.py ../../../FireDungeonMap/Data.lua "$BUILD" ${1:+"$1"}
