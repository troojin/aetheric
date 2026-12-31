set -e
cd "$(dirname "$0")"
D="C:/Users/pierr/Downloads/ipa"
T="${TEMP:-/tmp}"
(
  cd ipa
  python tools/embed_html.py
  bash build.sh 2>&1 | grep -E "BUILD_OK| error|MISSING"
  cd ..
  python ipa/inject.py "$D/roblox.ipa" "$D/Roblox-Aetheric.ipa" 2>&1 | tail -1
) > "$T/build-ios.log" 2>&1 &
p1=$!
(
  cd apk
  python build_ui.py | tail -1
  powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1 2>&1 | grep -E "error:|Built:"
  cd ..
  python apk/inject.py "$D/roblox.apk" "$D/Roblox-Aetheric.apk" 2>&1 | tail -1
) > "$T/build-android.log" 2>&1 &
p2=$!
r=0
wait $p1 || r=1
wait $p2 || r=1
echo "--- iOS"; cat "$T/build-ios.log"
echo "--- Android"; cat "$T/build-android.log"
echo "exit $r"
exit $r
