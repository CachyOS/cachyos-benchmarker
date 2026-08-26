#!/usr/bin/env bash
set -euo pipefail

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
cat >"$tmp" <<'EOF'
Upload succeeded. Visit https://browser.geekbench.com/v7/cpu/208085
EOF

url=$(grep -oE 'https://browser\.geekbench\.com/v[67]/cpu/[0-9]+' "$tmp" | head -n1)
[[ "$url" == "https://browser.geekbench.com/v7/cpu/208085" ]]

: >"$tmp"
printf '%s\n' 'Visit https://browser.geekbench.com/v6/cpu/12345' >"$tmp"
url=$(grep -oE 'https://browser\.geekbench\.com/v[67]/cpu/[0-9]+' "$tmp" | head -n1)
[[ "$url" == "https://browser.geekbench.com/v6/cpu/12345" ]]
