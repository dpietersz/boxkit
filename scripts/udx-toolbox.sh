#!/bin/sh

set -e

# ─────────────────────────────────────────────────────────────────────────────
# udx-toolbox — unified Arch daily-driver toolbox
#
# Installs:
#   Electron apps   — Azure Storage Explorer, TickTick, Obsidian, Legcord,
#                     Polypane, Bruno.
#                     (LocalSend moved to ubuntu-gui-toolbox — glibc floor.)
#                     (Anytype + Ferdium removed 2026-07-13 — unused.)
#   Native apps     — LibreOffice (fresh + nl pack + hunspell en_us/nl),
#                     darktable (OpenCL-accelerated RAW editor).
#
# Wayland strategy: Electron apps get preemptively patched .desktop files with
# Chromium/Ozone Wayland flags (ozone hint + PipeWire screen capture +
# Wayland window decorations). Native (non-Chromium) apps must NEVER get
# those flags — soffice and friends treat them as filenames and break.
# Hence the ELECTRON_PACKAGES / NATIVE_PACKAGES split below.
# No NVIDIA-specific flags — NVIDIA passthrough is handled by the host at
# `distrobox create --nvidia` time, not by the image.
#
# Export-list strategy: discovers each app's actual installed .desktop
# basename via `pacman -Ql`, writes /etc/distrobox-export.list from the
# discovered names, then asserts every entry resolves. Build fails if any
# expected .desktop is missing — no silent drift.
# ─────────────────────────────────────────────────────────────────────────────

# Symlink distrobox shims (docker, podman, flatpak, etc. → host)
./distrobox-shims.sh

# Update the container and install base packages
pacman -Syu --noconfirm
grep -v '^#' ./toolbox.packages | xargs pacman -S --noconfirm

# ─── AUR bootstrap ──────────────────────────────────────────────────────────
# makepkg refuses to run as root, so we create a builder user with passwordless
# sudo and install yay (AUR helper) under that account.

useradd -m -s /bin/bash builder || true
echo "builder ALL=(ALL) NOPASSWD: ALL" >> /etc/sudoers.d/builder

cd /tmp
for i in 1 2 3; do
  rm -rf yay 2>/dev/null || true
  git clone https://aur.archlinux.org/yay.git && break
  echo "yay clone attempt $i failed, retrying..."
  sleep 2
done
[ -d "yay" ] || { echo "Failed to clone yay after 3 attempts"; exit 1; }

chown -R builder:builder yay
cd yay
sudo -u builder makepkg -si --noconfirm
cd /
rm -rf /tmp/yay

# ─── Application install ────────────────────────────────────────────────────

# yay_install <package> — install one AUR package with 3-retry loop.
yay_install() {
  pkg="$1"
  for i in 1 2 3; do
    if sudo -u builder yay -S --noconfirm "$pkg"; then
      return 0
    fi
    echo "yay -S $pkg attempt $i failed, retrying..."
    sleep 3
  done
  echo "ERROR: failed to install $pkg after 3 attempts"
  return 1
}

# Obsidian: official Arch extra repo (first-class package, preferred over AUR)
pacman -S --noconfirm obsidian

# LibreOffice: official Arch extra repo. `-fresh` is the latest feature branch
# (matches the daily-driver bias of this image). Dutch UI/help + NL+EN_US
# spellcheck dictionaries because Dimitri lives in NL.
pacman -S --noconfirm libreoffice-fresh libreoffice-fresh-nl hunspell-en_us hunspell-nl

# darktable: official Arch extra repo (native GTK RAW editor). `ocl-icd` is the
# vendor-neutral OpenCL ICD loader so darktable can use GPU acceleration when an
# ICD is present; the NVIDIA OpenCL implementation is mounted host-side by
# `distrobox create --nvidia` (falls back to CPU on the Intel T580 / when absent).
pacman -S --noconfirm darktable ocl-icd

