#!/bin/bash
# The short run on a real phone: docs/pixel-run.md.
#
#   run.sh prepare SERIAL OLD.litertlm NEW.litertlm   install and copy models
#   run.sh go SERIAL                                  the timed run
#   run.sh clean SERIAL                               remove the probe and its models
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
step=${1:?prepare, go or clean}
serial=${2:?a serial from adb devices}
adb() { "${ADB:-adb}" -s "$serial" "$@"; }
app=dev.abdullah.aithra.probe
dir=/sdcard/Android/data/$app/files
out=$here/build/run
mkdir -p "$out"

case $step in
prepare)
  adb install -r "$here/build/outputs/apk/debug/aithra-probe-debug.apk"
  adb shell mkdir -p "$dir"
  adb push "${3:?the old model file}" "$dir/old.litertlm"
  adb push "${4:?the new model file}" "$dir/new.litertlm"
  adb push "$here/prompts.json" "$dir/prompts.json"
  adb push "$here/invoice.jpg" "$dir/invoice.jpg"
  adb shell ls -l "$dir"
  ;;
go)
  adb shell rm -f "$dir/report.jsonl"
  adb shell am start -W -n "$app/.ProbeActivity" --ei seconds "${PROBE_SECONDS:-540}"
  until adb shell cat "$dir/report.jsonl" 2>/dev/null | grep -q '"step":"done"'; do
    if [ -z "$(adb shell pidof "$app")" ]; then
      echo "The probe stopped early; what it wrote before that follows." >&2
      break
    fi
    sleep 5
  done
  adb pull "$dir/report.jsonl" "$out/report.jsonl"
  python3 "$here/judge.py" "$out/report.jsonl" "$here/prompts.json"
  ;;
clean)
  adb uninstall "$app"
  ;;
esac
