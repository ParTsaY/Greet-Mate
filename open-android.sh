#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
adb_bin=${ADB:-adb}
if [[ -z "${ADB:-}" && -x data/adb ]]; then adb_bin=./data/adb; fi
if ! curl -fsS http://127.0.0.1:18765/index.html | grep -q flutter_bootstrap; then
  echo 'Сначала соберите Flutter Web и запустите ./demo-phone.sh по инструкции README.md.' >&2
  exit 1
fi
"$adb_bin" reverse tcp:18765 tcp:18765
"$adb_bin" shell am start -a android.intent.action.VIEW -d http://127.0.0.1:18765/