# AUR packages
# LocalSend is deliberately NOT installed here — it lives in ubuntu-gui-toolbox.
# The AUR `localsend-bin` repacks upstream's Ubuntu-built Flutter binary, whose
# Dart VM fails to initialise against this image's rolling glibc (2.43): the
# window maps, nothing paints, and stderr stays empty. See the header of
# scripts/ubuntu-gui-toolbox.sh for the full diagnosis. Do not re-add it here.
# Ferdium and Anytype were removed 2026-07-13 (no longer used).
#
# Removing Ferdium also FIXED the CI build. ferdium-bin depended on `electron37`,
# which Arch has since dropped from [extra] (it now ships electron + electron39..43).
# With no repo package to satisfy it, yay fell back to the AUR `electron37`
# PKGBUILD — which builds Electron/Chromium FROM SOURCE, cloning the multi-GB
# chromium-mirror. That is what hung the v2.2.1 build for 1h49m before it failed,
# with no code change in the repo to explain it.
#
# The lesson generalises: an AUR app pinned to an electronNN that has aged out of
# [extra] turns a 9-minute image build into a multi-hour Chromium compile, silently.
# If a build ever starts taking hours, check for a source-built electron first.
# legcord-bin pins electron41, which IS in [extra] — that one is fine.
yay_install legcord-bin
yay_install polypane
yay_install bruno-bin

# ─── Azure Storage Explorer (upstream tarball — deliberately NOT the AUR) ───
# Was `yay_install storageexplorer` until 2026-09-07. Dropped because the AUR
# package is hand-updated and had gone stale: Microsoft shipped v1.46.0 on
# 2026-08-31 while `storageexplorer` still sat at 1.45.0-2 (last touched
# 2026-08-18, and never flagged out-of-date by anyone). The weekly rebuild
# worked perfectly and still shipped an old app, because the staleness lived
# one hop UPSTREAM of this repo where nothing here could see or fix it.
#
# The PKGBUILD did nothing we cannot do directly: it unpacks the upstream
# tarball flat into /opt/StorageExplorer, symlinks the binary into /usr/bin,
# and installs a hand-written .desktop. Its only real dependency is
# dotnet-runtime, a first-class Arch [extra] package. So we own those three
# steps here and "latest" now genuinely means latest.
#
# Cost of owning it: if Microsoft ever changes the tarball layout, this build
# breaks instead of silently shipping something broken. That is the intended
# trade — hence the assert gate below.
pacman -S --noconfirm dotnet-runtime

# Resolve the newest release tag via the /releases/latest HTTP redirect rather
# than the GitHub REST API. The API is rate-limited to 60 req/h per IP for
# unauthenticated callers and Actions runners share egress IPs, so the API
# would fail intermittently in CI for reasons unrelated to this repo. The
# redirect has no such limit.
SE_TAG=$(curl -fsSI -o /dev/null -w '%{url_effective}' -L \
  https://github.com/microsoft/AzureStorageExplorer/releases/latest \
  | sed 's|.*/tag/||')
case "$SE_TAG" in
  v[0-9]*) ;;
  *)
    echo "ERROR: could not resolve a Storage Explorer release tag (got '$SE_TAG')"
    exit 1
    ;;
esac
echo "INFO: installing Azure Storage Explorer $SE_TAG from the upstream tarball"

SE_URL="https://github.com/microsoft/AzureStorageExplorer/releases/download/${SE_TAG}/StorageExplorer-linux-x64.tar.gz"

# Download to a file first, then extract. Piping curl into tar would mask a
# failed download as a tar error and hides curl's exit status behind tar's.
# The tarball is ~430 MB but never reaches a layer: the whole script runs in
# one RUN, and we delete it below.
se_ok=no
for i in 1 2 3; do
  if curl -fsSL -o /tmp/storageexplorer.tar.gz "$SE_URL"; then
    se_ok=yes
    break
  fi
  echo "Storage Explorer download attempt $i failed, retrying..."
  sleep 3
done
[ "$se_ok" = yes ] || { echo "ERROR: failed to download Storage Explorer after 3 attempts"; exit 1; }

