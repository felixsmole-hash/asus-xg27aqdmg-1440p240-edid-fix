# Fixing ASUS XG27AQDMG 1440p @ 240 Hz (10-bit) on NVIDIA + Linux via a custom EDID

A working fix — and the full debugging story — for getting an **ASUS ROG Strix XG27AQDMG**
(2560×1440, 240 Hz) to actually offer **1440p @ 240 Hz** on Linux with an **NVIDIA** GPU,
including **true 10-bit color over DisplayPort using DSC**.

If your monitor only shows up at 60 Hz, or maxes out at 144/120 Hz, or drops to 640×480, and
you're on NVIDIA + Linux, this repo is for you.

> **TL;DR:** The monitor ships a **corrupt EDID** (bad extension-block checksum + lost data
> blocks). The kernel rejects it and falls back to a stub. The real 1440p@240 mode lived in
> blocks that got mangled. The fix is to **inject a hand-repaired EDID** as firmware. The final
> twist: 1440p@240 @ 10-bit is **31.7 Gbps**, which is *over* DisplayPort HBR3's 25.9 Gbps limit —
> so it only works because **NVIDIA's driver engages DSC** (Display Stream Compression). Confirmed
> via the monitor's on-screen menu: **DSC On, 10 bpc.**

> **Tested on:** CachyOS (Arch-based), NVIDIA RTX 3080 (nvidia-open), KDE Plasma/Wayland, limine.
> `drm.edid_firmware` is a Linux **kernel** feature, so the method works on any distro/bootloader
> (Fedora/dracut, Debian/initramfs-tools, GRUB, systemd-boot…) — those paths are documented below
> but not independently verified.

---

## Was this you?

