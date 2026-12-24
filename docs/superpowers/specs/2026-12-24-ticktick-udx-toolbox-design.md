# TickTick in `udx-toolbox` Design

**Date:** 2026-12-24  
**Status:** Approved

## Intent & Why
Make the latest upstream TickTick desktop application available in the host launcher on the P14s (and any other host running `udx-toolbox`) without manual export steps or stale third-party packaging.

## Goals, Non-Goals, Anti-Goals
- **Goals:**
  - Install TickTick into `udx-toolbox` directly from TickTick's official Linux amd64 `.deb` redirect so every build and weekly rebuild ships the true latest upstream release (currently `v8.0.30`).
  - Surface TickTick in the host launcher via `/etc/distrobox-export.list` with hicolor icons, Wayland/Ozone flags, and host DBus/gnome-keyring environment variables.
  - Enforce build-time assert gates (resolved URL, binary/sandbox/desktop/icon existence, clean `ldd` linkage, no `Path=` in `.desktop`).
  - Validate locally on P14s via `podman build`, `shellcheck`, `sh -n`, and automated container smoke tests.
- **Non-Goals:**
  - Creating a new toolbox image or modifying `dotfiles` auto-export wiring (existing `init_hooks` consumes `/etc/distrobox-export.list` automatically).
  - Adding a host RPM to `bluefin-udx` or using Flatpak/AppImage.
- **Anti-Goals:**
  - Depending on a hand-maintained AUR package that can silently lag behind upstream releases.
  - Leaving unverified shared-library dependencies or broken `Path=` entries that fail silently on host launch.

## Constraints
- POSIX `/bin/sh` with `set -e` in `scripts/udx-toolbox.sh`; must pass `shellcheck` and `sh -n`.
- Must follow `udx-toolbox` invariants: `distrobox-shims.sh` first, 3-retry network loop, Electron Wayland/Ozone flags + host DBus/gnome-keyring env vars patched into `/usr/share/applications/ticktick.desktop`, no `Path=` key, and `ticktick` registered in `/etc/distrobox-export.list`.
- Image remains identical on Intel (T580) and NVIDIA (P14s) hosts; no NVIDIA-specific flags baked in.
- Runtime dependencies come from official Arch `[extra]` packages only (`gtk3`, `libnotify`, `nss`, `libxss`, `libxtst`, `xdg-utils`, `at-spi2-core`, `util-linux-libs`, `libappindicator`, `libsecret`).

## Approaches Considered
1. **Direct upstream `.deb` extract via TickTick's official redirect (Selected):** Resolve `https://www.ticktick.com/static/getApp/download?type=linux_deb_x64` at build time, unpack `data.tar.*` (`ar` + `tar`), set `/opt/TickTick/chrome-sandbox` to `4755`, create `/usr/bin/ticktick` wrapper, rewrite `Exec=` to `/usr/bin/ticktick %U`, apply Wayland + host env patches, and register `ticktick` in `/etc/distrobox-export.list`. Mirrors the existing Azure Storage Explorer pattern and guarantees latest upstream on every rebuild.
2. **AUR `ticktick` (`yay_install ticktick`):** Shorter script change and pacman-owned, but depends on one AUR maintainer staying current and risks silent staleness or AUR checksum failures in weekly CI.
3. **`ubuntu-gui-toolbox`:** Rejected — TickTick is a standard bundled-runtime Electron app with no Arch glibc floor issue, and `ubuntu-gui-toolbox` has NVIDIA passthrough disabled.

## Decided Implementation Shape
- `scripts/udx-toolbox.sh`: Add Arch runtime deps, resolve/download/extract latest TickTick `.deb` with 3-retry loop and tarball compression detection (`data.tar.xz` / `data.tar.zst` / `data.tar.gz`), install `/usr/bin/ticktick` wrapper (supporting optional `~/.config/ticktick/user-flags.conf` or clean passthrough), rewrite `ticktick.desktop` `Exec=` to `/usr/bin/ticktick %U`, run `apply_wayland_flags` and `apply_host_env_vars`, register `ticktick` in `$EXPORT_LIST_TMP`, and assert binary/sandbox/desktop/icons/`ldd` cleanliness.
- `ContainerFiles/udx-toolbox`, `CLAUDE.md`, `QUICK_START.md`: Update `udx-toolbox` app lists to include TickTick.
- `tests/test_udx_toolbox_ticktick.py`: Static script checks plus `UDX_TEST_IMAGE`-gated container verification tests covering export list, desktop entry, Wayland/host-env flags, icons, sandbox permissions, and `ldd` linkage.

## Left to Builder
- Exact temporary directory cleanup, log formatting, and shell helper structure inside `scripts/udx-toolbox.sh`.
- Exact assertion details in `tests/test_udx_toolbox_ticktick.py`.