# The tarball extracts FLAT (no top-level directory), so extract straight into
# the target dir — same layout the PKGBUILD's package() assumed.
rm -rf /opt/StorageExplorer
mkdir -p /opt/StorageExplorer
tar xzf /tmp/storageexplorer.tar.gz -C /opt/StorageExplorer
rm -f /tmp/storageexplorer.tar.gz

# Assert gate: the two paths the .desktop below hard-codes must exist. Without
# this, an upstream layout change would produce an image whose launcher points
# at nothing, and the failure would only show up on Dimitri's laptop.
for se_path in StorageExplorer resources/app/out/app/icon.png; do
  if [ ! -e "/opt/StorageExplorer/$se_path" ]; then
    echo "ASSERT FAIL: /opt/StorageExplorer/$se_path missing — upstream tarball layout changed"
    exit 1
  fi
done
echo "INFO: Storage Explorer version $(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' /opt/StorageExplorer/resources/app/package.json | head -1)"

# ─── storageexplorer host-export workaround ─────────────────────────────────
# distrobox-export --app <name> uses a CASE-SENSITIVE grep against Exec= and
# Name= in each .desktop file to find the entry. Upstream's own naming is
# mixed-case:
#   Exec=env DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 StorageExplorer
#   Name=Microsoft Azure Storage Explorer
# Neither line contains the literal "storageexplorer" (lowercase), so
# `distrobox-export --app storageexplorer` — what dotfiles' init_hook calls
# based on the .desktop *filename* — fails with "cannot find any desktop
# files". The other apps work because their binary basename is already
# lowercase and appears in Exec=.
#
# Fix: add a lowercase symlink so `env ... storageexplorer` resolves to the
# real binary, then write the Exec= line using that lowercase name. Because we
# now author the .desktop ourselves, this is written correctly up front rather
# than sed-patched afterwards. Path= and Icon= still use the real
# /opt/StorageExplorer (mixed case) filesystem path.
ln -sf /opt/StorageExplorer/StorageExplorer /usr/bin/StorageExplorer
ln -sf /opt/StorageExplorer/StorageExplorerExe /usr/bin/StorageExplorerExe
ln -sf /opt/StorageExplorer/StorageExplorer /usr/bin/storageexplorer

# NO Path= line, deliberately. The AUR .desktop carried `Path=/opt/StorageExplorer`
# and it is actively harmful once exported: distrobox-export copies the entry to
# the HOST, where the launcher chdir()s BEFORE running distrobox-enter. /opt/
# StorageExplorer only exists inside the container, so the host launcher aborts
# with "Failed to change to directory" and the app never starts — while running
# the same Exec by hand works fine, which makes it look like a launcher bug.
# Storage Explorer does not need that cwd (verified by running it from $HOME).
# The assert gate further down rejects any Path= in an exported .desktop.
#
# DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 works around an ICU version mismatch
# between the bundled .NET and rolling Arch's icu. Carried over from the AUR
# .desktop; removing it makes the app fail to start.
cat > /usr/share/applications/storageexplorer.desktop <<'SEDESKTOP'
[Desktop Entry]
Type=Application
Version=1.0
Name=Microsoft Azure Storage Explorer
Comment=Microsoft Azure Storage Explorer is a standalone app from Microsoft that allows you to easily work with Azure Storage data on Windows, macOS and Linux.
Exec=env DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 storageexplorer
Icon=/opt/StorageExplorer/resources/app/out/app/icon.png
Terminal=false
Categories=Development;Network;
SEDESKTOP

# ─── TickTick (upstream .deb — deliberately NOT the AUR) ────────────────────
# Installed directly from TickTick's official amd64 .deb redirect rather than
# the AUR `ticktick` package so weekly rebuilds always ship the true latest
# upstream release with zero AUR maintainer lag. The AUR PKGBUILD does the same
# unpack of upstream's .deb into /opt/TickTick + /usr/share and installs a
# wrapper at /usr/bin/ticktick.
pacman -S --noconfirm --needed \
  gtk3 libnotify nss libxss libxtst xdg-utils \
  at-spi2-core util-linux-libs libappindicator libsecret

