#!/bin/bash
# Builds the web wallet into build/web/. The deploy workflow runs this script
# too, so there is one build command.
#
#   NEW_ADDRESSES=false bash build.sh   the wallet shows and uses only its first address
#   NEW_ADDRESSES=true  bash build.sh   seed phrase wallets use new addresses
#
# There is no default: a build that does not say which one it is stops here.
set -euo pipefail
cd "$(dirname "$0")"

case "${NEW_ADDRESSES:-}" in
  true | false) ;;
  *)
    echo "ERROR: NEW_ADDRESSES must be exactly 'true' or 'false', it is '${NEW_ADDRESSES:-not set}'. Nothing was built." >&2
    exit 1
    ;;
esac

defines=(--dart-define=NEW_ADDRESSES="$NEW_ADDRESSES")
if [ -f dart_defines.json ]; then
  if grep -q '"NEW_ADDRESSES"' dart_defines.json; then
    echo "ERROR: dart_defines.json sets NEW_ADDRESSES too. Remove it there. Nothing was built." >&2
    exit 1
  fi
  defines+=(--dart-define-from-file=dart_defines.json)
else
  echo "Note: no dart_defines.json, so wallets remembered by version 3.1 cannot be opened with this build."
fi

echo "=== Building with NEW_ADDRESSES=$NEW_ADDRESSES ==="
flutter pub get --enforce-lockfile
flutter build web --release --base-href "/web-wallet/" "${defines[@]}"
echo "=== Built with NEW_ADDRESSES=$NEW_ADDRESSES: build/web/ ==="
