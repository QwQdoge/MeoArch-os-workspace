from pathlib import Path
import struct
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
PROFILE = ROOT / "meoarch-os/profiledef.sh"
GRUB = ROOT / "meoarch-os/grub/grub.cfg"
GRUB_LOOPBACK = ROOT / "meoarch-os/grub/loopback.cfg"
ARCHISO_HOOKS = ROOT / "meoarch-os/airootfs/etc/mkinitcpio.conf.d/archiso.conf"
PLYMOUTH_SCRIPT = ROOT / "themes/plymouth/meoarch/meoarch.script"
GENERATE_CONFIG = ROOT / "installer/backend/generate-config.py"
VERIFY_TARGET = ROOT / "installer/backend/verify-target.py"
SYNC_INSTALLER = ROOT / "scripts/sync-installer-to-airootfs.sh"
APPLY_TARGET = ROOT / "installer/backend/apply-target-customizations.sh"
GRUB_THEME = ROOT / "meoarch-os/grub/themes/meoarch/theme.txt"
GRUB_GENERATOR = ROOT / "meoarch-os/grub/themes/meoarch/generate-assets.sh"
GRUB_BRAND = ROOT / "meoarch-os/grub/themes/meoarch/brand.png"
GRUB_SPLASH = ROOT / "meoarch-os/grub/splash.png"
SYSLINUX_SPLASH = ROOT / "meoarch-os/syslinux/splash.png"
SYSLINUX_HEAD = ROOT / "meoarch-os/syslinux/archiso_head.cfg"
LIVE_MOTD = ROOT / "meoarch-os/airootfs/etc/motd"
BOOT_STATUS = ROOT / "installer/bin/meo-boot-status"
INSTALLER_SERVICE = ROOT / "meoarch-os/airootfs/etc/systemd/system/meoarch-installer.service"
TTY_GETTY = ROOT / "meoarch-os/airootfs/etc/systemd/system/getty@tty1.service.d/meoarch-tty.conf"
INSTALLER_MAIN = ROOT / "installer/app/main.cpp"
REPAIR_MAIN = ROOT / "repair/app/main.cpp"
LIVE_IWD_ENABLE = ROOT / "meoarch-os/airootfs/etc/systemd/system/multi-user.target.wants/iwd.service"
LIVE_SSHD_ENABLE = ROOT / "meoarch-os/airootfs/etc/systemd/system/multi-user.target.wants/sshd.service"
BUILD_ISO = ROOT / "scripts/build-iso.sh"
INSPECT_ISO = ROOT / "scripts/acceptance/40-inspect-iso.sh"
CANONICAL_LOGO = ROOT / "assets/icons/Logo.svg"