TT_URL=$(curl -fsSI -o /dev/null -w '%{url_effective}' -L \
  'https://www.ticktick.com/static/getApp/download?type=linux_deb_x64')
case "$TT_URL" in
  https://*.deb) ;;
  *)
    echo "ERROR: could not resolve a TickTick .deb download URL (got '$TT_URL')"
    exit 1
    ;;
esac
echo "INFO: installing TickTick from $TT_URL"

TT_TMP=$(mktemp -d /tmp/ticktick.XXXXXX)
tt_ok=no
for i in 1 2 3; do
  if curl -fsSL -o "$TT_TMP/ticktick.deb" "$TT_URL"; then
    tt_ok=yes
    break
  fi
  echo "TickTick download attempt $i failed, retrying..."
  sleep 3
done
if [ "$tt_ok" != yes ]; then
  rm -rf "$TT_TMP"
  echo "ERROR: failed to download TickTick after 3 attempts"
  exit 1
fi

(cd "$TT_TMP" && ar x ticktick.deb)
tt_data_tar=""
for candidate in "$TT_TMP"/data.tar.*; do
  if [ -f "$candidate" ]; then
    tt_data_tar="$candidate"
    break
  fi
done
if [ -z "$tt_data_tar" ]; then
  rm -rf "$TT_TMP"
  echo "ERROR: TickTick .deb did not contain a data.tar.* archive"
  exit 1
fi

rm -rf /opt/TickTick
tar --no-same-owner --no-overwrite-dir -xf "$tt_data_tar" -C /
rm -rf "$TT_TMP"

for tt_path in \
  /opt/TickTick/ticktick \
  /opt/TickTick/chrome-sandbox \
  /usr/share/applications/ticktick.desktop \
  /usr/share/icons/hicolor/256x256/apps/ticktick.png; do
  if [ ! -e "$tt_path" ]; then
    echo "ASSERT FAIL: $tt_path missing — upstream TickTick .deb layout changed"
    exit 1
  fi
done

# SUID chrome-sandbox required by bundled Electron runtime.
chmod 4755 /opt/TickTick/chrome-sandbox

cat > /usr/bin/ticktick <<'TTWRAPPER'
#!/bin/sh
exec /opt/TickTick/ticktick "$@"
TTWRAPPER
chmod 0755 /usr/bin/ticktick

# Normalize primary Exec= to the /usr/bin/ticktick wrapper while keeping %U
# so apply_wayland_flags inserts Wayland/Ozone flags right before %U.
sed -i '0,/^Exec=/ s|^Exec=.*|Exec=/usr/bin/ticktick %U|' /usr/share/applications/ticktick.desktop
if ! grep -q '^Exec=/usr/bin/ticktick %U$' /usr/share/applications/ticktick.desktop; then
  echo "ASSERT FAIL: failed to normalize Exec= in /usr/share/applications/ticktick.desktop"
  grep '^Exec=' /usr/share/applications/ticktick.desktop || true
  exit 1
fi

if ! tt_ldd=$(ldd /opt/TickTick/ticktick 2>&1); then
  echo "ASSERT FAIL: ldd /opt/TickTick/ticktick failed:"
  printf '%s\n' "$tt_ldd"
  exit 1
fi
if printf '%s\n' "$tt_ldd" | grep -q "not found"; then
  echo "ASSERT FAIL: /opt/TickTick/ticktick has unresolved shared libraries:"
  printf '%s\n' "$tt_ldd" | grep "not found"
  exit 1
fi
echo "INFO: /opt/TickTick/ticktick links cleanly"

