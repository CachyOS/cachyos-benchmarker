#!/usr/bin/env bash
set -euo pipefail

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
cat >"$tmp" <<'EOF'
Uploading results to the Geekbench Browser.

Upload succeeded. Visit the following link and view your results online:

  https://browser.geekbench.com/v7/cpu/208085

Visit the following link and add this result to your profile:

  https://browser.geekbench.com/v7/cpu/208085/claim?key=test-token
EOF

url=$(grep -oE 'https://browser\.geekbench\.com/v[67]/cpu/[0-9]+' "$tmp" | head -n1)
[[ "$url" == "https://browser.geekbench.com/v7/cpu/208085" ]]

: >"$tmp"
printf '%s\n' 'Visit https://browser.geekbench.com/v6/cpu/12345' >"$tmp"
url=$(grep -oE 'https://browser\.geekbench\.com/v[67]/cpu/[0-9]+' "$tmp" | head -n1)
[[ "$url" == "https://browser.geekbench.com/v6/cpu/12345" ]]
