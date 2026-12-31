#!/bin/bash
# 맥에서 빌드하고 시험해 dist/TC SLATE.app을 만든다. Xcode와 Qt 6이 필요하다 (다른 곳의 Qt는 QT=<폴더>로 지정)
set -euo pipefail
cd "$(dirname "$0")"
QT=${QT:-$PWD/tools/qt/6.12.1/macos}

build() { # <폴더> <.pro>
  mkdir -p "build/$1"
  (cd "build/$1" && "$QT/bin/qmake" "../../$2" && make -j6) >"build/$1.log" 2>&1 ||
    { tail -30 "build/$1.log" >&2; return 1; }
}
rm -rf build/macos/tc-slate-screensaver.app "dist/TC SLATE.app"
mkdir -p dist
build macos tc-slate-screensaver.pro &
app_build=$!
build macos-tests tests/tests.pro
wait $app_build

app="dist/TC SLATE.app"
ditto build/macos/tc-slate-screensaver.app "$app"
"$QT/bin/macdeployqt" "$app" >build/macdeployqt.log 2>&1
# 빌드한 컴퓨터의 Qt 경로를 남기지 않는다
exe="$app/Contents/MacOS/tc-slate-screensaver"
if otool -l "$exe" | grep -qF "path $QT/lib "; then install_name_tool -delete_rpath "$QT/lib" "$exe"; fi
codesign --force --deep -s - "$app" 2>/dev/null
codesign --verify --deep --strict "$app"

rc=0
QT_QPA_PLATFORM=offscreen build/macos-tests/tests -o build/macos-tests-result.txt,txt || rc=$?
grep -E '^(FAIL|Totals)' build/macos-tests-result.txt
exit $rc