# ─── libreoffice host-export workaround ─────────────────────────────────────
# Same case-sensitive-grep trap as storageexplorer. LibreOffice's .desktop
# files have:
#   Exec=...libreoffice --writer %U     (component is a flag, not a hyphenated name)
#   Name=LibreOffice Writer             (space + mixed case)
# Neither contains the literal "libreoffice-writer" (lowercase, hyphenated)
# that `distrobox-export --app libreoffice-writer` greps for. dotfiles' init
# hook calls distrobox-export with the .desktop basename, so every
# libreoffice-* entry fails with "cannot find any desktop files" without
# this workaround.
#
# Fix: per user-facing component, create a wrapper script at
# /usr/bin/libreoffice-<comp> that execs libreoffice with the right flag,
# then rewrite the primary Exec= line in the matching .desktop to invoke
# the wrapper. The literal "libreoffice-<comp>" now appears in Exec=,
# satisfying distrobox-export's grep. Functionality is unchanged.
#
# Components handled: base, calc, draw, impress, math, writer, startcenter.
# libreoffice-xsltfilter is an internal dev tool (XSLT filter editor), not a
# user app — added to EXPORT_SKIP further down so it's omitted from the
# export list rather than wrapped.
for entry in base:--base calc:--calc draw:--draw impress:--impress \
             math:--math writer:--writer startcenter:; do
  lo_name="${entry%%:*}"
  lo_flag="${entry##*:}"
  [ "$lo_flag" = "$lo_name" ] && lo_flag=""  # startcenter form `name:` → empty flag
  lo_wrapper="/usr/bin/libreoffice-${lo_name}"
  lo_desktop="/usr/share/applications/libreoffice-${lo_name}.desktop"

  if [ ! -f "$lo_desktop" ]; then
    echo "ERROR: $lo_desktop missing — libreoffice install incomplete"
    exit 1
  fi

  cat > "$lo_wrapper" <<WRAPPER
#!/bin/sh
exec /usr/bin/libreoffice ${lo_flag} "\$@"
WRAPPER
  chmod +x "$lo_wrapper"

  if [ -n "$lo_flag" ]; then
    # Components with a flag: replace every `libreoffice --<flag>` occurrence
    # (covers both the primary Exec line and any Desktop Action Exec lines)
    # with the wrapper. The wrapper enforces the flag, so dropping it from
    # the Exec is safe.
    sed -i -E "s|libreoffice ${lo_flag}|libreoffice-${lo_name}|g" "$lo_desktop"
  else
    # startcenter: bare `libreoffice <field-code>` invocation. Only rewrite
    # the primary Exec line (matched by the address regex — `libreoffice`
    # followed by whitespace then an XDG field code). The file also has
    # Action Exec lines like `libreoffice --writer` that must remain
    # unchanged; the address regex excludes them.
    sed -i -E "/^Exec=.*libreoffice[[:space:]]+%[fFuUcik]/ s|libreoffice |libreoffice-startcenter |" "$lo_desktop"
  fi

  # Assertion: the literal wrapper name must now appear in Exec= somewhere.
  if ! grep -qE "^Exec=.*libreoffice-${lo_name}" "$lo_desktop"; then
    echo "ASSERT FAIL: libreoffice-${lo_name} not present in any Exec= of $lo_desktop"
    grep '^Exec=' "$lo_desktop"
    exit 1
  fi
  echo "INFO: wrapped libreoffice-${lo_name} (flag='${lo_flag}')"
done

# ─── Wayland flag patcher (preemptive) ──────────────────────────────────────
# Applied to every Electron app's primary .desktop Exec= line so the apps
# run as Wayland-native windows on niri (no XWayland fallback) and can use
# the xdg-desktop-portal + PipeWire pipeline for screen sharing.
#
# Flags chosen:
#   --ozone-platform-hint=auto         picks Wayland when available, X11 else
#   WaylandWindowDecorations           client-side decorations on Wayland
#   WebRTCPipeWireCapturer +
#   --enable-webrtc-pipewire-capturer  screen share via PipeWire (required on
#                                      Wayland; X11 capture is blocked there)
#
# Explicitly NOT included: VA-API hardware video decode flags. The NVIDIA
# VA-API shim (libva-nvidia-driver) is brittle, has known visual glitches,
# and none of these apps decode meaningful video — zero practical benefit
# and meaningful crash risk on the P14s RTX laptop. NVIDIA GPU compositing
# still works via the host driver libs mounted by `distrobox create --nvidia`.
WAYLAND_FLAGS="--ozone-platform-hint=auto --enable-features=WaylandWindowDecorations,WebRTCPipeWireCapturer --enable-webrtc-pipewire-capturer"

