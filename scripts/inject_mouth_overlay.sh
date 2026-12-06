#!/usr/bin/env bash
# Inject / refresh mouth-open overlay script into TROS Face Landmarks web UI.
set -eo pipefail

HTML="${MOUTH_UI_HTML:-/opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html}"
PORT="${MOUTH_HTTP_PORT:-8011}"
MARKER="mouth-open-overlay-inject"
VER="${MOUTH_OVERLAY_VER:-$(date +%s)}"

if [[ ! -f "$HTML" ]]; then
  echo "HTML not found: $HTML" >&2
  exit 1
fi

SNIPPET=$(cat <<EOF
<!-- ${MARKER} -->
<script>
(function(){
  window.__mouthOpenOverlayLoaded = false;
  var s=document.createElement('script');
  s.src='http://'+location.hostname+':${PORT}/overlay.js?v=${VER}';
  s.async=true;
  document.head.appendChild(s);
})();
</script>
<!-- /${MARKER} -->
EOF
)

# Always refresh injected snippet (cache-bust overlay.js)
if grep -q "$MARKER" "$HTML"; then
  TMP=$(mktemp)
  awk -v snip="$SNIPPET" '
    BEGIN { skip=0 }
    /<!-- mouth-open-overlay-inject -->/ { print snip; skip=1; next }
    /<!-- \/mouth-open-overlay-inject -->/ { skip=0; next }
    skip==0 { print }
  ' "$HTML" >"$TMP"
  if grep -q "$MARKER" "$TMP"; then
    cp "$TMP" "$HTML"
    rm -f "$TMP"
    echo "overlay reinjected in $HTML (v=$VER port $PORT)"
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

if [[ ! -f "${HTML}.bak.mouth" ]]; then
  cp -a "$HTML" "${HTML}.bak.mouth"
fi
cp "$TMP" "$HTML"
rm -f "$TMP"
echo "injected overlay into $HTML (v=$VER port $PORT)"
