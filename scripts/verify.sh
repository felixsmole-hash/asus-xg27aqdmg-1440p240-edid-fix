#!/usr/bin/env bash
#
# verify.sh — sanity-check that the custom EDID is live and decode it.
# Does NOT need root for the basics. The on-the-wire bit depth can only be confirmed from the
# monitor's OSD (see note at the end) or root-only debugfs.
#
set -uo pipefail

echo "== Active EDID(s) on connected DP outputs =="
for c in /sys/class/drm/*-DP-*; do
  [[ "$(cat "$c/status" 2>/dev/null)" == connected ]] || continue
  name=$(basename "$c")
  size=$(wc -c < "$c/edid" 2>/dev/null || echo 0)
  echo "  $name: ${size} bytes"
  if command -v edid-decode >/dev/null 2>&1 && [[ "$size" -gt 0 ]]; then
    edid-decode "$c/edid" 2>/dev/null | grep -iE \
      'Manufacturer|Bits per primary|2560x1440.*239|239.9' | sed 's/^/      /'
  fi
done

echo
echo "== Kernel cmdline edid_firmware =="
grep -o 'drm.edid_firmware=[^ ]*' /proc/cmdline || echo "  (not set)"

echo
echo "== EDID-related kernel messages =="
journalctl -b -k 2>/dev/null | grep -i 'edid' | tail -5 || echo "  (need journal access)"

echo
echo "== Confirming TRUE on-the-wire 10-bit =="
echo "  Software on Wayland+nvidia-open cannot report wire bpc. Two ways to be sure:"
echo "  1) Monitor OSD: System Setup > Information  ->  expect 'DSC On' and '10 bpc'."
echo "  2) Root debugfs:"
echo "       sudo grep -riE 'dsc|bpc|link.?rate|lane' /sys/kernel/debug/dri/*/DP-* 2>/dev/null"