def png_size(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        raise AssertionError(f"not a PNG: {path}")
    return struct.unpack(">II", data[16:24])

def grub_kernel_options(title_prefix: str) -> str:
    active = False
    for line in GRUB.read_text(encoding="utf-8").splitlines():
        if line.startswith("menuentry "):
            active = title_prefix in line
            continue
        if active and line.lstrip().startswith("linux "):
            _, options = line.split("vmlinuz-linux", 1)
            return options.strip()
    raise AssertionError(f"missing GRUB kernel line for {title_prefix!r}")


class LiveBootContractTests(unittest.TestCase):
    def test_selection_box_fits_a_menu_row(self):
        theme = GRUB_THEME.read_text(encoding="utf-8")
        row_height = int(re.search(r"item_height\s*=\s*(\d+)", theme)[1])
        directory = GRUB_THEME.parent
        minimum_height = sum(png_size(directory / f"select_{part}.png")[1]
                             for part in ("n", "c", "s"))
        padding = int(re.search(r"item_padding\s*=\s*(\d+)", theme)[1])
        spacing = int(re.search(r"item_spacing\s*=\s*(\d+)", theme)[1])
        vertical_borders = (
            png_size(directory / "select_n.png")[1]
            + png_size(directory / "select_s.png")[1]
        )
        self.assertLessEqual(minimum_height + 2 * padding, row_height,
                             "Selection borders and padding must fit the menu row")
        self.assertLessEqual(minimum_height, row_height,
                             "GRUB nine-slice selection must not overlap neighbouring rows")
        self.assertLessEqual(vertical_borders, spacing,
                             "Selection top/bottom borders must fit inside item_spacing")

    def test_grub_theme_avoids_720p_overlap_and_hotkey_conflicts(self):
        theme = GRUB_THEME.read_text(encoding="utf-8")
        grub = GRUB.read_text(encoding="utf-8")
        loopback = GRUB_LOOPBACK.read_text(encoding="utf-8")

        # Header labels must offset past the fixed 117px brand logo height.
        self.assertIn("top = 3%+124", theme)
        self.assertIn('terminal-font: "MeoArch Mono Regular 16"', theme)
        self.assertIn('terminal-box: "terminal_box_*.png"', theme)
        self.assertIn('scrollbar_thumb = "scrollbar_thumb_*.png"', theme)
        self.assertIn("%d", theme)
        self.assertTrue((GRUB_THEME.parent / "meoarch-mono-regular-16.pf2").is_file())
        self.assertTrue((GRUB_THEME.parent / "meoarch-sans-regular-20.pf2").is_file())
        self.assertTrue((GRUB_THEME.parent / "meoarch-sans-bold-20.pf2").is_file())

        # GRUB reserves 'c' (console) and 'e' (edit); menu entries must not shadow them.
        for name, cfg in (("grub.cfg", grub), ("loopback.cfg", loopback)):
            self.assertNotIn("--hotkey c", cfg, f"{name} must not conflict with GRUB console key")
            self.assertNotIn("--hotkey e", cfg, f"{name} must not conflict with GRUB edit key")
        self.assertEqual(loopback.count("MeoArch OS - terminal only"), 1)

    def test_uefi_live_media_uses_themed_grub(self):
        profile = PROFILE.read_text(encoding="utf-8")
        self.assertIn("'bios.syslinux'", profile)
        self.assertIn("'uefi.grub'", profile)
        self.assertNotIn("'uefi.systemd-boot'", profile)

        grub = GRUB.read_text(encoding="utf-8")
        self.assertIn('set meoarch_theme_root="(${root})/boot/grub/themes/meoarch"', grub)
        self.assertIn('set theme="${meoarch_theme_root}/theme.txt"', grub)
        self.assertIn("export theme", grub)
        for relative in (
            "meoarch-os/grub/themes/meoarch/theme.txt",
            "meoarch-os/grub/themes/meoarch/brand.png",
            "meoarch-os/grub/themes/meoarch/meoarch-sans-regular-24.pf2",
            "meoarch-os/grub/themes/meoarch/meoarch-sans-bold-24.pf2",
        ):
            self.assertTrue((ROOT / relative).is_file(), relative)

    def test_iso_inspection_matches_uefi_grub_boot_contract(self):
        inspect = INSPECT_ISO.read_text(encoding="utf-8")
        self.assertIn("/boot/grub/grub.cfg", inspect)
        self.assertIn("/boot/grub/themes/meoarch/theme.txt", inspect)
        self.assertIn("/boot/grub/themes/meoarch/brand.png", inspect)
        self.assertNotIn("/loader/entries/01-archiso-linux.conf", inspect)
        self.assertNotIn("/loader/entries/02-archiso-repair-linux.conf", inspect)
        self.assertNotIn("/loader/entries/03-archiso-tty-linux.conf", inspect)

    def test_grub_visual_assets_use_canonical_logo_and_dynamic_menu(self):
        theme = GRUB_THEME.read_text(encoding="utf-8")
        generator = GRUB_GENERATOR.read_text(encoding="utf-8")
        logo = CANONICAL_LOGO.read_text(encoding="utf-8")

        self.assertEqual(png_size(GRUB_BRAND), (260, 117))
        self.assertEqual(png_size(GRUB_SPLASH), (1920, 1080))
        self.assertEqual(png_size(SYSLINUX_SPLASH), (640, 480))
        self.assertIn('fill="#B69DF8"', logo)
        self.assertIn('assets/icons/Logo.svg', generator)
        self.assertNotIn('-annotate', generator)
        self.assertIn('splash.png', generator)
        self.assertIn('syslinux/splash.png', generator)
        self.assertIn('left = 50%-130', theme)
        self.assertIn('left = 50%-380', theme)
        self.assertIn('width = 760', theme)
        self.assertNotIn('menu_pixmap_style = "panel_*.png"', theme)
        self.assertIn('desktop-image-scale-method: "crop"', theme)
        self.assertIn('desktop-image-h-align: "center"', theme)
        self.assertIn('desktop-image-v-align: "center"', theme)
        self.assertIn('selected_item_pixmap_style = "select_*.png"', theme)
        self.assertIn('selected_item_color = "#FFFFFF"', theme)

    def test_bios_menu_and_live_shell_keep_meoarch_product_language(self):
        syslinux = SYSLINUX_HEAD.read_text(encoding="utf-8")
        motd = LIVE_MOTD.read_text(encoding="utf-8")
        status = BOOT_STATUS.read_text(encoding="utf-8")

        self.assertIn("#ff6750a4", syslinux)
        self.assertIn("#ff49454f", syslinux)
        self.assertIn("NetworkManager", motd)
        self.assertIn("nmcli", motd)
        self.assertNotIn("iwctl", motd)
        self.assertNotIn("wiki.archlinux.org/title/Installation_guide", motd)
        self.assertIn('display_text = f"ERROR: {title} - {message}"', status)
        self.assertNotIn('ERROR:{unit_name}:{code}', status)

    def test_networkmanager_does_not_compete_with_standalone_iwd(self):
        packages = (ROOT / "meoarch-os/packages.x86_64").read_text(encoding="utf-8")
        self.assertIn("\nnetworkmanager\n", "\n" + packages + "\n")
        self.assertIn("\nwpa_supplicant\n", "\n" + packages + "\n")
        self.assertFalse(LIVE_IWD_ENABLE.exists())
        self.assertFalse(LIVE_IWD_ENABLE.is_symlink())

    def test_production_live_ssh_is_off_but_acceptance_can_enable_it(self):
        build = BUILD_ISO.read_text(encoding="utf-8")
        sshd_config = (ROOT / "meoarch-os/airootfs/etc/ssh/sshd_config.d/10-archiso.conf").read_text(encoding="utf-8")
        self.assertFalse(LIVE_SSHD_ENABLE.exists())
        self.assertFalse(LIVE_SSHD_ENABLE.is_symlink())
        self.assertIn("/usr/lib/systemd/system/sshd.service", build)
        self.assertIn("MEOARCH_ACCEPTANCE_SSH_PUBLIC_KEY", build)
        self.assertIn("PasswordAuthentication no", sshd_config)
        self.assertIn("PermitRootLogin no", sshd_config)

    def test_build_defers_custom_airootfs_overlay_until_after_pacstrap(self):
        build = BUILD_ISO.read_text(encoding="utf-8")
        self.assertIn("meoarch-airootfs-overlay.tar", build)
        self.assertIn('"${repo_root}/scripts/verify-staging-provenance.sh"', build)
        self.assertLess(build.index('"${repo_root}/scripts/verify-staging-provenance.sh"'), build.index('mkarchiso -v'))
        self.assertIn("customize_airootfs.sh", build)
        self.assertIn('file_permissions=()', build)
        self.assertIn('source /root/meoarch-profiledef.sh', build)
        self.assertIn('chown -fhR --', build)
        self.assertIn('chown -hR 1000:1000 /home/live/.ssh', build)
        self.assertIn("--exclude='./etc/resolv.conf'", build)
        self.assertIn('ln -s "${resolv_link}" "${airootfs_root}/etc/resolv.conf"', build)
        self.assertIn("--exclude='./etc/passwd'", build)
        self.assertIn('cp -a "${account_seed_dir}/." "${airootfs_root}/etc/"', build)
        self.assertIn("--exclude='./etc/mkinitcpio.conf.d/archiso.conf'", build)
        self.assertIn('cp -a "${mkinitcpio_seed}" "${airootfs_root}/etc/mkinitcpio.conf.d/archiso.conf"', build)
        self.assertIn("pacman-bootstrap-hooks", build)
        self.assertIn("--exclude='./etc/pacman.d/hooks/*.hook'", build)
        self.assertIn("tar -C / -xpf /root/meoarch-airootfs-overlay.tar", build)

    def test_normal_and_repair_entries_keep_plymouth_kernel_contract(self):
        expected = (
            "archisobasedir=%INSTALL_DIR% archisosearchuuid=%ARCHISO_UUID% "
            "meoarch.mode=install meoarch.session=plasma quiet splash loglevel=3 rd.udev.log_level=3 "
            "vt.global_cursor_default=0 plymouth.enable=1"
        )
        self.assertEqual(
            grub_kernel_options('Install MeoArch OS - graphical setup'),
            expected,
        )
        self.assertEqual(
            grub_kernel_options('Meo AI - install or repair'),
            expected.replace("meoarch.mode=install", "meoarch.mode=ai"),
        )

    def test_tty_mode_has_tty1_without_starting_cage(self):
        grub = GRUB.read_text(encoding="utf-8")
        loopback = GRUB_LOOPBACK.read_text(encoding="utf-8")
        syslinux = (ROOT / "meoarch-os/syslinux/archiso_sys-linux.cfg").read_text(encoding="utf-8")
        getty = TTY_GETTY.read_text(encoding="utf-8")

        tty_args = "meoarch.mode=tty systemd.unit=multi-user.target plymouth.enable=0 systemd.show_status=1 loglevel=4 vt.global_cursor_default=1"
        self.assertIn("MeoArch OS - terminal only", grub)
        self.assertIn(tty_args, grub)
        self.assertIn(tty_args, loopback)
        self.assertIn(tty_args, syslinux)
        self.assertIn("ConditionKernelCommandLine=meoarch.mode=tty", getty)
        self.assertIn("--autologin root", getty)
        self.assertFalse((ROOT / "meoarch-os/airootfs/etc/systemd/system/getty@tty1.service").exists())

    def test_plymouth_ready_waits_for_first_qt_frame(self):
        unit = INSTALLER_SERVICE.read_text(encoding="utf-8")
        installer = INSTALLER_MAIN.read_text(encoding="utf-8")
        repair = REPAIR_MAIN.read_text(encoding="utf-8")

        self.assertIn("Type=notify", unit)
        self.assertIn("NotifyAccess=all", unit)
        self.assertIn("ExecStartPost=/usr/lib/meoarch/meo-boot-status stage ready", unit)
        self.assertIn("StartLimitIntervalSec=30s", unit)
        self.assertIn("StartLimitBurst=3", unit)
        self.assertIn("&QQuickWindow::frameSwapped", installer)
        self.assertIn("&QQuickWindow::frameSwapped", repair)
        self.assertIn('QStringLiteral("/usr/bin/systemd-notify")', installer)
        self.assertIn('QStringLiteral("/usr/bin/systemd-notify")', repair)
        self.assertIn('QStringLiteral("--ready")', installer)
        self.assertIn('QStringLiteral("--ready")', repair)
        self.assertNotIn('startDetached(QStringLiteral("/usr/lib/meoarch/meo-boot-status")', repair)
        self.assertIn("QTimer::singleShot(20000", installer)
        self.assertIn("QTimer::singleShot(20000", repair)
        self.assertIn("app.exit(70)", installer)
        self.assertIn("app.exit(70)", repair)

    def test_loopback_install_and_repair_keep_quiet_plymouth_handoff(self):
        loopback = GRUB_LOOPBACK.read_text(encoding="utf-8")
        common = "quiet splash loglevel=3 rd.udev.log_level=3 vt.global_cursor_default=0 plymouth.enable=1"
        self.assertIn(f"meoarch.mode=install meoarch.session=plasma {common}", loopback)
        self.assertIn(f"meoarch.mode=ai meoarch.session=plasma {common}", loopback)
        # The speech-reader path intentionally stays unsilenced.
        speech_line = next(
            line for line in loopback.splitlines()
            if "meoarch.mode=install meoarch.session=plasma accessibility=on" in line
        )
        self.assertNotIn(" quiet ", speech_line)
        self.assertNotIn(" splash ", speech_line)

    def test_installed_grub_theme_keeps_its_background_asset(self):
        theme = (ROOT / "meoarch-os/grub/themes/meoarch/theme.txt").read_text(encoding="utf-8")
        sync = SYNC_INSTALLER.read_text(encoding="utf-8")
        apply = APPLY_TARGET.read_text(encoding="utf-8")
        verify = VERIFY_TARGET.read_text(encoding="utf-8")
        self.assertIn('desktop-image: "splash.png"', theme)
        self.assertTrue((ROOT / "meoarch-os/grub/themes/meoarch/splash.png").is_file())
        self.assertIn('boot-splash.png', sync)
        self.assertIn('boot_splash_source', apply)
        self.assertIn('"boot/grub/splash.png"', verify)

    def test_live_initramfs_and_theme_keep_plymouth_enabled(self):
        hooks = ARCHISO_HOOKS.read_text(encoding="utf-8")
        self.assertIn("udev plymouth", hooks)
        script = PLYMOUTH_SCRIPT.read_text(encoding="utf-8")
        self.assertIn('logo_image = Image("logo.png")', script)
        self.assertIn("logo_glow_image = logo_image.Scale", script)
        self.assertIn("Math.Cos(frame_count * 0.08)", script)
        self.assertIn("Plymouth.SetBootProgressFunction", script)
        self.assertIn("Plymouth.SetQuitFunction", script)

    def test_installed_system_bootloader_stays_on_verified_grub_contract(self):
        """Do not silently claim Limine before the installed-VM gate exists."""
        generate = GENERATE_CONFIG.read_text(encoding="utf-8")
        verify = VERIFY_TARGET.read_text(encoding="utf-8")
        self.assertIn('"bootloader": "Grub"', generate)
        self.assertIn("boot/grub/grub.cfg", verify)
        self.assertIn("grubx64.efi", verify)
        self.assertNotIn('"bootloader": "Limine"', generate)
        self.assertNotIn("limine.conf", verify)


if __name__ == "__main__":
    unittest.main()