apply_wayland_flags() {
  desktop_path="$1"
  [ -f "$desktop_path" ] || { echo "WARN: $desktop_path not found, skipping flag patch"; return 0; }

  # Idempotency: skip if already patched
  if grep -q -- "--ozone-platform-hint=auto" "$desktop_path"; then
    echo "INFO: $desktop_path already patched"
    return 0
  fi

  # Insert flags as the LAST positional args to the actual binary, i.e. just
  # before any XDG field code (%f %F %u %U %c %i %k), or appended to the end
  # if no field code is present. This is wrapper-agnostic: works for direct
  # binary Exec lines AND for env/sh/bash-prefixed Exec lines where the first
  # token is a wrapper, not the binary we want to flag.
  #
  # Wrong pattern (what we used to do): treat the first whitespace-separated
  # token as the binary and insert flags right after it. That broke
  # `Exec=env VAR=val realbinary` because `env` got the flags instead of
  # `realbinary`, and env doesn't understand --ozone-platform-hint.
  if grep -qE "^Exec=.*[[:space:]]+%[fFuUcik]" "$desktop_path"; then
    # Field code present — insert flags right before it
    sed -i -E "s|^(Exec=.*[^[:space:]])([[:space:]]+%[fFuUcik])|\1 ${WAYLAND_FLAGS}\2|" "$desktop_path"
  else
    # No field code — append flags at end of Exec line
    sed -i -E "s|^(Exec=.*[^[:space:]])[[:space:]]*\$|\1 ${WAYLAND_FLAGS}|" "$desktop_path"
  fi

  # Post-patch sanity: the first token after Exec= must NOT be one of our
  # flags. If it is, the sed didn't match anything sensible and the entry
  # is corrupted — fail loudly so the build halts.
  first_token=$(awk -F= '/^Exec=/{print $2; exit}' "$desktop_path" | awk '{print $1}')
  case "$first_token" in
    --*) echo "ASSERT FAIL: patched Exec= starts with a flag ($first_token) in $desktop_path"; return 1 ;;
  esac

  echo "INFO: patched $desktop_path"
}

# ─── Host environment variable injector ────────────────────────────────────
# distrobox init=true shadows the host dbus session bus inside the container.
# Apps that need gnome-keyring (org.freedesktop.secrets) — every Chromium and
# Electron app storing passwords/tokens — must have DBUS_SESSION_BUS_ADDRESS
# pointing at the host bus via /run/host/run/user/1000/bus.
#
# Separately, Chromium/Electron's KeyStorageLinux::SelectBackend checks
# XDG_CURRENT_DESKTOP for the substring "GNOME" to decide whether to use
# gnome-keyring. niri alone triggers the plaintext fallback. Setting
# XDG_CURRENT_DESKTOP=niri:GNOME satisfies the check while keeping niri
# as the primary desktop identifier.

HOST_ENV_VARS="DBUS_SESSION_BUS_ADDRESS=unix:path=/run/host/run/user/1000/bus XDG_CURRENT_DESKTOP=niri:GNOME"

apply_host_env_vars() {
  desktop_path="$1"
  [ -f "$desktop_path" ] || { echo "WARN: $desktop_path not found, skipping env injection"; return 0; }

  # Idempotency: skip if already injected
  if grep -q "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/host/run/user" "$desktop_path"; then
    echo "INFO: $desktop_path already has host env vars"
    return 0
  fi

  # Two shapes to handle:
  #   Exec=cmd args...           → Exec=env DBUS_... XDG_... cmd args...
  #   Exec=env VAR=val cmd ...   → Exec=env DBUS_... XDG_... VAR=val cmd ...
  # New vars go BEFORE any existing env vars so they take precedence.
  if grep -qE "^Exec=env " "$desktop_path"; then
    # Already has env wrapper — insert our vars right after "env "
    sed -i -E "s|^(Exec=env )(.*)\$|\1${HOST_ENV_VARS} \2|" "$desktop_path"
  else
    # No env wrapper — add one before the command
    sed -i -E "s|^Exec=(.+)\$|Exec=env ${HOST_ENV_VARS} \1|" "$desktop_path"
  fi

  echo "INFO: injected host env vars into $desktop_path"
}

