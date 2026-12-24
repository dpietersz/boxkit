"""TickTick udx-toolbox contract and image smoke tests.

Static tests always run against scripts/udx-toolbox.sh.
Container smoke tests run when UDX_TEST_IMAGE is set (e.g. udx-toolbox:test).
"""
import os
from pathlib import Path
import re
import subprocess
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/udx-toolbox.sh"


class TickTickScriptContractTests(unittest.TestCase):
  @classmethod
  def setUpClass(cls):
    cls.script_text = SCRIPT.read_text(encoding="utf-8")

  def test_resolves_official_deb_redirect_and_validates_url(self):
    self.assertIn(
      "https://www.ticktick.com/static/getApp/download?type=linux_deb_x64",
      self.script_text,
    )
    self.assertRegex(self.script_text, r"https://\*\.deb")

  def test_installs_arch_runtime_dependencies(self):
    required_pkgs = (
      "gtk3",
      "libnotify",
      "nss",
      "libxss",
      "libxtst",
      "xdg-utils",
      "at-spi2-core",
      "util-linux-libs",
      "libappindicator",
      "libsecret",
    )
    for pkg in required_pkgs:
      with self.subTest(pkg=pkg):
        self.assertRegex(
          self.script_text,
          rf"(?<![\w-]){re.escape(pkg)}(?![\w-])",
        )

  def test_extracts_dynamic_data_tar_and_cleans_temp_dir(self):
    self.assertIn("data.tar.*", self.script_text)
    self.assertRegex(self.script_text, r"rm -rf \"\$TT_TMP\"")

  def test_sets_sandbox_suid_wrapper_and_ldd_gate(self):
    self.assertIn("chmod 4755 /opt/TickTick/chrome-sandbox", self.script_text)
    self.assertIn("/usr/bin/ticktick", self.script_text)
    self.assertIn("ldd /opt/TickTick/ticktick", self.script_text)
    # ldd exit status must be checked explicitly, not masked by a pipe into grep.
    self.assertRegex(self.script_text, r"if ! \w+=\$\(ldd /opt/TickTick/ticktick")
    self.assertNotRegex(self.script_text, r"ldd /opt/TickTick/ticktick[^|\n]*\|")

  def test_registers_ticktick_for_wayland_host_env_and_export(self):
    self.assertIn(
      "apply_wayland_flags /usr/share/applications/ticktick.desktop",
      self.script_text,
    )
    self.assertIn(
      "apply_host_env_vars /usr/share/applications/ticktick.desktop",
      self.script_text,
    )
    self.assertIn('echo ticktick >> "$EXPORT_LIST_TMP"', self.script_text)


@unittest.skipUnless(
  os.environ.get("UDX_TEST_IMAGE"),
  "Set UDX_TEST_IMAGE to run container smoke tests",
)
class TickTickImageSmokeTests(unittest.TestCase):
  def run_in_image(self, *cmd):
    image = os.environ["UDX_TEST_IMAGE"]
    result = subprocess.run(
      ["podman", "run", "--rm", image, *cmd],
      text=True,
      capture_output=True,
    )
    self.assertEqual(
      result.returncode,
      0,
      f"Command {cmd!r} failed:\nstdout:\n{result.stdout}\nstderr:\n{result.stderr}",
    )
    return result.stdout

  def test_export_list_contains_ticktick(self):
    export_list = self.run_in_image("cat", "/etc/distrobox-export.list")
    entries = [line.strip() for line in export_list.splitlines() if line.strip()]
    self.assertIn("ticktick", entries)

  def test_binary_wrapper_sandbox_and_ldd_clean(self):
    output = self.run_in_image(
      "sh",
      "-c",
      """
      set -e
      test -x /opt/TickTick/ticktick
      test -x /usr/bin/ticktick
      sandbox_mode=$(stat -c '%a' /opt/TickTick/chrome-sandbox)
      echo "SANDBOX_MODE=$sandbox_mode"
      ldd_out=$(ldd /opt/TickTick/ticktick)
      if echo "$ldd_out" | grep -q "not found"; then
        echo "MISSING_LIBS:"
        echo "$ldd_out" | grep "not found"
        exit 1
      fi
      echo "LDD_OK=yes"
      leftover=$(find /tmp -maxdepth 1 -name 'ticktick*' 2>/dev/null)
      echo "LEFTOVER=$leftover"
      """,
    )
    self.assertIn("SANDBOX_MODE=4755", output)
    self.assertIn("LDD_OK=yes", output)
    self.assertIn("LEFTOVER=\n", output)

  def test_desktop_entry_and_icons_valid(self):
    desktop = self.run_in_image("cat", "/usr/share/applications/ticktick.desktop")
    self.assertNotIn("\nPath=", "\n" + desktop)
    self.assertIn("Icon=ticktick", desktop)

    exec_lines = [line for line in desktop.splitlines() if line.startswith("Exec=")]
    self.assertEqual(len(exec_lines), 1, f"Expected 1 Exec= line, got: {exec_lines}")
    exec_line = exec_lines[0]
    for expected in (
      "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/host/run/user/1000/bus",
      "XDG_CURRENT_DESKTOP=niri:GNOME",
      "/usr/bin/ticktick",
      "--ozone-platform-hint=auto",
      "%U",
    ):
      self.assertIn(expected, exec_line)

    self.run_in_image("test", "-f", "/usr/share/icons/hicolor/256x256/apps/ticktick.png")


if __name__ == "__main__":
  unittest.main()
