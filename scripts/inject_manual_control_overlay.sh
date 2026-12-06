#!/usr/bin/env bash
# Inject / refresh AIRBOT manual control panel into TROS Face Landmarks web UI.
set -eo pipefail

HTML="${MANUAL_UI_HTML:-/opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html}"
PORT="${AIRBOT_UI_PORT:-8014}"
MARKER="airbot-manual-ui-inject"
VER="${MANUAL_UI_VER:-$(date +%s)}"

if [[ ! -f "$HTML" ]]; then
  echo "HTML not found: $HTML" >&2
  exit 1
fi

SNIPPET=$(cat <<EOF
<!-- ${MARKER} -->
<script>
(function(){
  window.__airbotManualUiBoot = false;
  var s=document.createElement('script');
  s.src='http://'+location.hostname+':${PORT}/overlay.js?v=${VER}';
  s.async=true;
  document.head.appendChild(s);
})();
</script>
<!-- /${MARKER} -->
EOF
)

if grep -q "$MARKER" "$HTML"; then
  TMP=$(mktemp)
  awk -v snip="$SNIPPET" '
    BEGIN { skip=0 }
    /<!-- airbot-manual-ui-inject -->/ { print snip; skip=1; next }
    /<!-- \/airbot-manual-ui-inject -->/ { skip=0; next }
    skip==0 { print }
  ' "$HTML" >"$TMP"
  if grep -q "$MARKER" "$TMP"; then
    cp "$TMP" "$HTML"
    rm -f "$TMP"
    echo "manual UI reinjected in $HTML (v=$VER port $PORT)"
    exit 0
  fi
  rm -f "$TMP"
fi

TMP=$(mktemp)
awk -v snip="$SNIPPET" '
  /<\/body>/ && !done {
    print snip
    done=1
  }
  { print }
' "$HTML" >"$TMP"

if ! grep -q "$MARKER" "$TMP"; then
  echo "failed to find </body> in $HTML" >&2
  rm -f "$TMP"
  exit 1
fi

if [[ ! -f "${HTML}.bak.manual_ui" ]]; then
  cp -a "$HTML" "${HTML}.bak.manual_ui"
fi
cp "$TMP" "$HTML"
rm -f "$TMP"
echo "injected manual UI into $HTML (v=$VER port $PORT)"