# ─── Discover-then-assert export list ───────────────────────────────────────
# For each installed app package, ask pacman for its real .desktop file
# basenames. Write those to /etc/distrobox-export.list. Then assert each
# entry resolves — build fails if any expected app has no .desktop on disk
# (which would mean the host export would silently miss it).
#
# Two categories drive whether Chromium/Ozone Wayland flags get patched in:
#
#   ELECTRON_PACKAGES — Chromium-based apps. .desktop Exec lines get the
#                       --ozone-platform-hint=auto + PipeWire capture flags.
#                       Add new Electron apps here.
#
#   NATIVE_PACKAGES   — Non-Chromium apps (Qt, GTK, etc.) that would BREAK
#                       if those flags were appended. LibreOffice's soffice
#                       would treat them as filenames and the launchers
#                       would error out. Add new native apps here.
#
# BOTH lists get host env-var injection (DBUS bus + XDG_CURRENT_DESKTOP) and
# BOTH feed the same export list + assert gate.

# NOTE: localsend-bin was previously (wrongly) listed in ELECTRON_PACKAGES.
# LocalSend is Flutter/GTK, not Chromium, so the Ozone flags below were never
# valid for it. It now ships from ubuntu-gui-toolbox instead — see above.
# anytype-bin and ferdium-bin removed 2026-07-13 (unused; ferdium also broke CI).
# storageexplorer and ticktick are NOT listed here: both are installed from
# upstream archives above, so `pacman -Ql` finds nothing and
# discover_and_register would hard-fail. Both are registered explicitly
# further down, the same way darktable is — WITH Wayland flags, because both
# are Electron apps.
ELECTRON_PACKAGES="obsidian legcord-bin polypane bruno-bin"
NATIVE_PACKAGES="libreoffice-fresh"

# Discovered .desktop basenames in this list are omitted from the export
# list and not patched. Use for internal/dev .desktops a package ships
# that shouldn't reach the host launcher.
EXPORT_SKIP="libreoffice-xsltfilter"

discover_and_register() {
  pkg="$1"
  patch_wayland="$2"  # "yes" → apply_wayland_flags; anything else → skip
  echo "── discovering .desktop files for $pkg (wayland-flags=$patch_wayland) ──"
  desktop_files=$(pacman -Ql "$pkg" 2>/dev/null \
    | awk '$2 ~ "^/usr/share/applications/.+\\.desktop$" {print $2}')

  if [ -z "$desktop_files" ]; then
    echo "ERROR: no /usr/share/applications/*.desktop file found in package $pkg"
    echo "       This means the export list would silently miss this app."
    echo "       Investigate: pacman -Ql $pkg"
    exit 1
  fi

  for d in $desktop_files; do
    base=$(basename "$d" .desktop)
    case " $EXPORT_SKIP " in
      *" $base "*)
        echo "  skip (EXPORT_SKIP): $base"
        continue
        ;;
    esac
    echo "  found: $base"
    echo "$base" >> "$EXPORT_LIST_TMP"
    if [ "$patch_wayland" = "yes" ]; then
      apply_wayland_flags "$d"
    fi
    apply_host_env_vars "$d"
  done
}

EXPORT_LIST_TMP=$(mktemp)
for pkg in $ELECTRON_PACKAGES; do
  discover_and_register "$pkg" "yes"
done
for pkg in $NATIVE_PACKAGES; do
  discover_and_register "$pkg" "no"
done

# ─── storageexplorer export-list registration (installed outside pacman) ────
# Same explicit-registration pattern as darktable below, for a different
# reason: darktable is opted out of auto-discovery because its basename is
# reverse-DNS; storageexplorer is opted out because pacman does not own it at
# all. Electron app → Wayland/Ozone flags DO apply here.
if [ ! -f /usr/share/applications/storageexplorer.desktop ]; then
  echo "ERROR: storageexplorer.desktop not found — tarball install did not complete"
  exit 1
