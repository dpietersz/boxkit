# TickTick in `udx-toolbox` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Install the latest upstream TickTick desktop app into `udx-toolbox` directly from TickTick's official amd64 `.deb` redirect, configured for Wayland/niri, host gnome-keyring, and automatic distrobox export.

**Architecture:** `scripts/udx-toolbox.sh` resolves TickTick's official download redirect at image build time, extracts `data.tar.*` from the `.deb` into `/`, installs Arch `[extra]` runtime dependencies, sets SUID on `chrome-sandbox`, creates `/usr/bin/ticktick`, normalizes and patches `/usr/share/applications/ticktick.desktop` with Wayland/Ozone and host DBus/keyring env vars, and registers `ticktick` in `/etc/distrobox-export.list` behind build-time assert gates.

**Tech Stack:** POSIX `/bin/sh`, Arch Linux (`pacman`, `binutils`/`ar`, `tar`), Podman, Python `unittest`, `shellcheck`.

**Spec:** `docs/superpowers/specs/2026-12-24-ticktick-udx-toolbox-design.md`

## Global Constraints

- `scripts/udx-toolbox.sh` stays POSIX `/bin/sh` with `set -e` and passes `sh -n` and `shellcheck`.
- Runtime dependencies come from Arch `[extra]` only: `gtk3`, `libnotify`, `nss`, `libxss`, `libxtst`, `xdg-utils`, `at-spi2-core`, `util-linux-libs`, `libappindicator`, `libsecret`.
- Upstream `.deb` is resolved via `https://www.ticktick.com/static/getApp/download?type=linux_deb_x64` with a 3-retry download loop; no hardcoded stale version pin.
- `/usr/share/applications/ticktick.desktop` must use `Exec=/usr/bin/ticktick %U` before patching, then receive `apply_wayland_flags` and `apply_host_env_vars`, contain no `Path=` line, and be listed in `/etc/distrobox-export.list`.
- No NVIDIA-specific flags baked into the image.

## Review Focus

1. Upstream redirect returns non-`.deb` URL or error page — resolved URL must match `https://*.deb`, otherwise build fails loudly.
2. Upstream `.deb` switches inner archive format (`data.tar.xz` → `data.tar.zst` or `data.tar.gz`) — extraction must locate `data.tar.*` dynamically.
3. Missing Arch shared library for `/opt/TickTick/ticktick` — build-time `ldd` assert gate must reject any `not found` entry.
4. Exported `.desktop` `Exec=` or `Path=` mismatch — `Exec=` must have host DBus + `XDG_CURRENT_DESKTOP=niri:GNOME`, `/usr/bin/ticktick`, `--ozone-platform-hint=auto`, `%U`, and zero `Path=` lines.
5. Leftover `/tmp` download/extract artifacts inflating the image layer — temp workdir must be removed before the script finishes.

---

### Task 1: Add TickTick installation, patching, and export contract to `udx-toolbox`

**Files:**
- Modify: `scripts/udx-toolbox.sh`
- Test: `tests/test_udx_toolbox_ticktick.py`

**Interfaces:**
- Consumes: `apply_wayland_flags`, `apply_host_env_vars`, `$EXPORT_LIST_TMP`, and `/etc/distrobox-export.list` assertion loop already defined in `scripts/udx-toolbox.sh`.
- Produces: `/opt/TickTick/ticktick`, `/opt/TickTick/chrome-sandbox` (`4755`), `/usr/bin/ticktick`, patched `/usr/share/applications/ticktick.desktop`, `/usr/share/icons/hicolor/*/apps/ticktick.png`, and `ticktick` entry in `/etc/distrobox-export.list`.

- [ ] **Step 1: Write failing static + container smoke tests in `tests/test_udx_toolbox_ticktick.py`**

