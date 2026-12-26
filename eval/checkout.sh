#!/bin/bash
# Puts a released version beside this eval so run.sh can measure it:
#   eval/checkout.sh v0.3.0 DIR
# The release's own code runs unchanged but for its clock: the eval's dates are
# against a fixed morning, so `DateTime.now()` in the chat and its tools reads
# that morning.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
version=$1
dir=$2
mkdir -p "$dir"
git -C "$here/.." archive "$version" lib pubspec.yaml pubspec.lock | tar -x -C "$dir"
mkdir -p "$dir/eval"
cp "$here"/*.dart "$dir/eval/"
cp "$here/releases/$version.app.txt" "$dir/eval/app.dart"
for f in "$dir/lib/src/chat/chat_session.dart" "$dir/lib/src/tools/tool_kit.dart"; do
  [ -f "$f" ] || continue
  # A microsecond passes per reading: photo and chat ids are made of the time.
  sed -i.orig 's/DateTime\.now()/_evalNow()/g' "$f"
  rm "$f.orig"
  cat >>"$f" <<'DART'
int _evalReadings = 0;
DateTime _evalNow() => DateTime(2026, 12, 8, 9, 0, 0, 0, _evalReadings++);
DART
done
cd "$dir"
"${FLUTTER:-flutter}" pub get --offline