fi
apply_wayland_flags /usr/share/applications/storageexplorer.desktop
apply_host_env_vars /usr/share/applications/storageexplorer.desktop
echo storageexplorer >> "$EXPORT_LIST_TMP"

# ─── ticktick export-list registration (installed outside pacman) ───────────
# Same explicit-registration pattern as storageexplorer above: installed from
# the official upstream .deb rather than pacman/AUR. Electron app → Wayland +
# host env vars apply.
if [ ! -f /usr/share/applications/ticktick.desktop ]; then
  echo "ERROR: ticktick.desktop not found — .deb install did not complete"
  exit 1
fi
apply_wayland_flags /usr/share/applications/ticktick.desktop
apply_host_env_vars /usr/share/applications/ticktick.desktop
echo ticktick >> "$EXPORT_LIST_TMP"

# ─── darktable export-list registration (reverse-DNS .desktop trap) ─────────
# darktable ships /usr/share/applications/org.darktable.darktable.desktop with
# Name=darktable / Exec=darktable. distrobox-export --app greps Exec=/Name= for
# the export-list entry string (same trap as storageexplorer/libreoffice above);
# the reverse-DNS basename "org.darktable.darktable" appears in NEITHER line, so
# exporting by that basename would silently find nothing on the host. Normalize
# the launcher to darktable.desktop so the list entry is the literal "darktable"
# that Exec=darktable already contains, then register it explicitly (it is not in
# NATIVE_PACKAGES precisely to avoid the auto-discovered reverse-DNS basename).
# Native app → no Wayland/Ozone flags; host env vars injected for parity.
if [ -f /usr/share/applications/org.darktable.darktable.desktop ]; then
  mv /usr/share/applications/org.darktable.darktable.desktop \
     /usr/share/applications/darktable.desktop
fi
if [ ! -f /usr/share/applications/darktable.desktop ]; then
  echo "ERROR: darktable.desktop not found after install — package layout changed"
  exit 1
fi
apply_host_env_vars /usr/share/applications/darktable.desktop
echo darktable >> "$EXPORT_LIST_TMP"

# Dedupe and write final list
sort -u "$EXPORT_LIST_TMP" > /etc/distrobox-export.list
rm -f "$EXPORT_LIST_TMP"

# Assertion gate: every line in the list must resolve to a real .desktop
echo "── asserting /etc/distrobox-export.list entries resolve ──"
while IFS= read -r app; do
  [ -z "$app" ] && continue
  if [ ! -f "/usr/share/applications/${app}.desktop" ]; then
    echo "ASSERT FAIL: /usr/share/applications/${app}.desktop missing for list entry '$app'"
    exit 1
  fi
  # Path= is fatal for an exported entry. distrobox-export copies the .desktop to
  # the host, and the host launcher chdir()s to Path= before exec'ing
  # distrobox-enter. Any container-only directory there makes the launcher fail
  # silently-ish ("Failed to change to directory") while a hand-run Exec still
  # works — a confusing split that cost a debugging session on 2026-09-07.
  if grep -q "^Path=" "/usr/share/applications/${app}.desktop"; then
    echo "ASSERT FAIL: ${app}.desktop has a Path= line:"
    grep "^Path=" "/usr/share/applications/${app}.desktop"
    echo "             Exported entries run on the HOST, which cannot chdir into a"
    echo "             container-only directory. Remove Path= or the app will not"
    echo "             start from the host launcher."
    exit 1
  fi
  echo "  ok: $app"
done < /etc/distrobox-export.list

echo "── final /etc/distrobox-export.list ──"
cat /etc/distrobox-export.list

# ─── Cleanup ────────────────────────────────────────────────────────────────
sudo -u builder yay -Sc --noconfirm
sudo -u builder yay -Scc --noconfirm
rm -rf /home/builder/.cache/yay
pacman -Sc --noconfirm
pacman -Scc --noconfirm
