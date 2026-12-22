# Omarchy on CachyOS (Experimental)

An experimental, unofficial, community-maintained installer that adds Omarchy 4 to an **existing CachyOS x86_64 system** — no formatting, no repartitioning, no bootloader replacement. It installs Omarchy's **stable** packages only for what Omarchy owns, while CachyOS/Arch rolling supplies everything Arch publishes. It is not an official Omarchy installer or a replacement for the ISO.

## What it does

- Installs on an already working CachyOS system: it does not format disks, partition, or install a bootloader.
- Installs the core Omarchy desktop from `[omarchy]` stable (`https://pkgs.omarchy.org/stable/$arch`) and takes **every Arch-published dependency** (Hyprland, aquamarine, wlroots, quickshell, greetd, WirePlumber, etc.) from CachyOS rolling repositories. Packages are selected with explicit `repo/package` targets, so repository ordering cannot accidentally pull an older frozen Omarchy build over a rolling CachyOS build.
- **Disables `[omarchy]` after installation** (the block is left commented in `/etc/pacman.conf` with instructions to re-enable it). There is no version guard, no local `pins` repository, no `TrustAll`, and no `IgnorePkg` changes. Small pacman hooks rebuild `omarchy-hyprland-titlebars` against CachyOS's installed Hyprland ABI and keep `omarchy update` working while `[omarchy]` is disabled (also adding a link to this repository's GitHub Issues on update failures).
- Runs a full CachyOS upgrade first, installs Omarchy's base packages, and provisions the Wayland session. Existing desktops and display managers are preserved; Omarchy login (greetd) or SDDM is only enabled after confirmation if none is active. GDM, LightDM, and Ly are best-effort.
- Optionally skips Omarchy's bundled apps/tools (same optional package list as Omarchy's "Remove preinstalled apps"); core Omarchy packages are still installed either way.
- Backs up files it replaces under `~/.local/backups/`. Use a dedicated user if you want to isolate Omarchy from KDE or another desktop.

## Requirements

- CachyOS on **x86_64**; other Arch-based distributions are rejected.
- Btrfs root (`/`) and Snapper with a configuration named `root`. Verify that snapshots and rollback actually work.
- A regular user with working `sudo`. Do not run the installer as root: it asks for authentication once and keeps that authorization alive.
- A Wayland-capable display manager, or willingness to enable greetd/SDDM when prompted.
- Internet access and enough free space for a full upgrade and Omarchy's base packages.
- A separate, verified backup of important files. The installer's config backup is not a substitute for a system/data backup.

The installer validates the OS, architecture, root filesystem, and Snapper before making changes.

## Quick start

Run these commands as your regular CachyOS user, **not** with `sudo`:

```bash
git clone https://github.com/SplashyMorningstar/omarchy-on-cachyos.git
cd omarchy-on-cachyos
chmod +x install-omarchy-on-cachyos.sh uninstall-omarchy-on-cachyos.sh
./install-omarchy-on-cachyos.sh
```

Review the notice and answer **Yes** at the confirmation prompt (the default is **No**), then authenticate with sudo once. Pacman still shows its transaction summary and other decisions; the installer only auto-accepts Pacman's prompt to remove a package that conflicts with the requested Omarchy packages. It does not use `--noconfirm` or overwrite arbitrary files.

When it finishes, log out and select **Omarchy (Hyprland uwsm)** (or the Omarchy Wayland session) in your display manager. If Omarchy login (greetd) or SDDM was enabled, reboot to start it.

For updates, use `omarchy update` from the Omarchy session.

## Repositories and versions

CachyOS stays the default package source throughout. `[omarchy]` stable is enabled temporarily to install only the packages Omarchy owns (desktop scripts, settings, themes, keyring and Omarchy apps), and disabled once the install finishes so day-to-day updates never replace CachyOS rolling builds with frozen stable packages. To receive Omarchy stable package updates later, uncomment the three `[omarchy]` lines at the bottom of `/etc/pacman.conf` — knowingly reintroducing the stable/rolling overlap this layout avoids by default.

## Uninstall

Run as your regular user from the repository directory:

```bash
./uninstall-omarchy-on-cachyos.sh
```

It asks for confirmation, archives Omarchy-specific user data, and removes Omarchy packages, its repository block, and signing key. Other desktops and shared dependencies are preserved, and bootloader settings are not changed. Reverting greetd/SDDM/default-target changes or deleting archived data requires separate confirmation.

## Important limitations

- **Experimental and unofficial.** Keep an external backup; Btrfs/Snapper alone do not guarantee recovery.
- Omarchy's own packages stay at the stable version they were installed with, while CachyOS libraries keep rolling. If a future CachyOS ABI change breaks a stable Omarchy component, re-enable `[omarchy]` or wait for a newer stable release.
- Use `omarchy update` from the Omarchy session. Do not bypass its migration flow by rerunning this installer or using `pacman -Syu` directly.
- If Limine is used, `sudo mkinitcpio -P` alone does not refresh Limine's UKIs. Use `sudo limine-mkinitcpio`, then verify with `limine-list` and `limine-snapper-info`. Do not reboot after a reported build error.
- The installer does not format disks, remove other desktops, install a bootloader, or change firmware boot order. Custom Limine entry names and snapshot recovery remain the user's responsibility.