Create `tests/test_udx_toolbox_ticktick.py` with:
- `TickTickScriptContractTests` (always runs):
  - `test_resolves_official_deb_redirect_and_validates_url`: asserts `scripts/udx-toolbox.sh` references `https://www.ticktick.com/static/getApp/download?type=linux_deb_x64` and validates the resolved URL matches `https://*.deb`.
  - `test_installs_arch_runtime_dependencies`: asserts all 10 required Arch `[extra]` packages (`gtk3`, `libnotify`, `nss`, `libxss`, `libxtst`, `xdg-utils`, `at-spi2-core`, `util-linux-libs`, `libappindicator`, `libsecret`) are installed for TickTick.
  - `test_extracts_dynamic_data_tar_and_cleans_temp_dir`: asserts extraction handles `data.tar.*` dynamically (not hardcoded to `data.tar.xz` alone) and removes its temp directory.
  - `test_sets_sandbox_suid_wrapper_and_ldd_gate`: asserts `chmod 4755 /opt/TickTick/chrome-sandbox`, `/usr/bin/ticktick`, and `ldd /opt/TickTick/ticktick` check exist.
  - `test_registers_ticktick_for_wayland_host_env_and_export`: asserts `apply_wayland_flags /usr/share/applications/ticktick.desktop`, `apply_host_env_vars /usr/share/applications/ticktick.desktop`, and `echo ticktick >> "$EXPORT_LIST_TMP"`.
- `TickTickImageSmokeTests` (`@unittest.skipUnless(os.environ.get("UDX_TEST_IMAGE"), ...)`):
  - `test_export_list_contains_ticktick`: `podman run --rm "$UDX_TEST_IMAGE" cat /etc/distrobox-export.list` contains `ticktick`.
  - `test_binary_wrapper_sandbox_and_ldd_clean`: inside image, `/opt/TickTick/ticktick` and `/usr/bin/ticktick` are executable, `/opt/TickTick/chrome-sandbox` has mode `4755`, `ldd /opt/TickTick/ticktick` has zero `not found` lines, and no `/tmp/ticktick*` scratch dir remains.
  - `test_desktop_entry_and_icons_valid`: `/usr/share/applications/ticktick.desktop` has no `Path=`, has `Icon=ticktick`, has `Exec=` containing `DBUS_SESSION_BUS_ADDRESS=unix:path=/run/host/run/user/1000/bus`, `XDG_CURRENT_DESKTOP=niri:GNOME`, `/usr/bin/ticktick`, `--ozone-platform-hint=auto`, and `%U`, and `/usr/share/icons/hicolor/256x256/apps/ticktick.png` exists.

- [ ] **Step 2: Run tests to verify RED**

Run: `python3 -m unittest tests/test_udx_toolbox_ticktick.py -v`
Expected: FAIL — all 5 `TickTickScriptContractTests` fail because `scripts/udx-toolbox.sh` has no TickTick block yet.

- [ ] **Step 3: Implement TickTick upstream `.deb` install & registration in `scripts/udx-toolbox.sh`**

In `scripts/udx-toolbox.sh`:
1. Update the header comment's Electron apps list to include `TickTick`.
2. After the Azure Storage Explorer block, add the `# ─── TickTick (upstream .deb — deliberately NOT the AUR) ───` section:
   - Install Arch runtime deps via `pacman -S --noconfirm --needed gtk3 libnotify nss libxss libxtst xdg-utils at-spi2-core util-linux-libs libappindicator libsecret`.
   - Resolve `TT_URL` via `curl -fsSI -o /dev/null -w '%{url_effective}' -L 'https://www.ticktick.com/static/getApp/download?type=linux_deb_x64'`.
   - Validate `TT_URL` matches `https://*.deb`, else print error and `exit 1`.
   - Create temp workdir `TT_TMP=$(mktemp -d /tmp/ticktick.XXXXXX)` (cleaned up before exit and after extract).
   - Download `ticktick.deb` into `$TT_TMP` with 3-retry loop (`curl -fsSL`).
   - Extract `.deb` with `ar x` in `$TT_TMP`, locate the single `data.tar.*` member, extract it to `/`, and remove `$TT_TMP`.
   - Assert `/opt/TickTick/ticktick`, `/opt/TickTick/chrome-sandbox`, `/usr/share/applications/ticktick.desktop`, and `/usr/share/icons/hicolor/256x256/apps/ticktick.png` exist.
   - `chmod 4755 /opt/TickTick/chrome-sandbox`.
   - Install `/usr/bin/ticktick` wrapper (`#!/bin/sh`, `exec /opt/TickTick/ticktick "$@"`), `chmod 0755 /usr/bin/ticktick`.
   - Rewrite `Exec=` in `/usr/share/applications/ticktick.desktop` to `Exec=/usr/bin/ticktick %U` and verify the rewrite matched.
   - Run `ldd /opt/TickTick/ticktick` gate; fail loudly if any line contains `not found`.
