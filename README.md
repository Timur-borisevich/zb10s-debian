# zb10s-debian

Debian 13 (trixie) with a GNOME session on the **Peicheng ZB10S** 10.1" tablet
(Rockchip RK3562), plus the glue that turns it into a second display for a Mac:
AirPlay mirroring via uxplay, a USB gadget (NCM network + UAC2 audio + UVC
camera), screen/power-key handling and a small macOS helper app.

This repository is a **fork of [tech4bot/rk3562deb](https://github.com/tech4bot/rk3562deb)**
(MIT), which builds Debian 12 + Phosh for the Doogee U10. Same SoC, same
touch controller, different tablet and a different desktop.

- Upstream: <https://github.com/tech4bot/rk3562deb>
- Device: <https://www.peicheng-qps.com/en/product/zb10s-tablet> (the vendor
  page lists a 6 GB / 32 GB variant; the unit this build was made on is
  **3 GB RAM / 32 GB storage**)

## Hardware of the unit this build was made on

| Component | Value (measured on the device) |
| --- | --- |
| SoC | Rockchip RK3562, 4x Cortex-A53 |
| Board / PMIC | `Rockchip RK3562 RK817 TABLET LP4 Board`, RK817 |
| RAM | 3 GB (`MemTotal: 3035644 kB`) |
| Storage | 32 GB eMMC (29.1 GB visible) |
| Display | 10.1" DSI panel, 1280x800 |
| Touch | gsl3673, 10-point |
| Kernel | 6.1.162 |

## What is in this repository

| Path | Contents |
| --- | --- |
| `screen-control/` | On-device pieces: power key handler, double-tap wake, screen guard, AirPlay mirror wrapper and launch script, GNOME Shell extension, systemd units, logind power-button policy |
| `mac-core/` | macOS helper (Swift) and the LaunchAgent plist; `mac-core/tablet/` holds the tablet-side extras that the helper talks to |
| `restore.sh` | Restores a golden build onto a tablet from a backup tree (see "Not included") |
| `install-ncm-modules.sh` | Builds/installs the USB NCM kernel modules |
| `create-user.sh`, `zb-apply-user.sh` | Create the desktop user and rewrite the shipped files for it |
| `wifi-airplay/` | Optional: AirPlay mirroring over Wi-Fi as a separate receiver "ZB10S WiFi" (`install-wifi-airplay.sh`) |
| `STATE.md` | Working notes for this build (Russian) |
| `docs/README-build-notes.ru.md` | Earlier build notes (Russian) |
| `LICENSE` | MIT, upstream copyright notice |

## Differences from upstream

- Debian 13 trixie instead of Debian 12 Bookworm; GNOME instead of Phosh/Plasma.
- No user account is shipped (see below). Upstream creates `chaos`/`root` with
  default passwords.
- Power key: short press locks/unlocks the screen, long press (>= 1.5 s) opens
  the **stock GNOME dialog** via `gnome-session-quit --power-off`. Upstream
  suspends on short press. Suspend is deliberately not wired to the key here:
  it tears down the USB gadget and adb, which this build depends on.
- The upstream NPU/RKLLM stack and its benchmarks are not part of this build.
- Booting from an SD card is not used; the system lives on the internal eMMC.

## No user account is shipped

Every file in this repository is written for the placeholder account
**`zbuser` with uid 1001**. On the tablet, as root:

```sh
sudo ./create-user.sh <your-username>     # creates the account, asks for a password
sudo ./zb-apply-user.sh                   # rewrites the installed files for it
sudo systemctl reboot
```

`zb-apply-user.sh` substitutes the name and, if you picked another uid, the
uid in `/run/user/...` and in the `setpriv` calls. It only touches
`/usr/local/bin/zb-*`, `/usr/local/bin/uxplay-run.sh`,
`/etc/systemd/system/zb-*.service`, `/etc/greetd/config.toml`, the user units
and the GNOME Shell extension, and keeps a `.bak-user` copy of each file.

The macOS side uses the placeholder `/Users/zbuser`; change it with one
command on the Mac:

```sh
grep -rl /Users/zbuser mac-core | xargs sed -i '' "s|/Users/zbuser|/Users/$(whoami)|g"
```

## AirPlay over Wi-Fi (optional)

The main AirPlay receiver ("ZB10S") runs over the USB link. `wifi-airplay/`
adds a **second** receiver, "ZB10S WiFi", that is reachable over Wi-Fi only.
It is a separate application, so it never fights with the working USB receiver:
while the app is open the USB receiver is stopped, and closing the app (even
killing it) brings the USB receiver back.

```sh
sudo ./wifi-airplay/install-wifi-airplay.sh        # on the tablet, as root
# then: menu -> "ZB10S WiFi (AirPlay)", or
systemctl --user start zb-airplay-wifi-app.service
```

How "Wi-Fi only" is enforced - uxplay listens and advertises on every
interface, so two things happen while the app runs:

1. **avahi** is switched from `usb0` to `wlan0` (this build ships
   `allow-interfaces=usb0` in `/etc/avahi/avahi-daemon.conf`, so nothing was
   advertised over Wi-Fi at all). The original config is restored on stop.
2. **iptables-legacy** drops mDNS (UDP 5353, both directions) and the AirPlay
   ports (TCP 7000-7002, 7100; UDP 6000-6002, 7011) on `usb0`, as a fallback in
   case the Mac still has the USB address cached. The rest of the USB gadget
   (NCM, UAC2 audio, UVC camera, adb) is untouched.

nftables cannot be used on this kernel: `CONFIG_NF_TABLES` is not set, `nft`
fails with `Unable to initialize Netlink socket: Protocol not supported`.
Legacy iptables is available, so `install-wifi-airplay.sh` installs the
`iptables` package and uses `/usr/sbin/iptables-legacy`.

`install-wifi-airplay.sh` also replaces `/usr/local/bin/uxplay-watchdog.py`
(keeping `.bak-wifi-airplay`): the session watchdog restarts `uxplay.service`
after a session ends, which used to bring the USB receiver up on top of the
running Wi-Fi receiver - two uxplay processes, port conflict. The patched
watchdog skips everything while `uxplay-wifi.service` is active.

Cameras and microphone are **not** part of this: UVC/UAC2 are USB-gadget
protocols and have no Wi-Fi equivalent without virtual devices on the Mac.

## Not included

The device snapshots are **not** published: `system-snapshot.tar.gz`,
`root-scripts.tar.gz`, `etc-scripts.tar.gz`, `gnome-extension.tar.gz`.
`restore.sh` expects them in `/root/zb10s-golden` on the tablet, so on its own
it cannot rebuild a device from scratch - it restores a device from a backup
tree that already exists.

## Notes worth knowing

- The GNOME Shell extension removes GNOME 48's built-in top-edge
  "unfullscreen" gesture and installs its own, so swiping down from the top
  edge while the AirPlay mirror is fullscreen opens the quick settings menu
  **over** the mirror instead of dropping the window out of fullscreen. Without
  it the waylandsink pipeline dies with
  `GStreamer error: waylandsink_h264 Output window was closed` and the picture
  freezes.
- Shell extension modules are cached by GNOME: after editing
  `zb-ws-watch@local/extension.js` the tablet must be rebooted
  (`systemctl reboot`), `gnome-extensions disable/enable` is not enough.

## License

MIT. `LICENSE` is the upstream notice (Copyright (c) 2026 tech4bot); the
modifications in this fork are distributed under the same license.