- `kscreen-doctor -o` (or your DE's display panel) shows **no 1440p@240 option** — only 144/120.
- Or the display comes up at **640×480 / 60 Hz** and nothing else.
- `journalctl -b -k | grep -i edid` shows:
  ```
  nvidia 0000:08:00.0: [drm] *ERROR* Invalid firmware EDID "edid/monitor.bin"
  ```
  or the kernel silently using a fallback EDID.
- You have an **NVIDIA** card (this was reproduced on an **RTX 3080**, DisplayPort 1.4a / HBR3,
  with the **nvidia-open** kernel module 610.43.02) on **Wayland (KDE Plasma)**.

The provided EDID blobs are specific to the **XG27AQDMG** timings, but **the method generalizes**
to any monitor whose factory EDID is broken.

---

## Quick start (XG27AQDMG owners)

You have two ready-to-use, **privacy-scrubbed** EDID files in [`edid/`](edid/):

| File | Color depth | Use when |
|------|-------------|----------|
| `xg27aqdmg-1440p240-10bpc.bin` | **10 bpc** | Your GPU+cable do **DisplayPort DSC** (Turing/Ampere/Ada NVIDIA, DP 1.4). Gives 1440p@240 **and** 10-bit. |
| `xg27aqdmg-1440p240-8bpc.bin`  | 8 bpc | No DSC, or 1440p@240 won't appear with the 10bpc file. 8-bit @ 240 Hz is 25.4 Gbps, fits HBR3 uncompressed. |

> Both contain a fabricated **DisplayID 1.3 Type I** detailed timing for 2560×1440 @ 239.91 Hz
> (CVT-RB, 1056.5 MHz pixel clock) — this is the block that makes 1440p@240 appear at all.

**Install (the general shape — adjust for your bootloader/distro):**

```bash
# 1. Put the EDID where the kernel looks for firmware
sudo install -Dm644 edid/xg27aqdmg-1440p240-10bpc.bin /lib/firmware/edid/monitor.bin

# 2. Tell the kernel to use it for your DisplayPort output.
#    Find your connector name first:
for c in /sys/class/drm/*-DP-*; do echo "$(basename "$c"): $(cat "$c/status")"; done
#    Then add this kernel parameter (replace DP-2 with your connected output):
#        drm.edid_firmware=DP-2:edid/monitor.bin

# 3. Bake the firmware into the initramfs so it's available at KMS time, and reboot.
```

See [`scripts/install-edid.sh`](scripts/install-edid.sh) for an automated, bootloader-aware
installer, and the **[Installation details](#installation-details)** section below for the exact
per-bootloader steps.

After reboot, select **2560×1440 @ 239.91 Hz** in your display settings, then
**[verify it's really 10-bit](#how-to-verify-its-actually-10-bit)**.

---

## The full story (how we got here)

This took several iterations and a few wrong turns. Documenting all of it because every wrong
turn is a thing you might be tempted to try.

### 1. The symptom
Fresh install, the XG27AQDMG would not offer 1440p@240. Depending on what we'd tried, it would
sit at 144 Hz max, or fall all the way back to 640×480.

### 2. First wrong guess: "initramfs FILES gap"
A common piece of advice is that `drm.edid_firmware` fails because the firmware isn't in the
initramfs. We added `FILES=(/lib/firmware/edid/monitor.bin)` to `mkinitcpio.conf`, rebuilt,
rebooted. **No change.** The journal told us why:

```
nvidia 0000:08:00.0: [drm] *ERROR* Invalid firmware EDID "edid/monitor.bin"
```

The firmware *was* found — the kernel was **rejecting the blob itself as an invalid EDID** and
falling back to NVIDIA's built-in stub (manufacturer bytes `3a c4` = PnP "NVD").

### 3. Root cause: the factory EDID is genuinely corrupt
We dumped the real EDID straight off the monitor with `ddcutil` / `/dev/i2c-*` at address `0x50`
(three independent captures agreed, so it's the monitor's actual data — an ASUS firmware bug):

- **Base block 0:** valid. Native 2560×1440@60 preferred timing + Display Range Limits
  (40–240 Hz, max dotclock 1060 MHz, continuous frequencies) + name/serial.
- **byte 126 (extension count) = 2** → claims 3 blocks / 384 bytes.
- **Block 1 (CTA-861):** malformed header (revision 0, DTD offset 0) **and a bad checksum**
  (`0xa5`, should be `0x9b`). It *does* contain real high-refresh detailed timings
  (1440p@144, 1440p@120, 1080p@240) but the broken header makes them unparseable.
- **Block 2:** garbage (a corrupt copy of block 0). The monitor has no real third block, and a
  ~17-byte run of zeros in the i2c capture means some data was genuinely lost on the wire.

Crucially: **2560×1440@240 is not a detailed timing at all** in the factory EDID — it's
synthesized by the driver from the Display Range Limits (continuous frequencies up to 240 Hz).

### 4. Second wrong turn: a clean single-block EDID
We rebuilt a clean **base-block-only** EDID (extension count zeroed, checksum fixed). Result:
correct resolution… but **capped at 60 Hz**. Stripping the CTA extension removed the high-refresh
detailed timings *and* the context the driver used to synthesize 1440p@240.

**Lesson:** the base block's detailed-timing pixel-clock field maxes out at **655.35 MHz**.
1440p@240 CVT-RB needs **~1056 MHz**. It physically cannot be expressed as a base detailed timing —
it *must* live in a CTA or DisplayID block.

### 5. Third turn: rebuild the extensions
We rebuilt a valid **CTA-861** extension carrying the three real DTDs (144/120/1080p240) → those
refresh rates came back. Then added a **DisplayID** block with a detailed timing for
2560×1440@240 CVT-RB (1056.5 MHz, 239.91 Hz). We first tried **DisplayID 2.0 Type VII**, then
switched to **DisplayID 1.3 Type I** for broader NVIDIA support. *(Gotcha learned: DisplayID
Type VII's pixel-clock unit is 1 kHz, stored as value+1 — not 10 kHz.)*

After installing this 3-block EDID and selecting the mode in KDE: **1440p@240 finally appeared.**

### 6. The *real* final blocker: DisplayPort bandwidth
Even with a structurally perfect EDID, 1440p@240 sometimes still wouldn't stick at 10-bit. The
actual constraint is **link bandwidth**, and this is the part most guides miss:

| Mode | Bits/color | Bandwidth | Fits HBR3 (25.92 Gbps)? |
|------|-----------|-----------|--------------------------|
| 1440p@240 | **10 bpc** | **31.70 Gbps** | ❌ No (needs DSC) |
| 1440p@240 | 8 bpc | 25.36 Gbps | ✅ Just barely |
| 1440p@144 | 10 bpc | 18.1 Gbps | ✅ |
| 1080p@240 | 10 bpc | 18.2 Gbps | ✅ |

The RTX 3080 is DisplayPort **1.4a** → max link rate **HBR3 = 25.92 Gbps**, no UHBR. So
1440p@240 @ 10-bit is **physically impossible uncompressed** on this link. The only way it works
at 10-bit is **DSC (Display Stream Compression)**, which the monitor supports natively (its DSC
caps come from DPCD/AUX, which the driver reads regardless of the EDID).

The open question was: **would nvidia-open auto-engage DSC for a mode we injected via a firmware
EDID?** We estimated under 50/50. We installed the **10bpc** EDID anyway and rebooted.

### 7. Confirmed: it works, with DSC
With the 10bpc EDID live, the mode held. But software on Wayland + nvidia-open can't directly
report the on-the-wire bit depth (see below), so we got ground truth from the **monitor's own
OSD** (*System Setup → Information*):

> **DSC: On — 10 bpc**

So NVIDIA *did* engage DSC for the injected mode, compressing 31.7 Gbps down to fit HBR3. The
result: **1440p @ 240 Hz at true 10-bit color, no compromise.** ✅

---

## How to verify it's actually 10-bit

On **Wayland + nvidia-open**, the usual software probes are dead ends:

- `/sys/kernel/debug/dri/*` (which has the real bpc/DSC state) is **root-only**.
- `kscreen-doctor -j` does **not** report bits-per-color.
- The DRM connector sysfs exposes **no** `max bpc` / DSC property on `nvidia-drm`.
- `nvidia-settings` only works under **X11** — and if X11 won't start (black screen), that's out.

**The reliable ground truth is the monitor's own menu:**

> Press the OSD joystick → **System Setup → Information**. It shows the live input signal,
> including **DSC On/Off** and the input **color depth**.

Why DSC is the tell: at 1440p@240, 10-bit is over the HBR3 limit, so it is *only* possible with
DSC. Therefore:

- **OSD says DSC On + 10 bpc** → genuinely 10-bit (DSC compressed it to fit). ✅
- **OSD says DSC Off** → the driver quietly dropped you to 8-bit on the wire to fit the bandwidth,
  no matter what the EDID claims.

If you *do* have root and want it from the terminal:

```bash
sudo grep -riE 'dsc|bpc|link.?rate|lane' /sys/kernel/debug/dri/*/DP-2* 2>/dev/null
```

---

## Installation details

The EDID-injection mechanism is the same everywhere; only the "regenerate boot config" step
differs by bootloader/distro.

**1. Install the blob:**
```bash
sudo install -Dm644 edid/xg27aqdmg-1440p240-10bpc.bin /lib/firmware/edid/monitor.bin
```

**2. Add it to the initramfs** (so it exists at KMS time):
- **mkinitcpio** (Arch/CachyOS): add `FILES=(/lib/firmware/edid/monitor.bin)` to
  `/etc/mkinitcpio.conf`.
- **dracut**: add `install_items+=" /lib/firmware/edid/monitor.bin "` to a
  `/etc/dracut.conf.d/*.conf`.
- **Debian/Ubuntu (initramfs-tools)**: usually not required, but you can add the path to
  `/etc/initramfs-tools/hooks` if needed.

**3. Add the kernel parameter** `drm.edid_firmware=<CONNECTOR>:edid/monitor.bin`
(replace `<CONNECTOR>`, e.g. `DP-2`):
- **GRUB**: add to `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub`, then `grub-mkconfig`.
- **systemd-boot**: add to the `options` line in your `/boot/loader/entries/*.conf`.
- **limine** (used in the original setup): add to the `cmdline` in `/etc/default/limine` (or your
  limine entry), then `sudo limine-mkinitcpio`.

**4. Regenerate + reboot:**
```bash
sudo mkinitcpio -P      # or: sudo limine-mkinitcpio   /   sudo dracut -f   /   sudo update-initramfs -u
sudo reboot
```

**5. After reboot**, pick `2560x1440@239.91` in your display settings:
```bash
kscreen-doctor -o | tr ' ' '\n' | grep 2560x1440     # KDE; or use your DE's display panel
```

There's a helper script at [`scripts/install-edid.sh`](scripts/install-edid.sh) that auto-detects
the connected DP output and the bootloader. **Read it before running it** — it edits boot config.

---

## Reproducing / adapting the EDID

If you have a *different* broken monitor, the build approach is in
[`scripts/make-10bpc.py`](scripts/make-10bpc.py). The structure of the working 384-byte blob is:

1. **Base block** — authentic block 0 from the monitor, extension count = 2, color-depth byte
   (offset 20) set to 8 bpc (`0xa5`) or 10 bpc (`0xb5`), checksum recomputed.
2. **CTA-861 extension** — minimal valid rev-3 block carrying the real detailed timings
   (1440p@144, 1440p@120, 1080p@240).
3. **DisplayID 1.3 extension** — a fabricated **Type I** detailed timing for 2560×1440 @ 239.91 Hz
   (CVT-RB: 1056.5 MHz; H 2560/48/32/2720 +; V 1440/3/5/1619 −).

The 8bpc↔10bpc difference is literally one nibble (base offset 20: `0xa5` ↔ `0xb5`) plus the base
checksum. Inspect any blob with [`edid-decode`](https://git.linuxtv.org/edid-decode.git):
```bash
edid-decode edid/xg27aqdmg-1440p240-10bpc.bin
```

---

## Privacy / security note

The published `.bin` files have been **scrubbed**:

- Numeric serial → `0`
- ASCII Display Product Serial Number → `SCRUBBED`
- Manufacture week/year → neutralized
- Checksums recomputed so they remain valid EDIDs

EDIDs from your *own* monitor contain its **real serial number and manufacture date** — if you
share your own dump, scrub it first (`scripts/scrub-edid.py`).

---

## Credits & disclaimer

Pieced together through a long debugging session. Provided as-is — editing your bootloader config
and injecting EDIDs can leave a machine that boots to a black screen, so **know how to edit kernel
parameters from your bootloader's recovery prompt** before you start, and keep a backup of any
file you replace. No warranty.