3. In the explicit export-list registration section (next to `storageexplorer` and `darktable`):
   - Verify `/usr/share/applications/ticktick.desktop` exists.
   - Call `apply_wayland_flags /usr/share/applications/ticktick.desktop`.
   - Call `apply_host_env_vars /usr/share/applications/ticktick.desktop`.
   - Append `ticktick` to `"$EXPORT_LIST_TMP"`.

- [ ] **Step 4: Run static tests and shell linters to verify GREEN**

Run:
- `python3 -m unittest tests/test_udx_toolbox_ticktick.py -v`
- `sh -n scripts/udx-toolbox.sh`
- `mise exec shellcheck@0.11.0 -- shellcheck scripts/udx-toolbox.sh`

Expected: All 5 static tests PASS (image tests skipped without `UDX_TEST_IMAGE`), `sh -n` exit 0, `shellcheck` exit 0.

- [ ] **Step 5: Commit Task 1**

```bash
git add scripts/udx-toolbox.sh tests/test_udx_toolbox_ticktick.py
git commit -m "feat(udx-toolbox): install latest TickTick from upstream deb"
```

---

### Task 2: Update `udx-toolbox` metadata/docs and verify full local container build

**Files:**
- Modify: `ContainerFiles/udx-toolbox`
- Modify: `CLAUDE.md`
- Modify: `QUICK_START.md`

**Interfaces:**
- Consumes: `scripts/udx-toolbox.sh` and `tests/test_udx_toolbox_ticktick.py` from Task 1.
- Produces: Updated image label/docs and verified local `udx-toolbox:test` container image.

- [ ] **Step 1: Update `ContainerFiles/udx-toolbox`, `CLAUDE.md`, and `QUICK_START.md`**

- Update `summary=` label in `ContainerFiles/udx-toolbox` to reflect current apps including TickTick (and drop stale Anytype/Ferdium/LocalSend mentions if inaccurate — wait: keep focused on adding TickTick without unrelated scope drift unless clearly stale; check label line first).
- Add `TickTick` to the `udx-toolbox` app lists in `CLAUDE.md` and `QUICK_START.md`.

- [ ] **Step 2: Build `udx-toolbox:test` locally via `podman build`**

Run: `podman build -f ContainerFiles/udx-toolbox -t udx-toolbox:test .`
Expected: Exit 0; build logs show resolved `ticktick-8.0.30-amd64.deb` (or newer latest), clean `ldd`, patched `ticktick.desktop`, and `ticktick` in final `/etc/distrobox-export.list`.

- [ ] **Step 3: Run full test suite including live `UDX_TEST_IMAGE` smoke tests**

Run:
- `UDX_TEST_IMAGE=udx-toolbox:test python3 -m unittest discover -s tests -p 'test_*.py' -v`
- `sh -n scripts/udx-toolbox.sh`
- `mise exec shellcheck@0.11.0 -- shellcheck scripts/udx-toolbox.sh`

Expected: All tests in `test_udx_toolbox_ticktick.py` (including all 3 `TickTickImageSmokeTests`) PASS, existing tests PASS, linters PASS.

- [ ] **Step 4: Commit Task 2**

```bash
git add ContainerFiles/udx-toolbox CLAUDE.md QUICK_START.md
git commit -m "docs(udx-toolbox): list TickTick in ContainerFile label and docs"
```
