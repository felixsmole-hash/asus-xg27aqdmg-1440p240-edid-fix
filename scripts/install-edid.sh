#!/usr/bin/env bash
#
# install-edid.sh — install a custom EDID as kernel firmware for a DisplayPort output.
#
#   Usage: sudo ./install-edid.sh [path-to-edid.bin] [CONNECTOR]
#
#   With no args it defaults to ../edid/xg27aqdmg-1440p240-10bpc.bin and auto-detects the
#   single connected DP-* output. It backs up any existing /lib/firmware/edid/monitor.bin,
#   installs the new blob, adds the kernel parameter, regenerates the initramfs for your
#   detected bootloader, and tells you to reboot.
#
#   READ THIS SCRIPT BEFORE RUNNING IT. It edits your bootloader config. Keep a way to edit
#   kernel parameters from your bootloader recovery prompt in case the display comes up black.
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BLOB="${1:-$HERE/../edid/xg27aqdmg-1440p240-10bpc.bin}"
DEST=/lib/firmware/edid/monitor.bin

if [[ $EUID -ne 0 ]]; then echo "Run with sudo." >&2; exit 1; fi
[[ -f "$BLOB" ]] || { echo "EDID blob not found: $BLOB" >&2; exit 1; }

# --- detect connector ---
CONNECTOR="${2:-}"
if [[ -z "$CONNECTOR" ]]; then
  mapfile -t CONNECTED < <(for c in /sys/class/drm/*-DP-*; do
    [[ "$(cat "$c/status")" == connected ]] && basename "$c" | sed 's/^card[0-9]*-//'
  done | sort -u)
  if [[ ${#CONNECTED[@]} -eq 1 ]]; then
    CONNECTOR="${CONNECTED[0]}"
  else
    echo "Could not auto-detect a single connected DP output. Connected: ${CONNECTED[*]:-none}" >&2
    echo "Re-run as: sudo $0 \"$BLOB\" <CONNECTOR>   (e.g. DP-2)" >&2
    exit 1
  fi
fi
echo ">> EDID blob : $BLOB"
echo ">> Connector : $CONNECTOR"
echo ">> Param     : drm.edid_firmware=$CONNECTOR:edid/monitor.bin"
read -rp "Proceed? [y/N] " ok; [[ "$ok" == [yY] ]] || { echo "Aborted."; exit 1; }

# --- install blob (with backup) ---
install -d -m755 /lib/firmware/edid
if [[ -f "$DEST" ]]; then
  BK="$DEST.bak.$(date +%Y%m%d-%H%M%S)"
  cp -a "$DEST" "$BK"; echo ">> Backed up existing blob to $BK"
fi
install -m644 "$BLOB" "$DEST"
echo ">> Installed $DEST (md5 $(md5sum "$DEST" | cut -d' ' -f1))"

# --- ensure firmware ends up in the initramfs ---
if [[ -f /etc/mkinitcpio.conf ]]; then
  if ! grep -q '/lib/firmware/edid/monitor.bin' /etc/mkinitcpio.conf; then
    echo ">> Adding monitor.bin to mkinitcpio FILES=()"
    if grep -q '^FILES=' /etc/mkinitcpio.conf; then
      sed -i 's#^FILES=(\(.*\))#FILES=(\1 /lib/firmware/edid/monitor.bin)#' /etc/mkinitcpio.conf
    else
      echo 'FILES=(/lib/firmware/edid/monitor.bin)' >> /etc/mkinitcpio.conf
    fi
  fi
elif [[ -d /etc/dracut.conf.d ]]; then
  echo 'install_items+=" /lib/firmware/edid/monitor.bin "' > /etc/dracut.conf.d/90-edid.conf
  echo ">> Wrote /etc/dracut.conf.d/90-edid.conf"
fi

PARAM="drm.edid_firmware=$CONNECTOR:edid/monitor.bin"

# --- add kernel parameter, by bootloader ---
add_param_to_file() { # $1=file $2=keyvar
  local f="$1" k="$2"
  grep -q "$PARAM" "$f" && { echo ">> Param already present in $f"; return; }
  cp -a "$f" "$f.bak.$(date +%Y%m%d-%H%M%S)"
  sed -i "s#^\($k=\"[^\"]*\)\"#\1 $PARAM\"#" "$f"
  echo ">> Added param to $f (backup made)"
}

if command -v limine-mkinitcpio >/dev/null 2>&1; then
  echo ">> Detected limine. Add '$PARAM' to your kernel cmdline (e.g. /etc/default/limine),"
  echo "   then this script will run limine-mkinitcpio."
  read -rp "   Have you added the cmdline param? [y/N] " a; [[ "$a" == [yY] ]] || { echo "Add it, then re-run."; exit 1; }
  mkinitcpio -P 2>/dev/null || true
  limine-mkinitcpio
elif [[ -f /etc/default/grub ]]; then
  add_param_to_file /etc/default/grub GRUB_CMDLINE_LINUX_DEFAULT
  command -v update-grub >/dev/null 2>&1 && update-grub || grub-mkconfig -o /boot/grub/grub.cfg
  command -v mkinitcpio >/dev/null 2>&1 && mkinitcpio -P || update-initramfs -u
elif compgen -G "/boot/loader/entries/*.conf" >/dev/null; then
  echo ">> systemd-boot detected. Append '$PARAM' to the 'options' line in:"
  ls /boot/loader/entries/*.conf
  echo "   then regenerate the initramfs (mkinitcpio -P / dracut -f) and reboot."
  command -v mkinitcpio >/dev/null 2>&1 && mkinitcpio -P || true
else
  echo "!! Unknown bootloader. Manually add this kernel parameter and rebuild your initramfs:"
  echo "     $PARAM"
fi

echo
echo ">> Done. Reboot, then pick 2560x1440@239.91 in your display settings."
echo "   Verify 10-bit via the monitor OSD (System Setup > Information): expect 'DSC On, 10 bpc'."
