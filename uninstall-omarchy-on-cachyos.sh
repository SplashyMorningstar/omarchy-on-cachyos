#!/bin/bash
set -Eeuo pipefail

readonly OMARCHY_KEY_FINGERPRINT="40DFB630FF42BCFFB047046CF0134EE680CAC571"
readonly PACMAN_CONF="/etc/pacman.conf"
readonly SESSION_SOURCE="/usr/local/share/wayland-sessions/omarchy.desktop"
readonly SESSION_COMPAT_LINK="/usr/share/wayland-sessions/omarchy-cachyos.desktop"
readonly INSTALL_STATE_DIR="/var/lib/omarchy-on-cachyos"
readonly SESSION_LINK_MARKER="$INSTALL_STATE_DIR/created-wayland-session-link"
readonly SDDM_ENABLED_MARKER="$INSTALL_STATE_DIR/enabled-sddm"
readonly GREETD_ENABLED_MARKER="$INSTALL_STATE_DIR/enabled-greetd"
readonly DEFAULT_TARGET_MARKER="$INSTALL_STATE_DIR/default-target-before-sddm"
readonly NO_ENCRYPT_DROPIN="/etc/mkinitcpio.conf.d/99-omarchy-cachyos-no-encrypt.conf"
readonly NO_ENCRYPT_MARKER="$INSTALL_STATE_DIR/created-no-encrypt-dropin"
readonly UPDATE_COMPAT_HELPER="/usr/local/bin/omarchy-on-cachyos-patch-update"
readonly UPDATE_COMPAT_HOOK="/etc/pacman.d/hooks/95-omarchy-on-cachyos-update-compat.hook"
readonly TITLEBARS_HELPER="/usr/local/bin/omarchy-cachyos-rebuild-titlebars"
readonly TITLEBARS_HOOK="/etc/pacman.d/hooks/95-omarchy-cachyos-titlebars.hook"
readonly TITLEBARS_STAMP="$INSTALL_STATE_DIR/titlebars-built-for.stamp"
readonly CACHE_DIR="/var/cache/omarchy-on-cachyos"

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
info() { if $UI_ACTIVE; then printf '%s%s==>%s %s%s\n' "$(ui_bg "$UI_BG")" "$(ui_fg "$UI_ACCENT")" "$(ui_fg "$UI_FG")" "$*" "$(ui_rst)"; else printf '\n==> %s\n' "$*"; fi; }

# --- Omarchy-style UI (visual only, built-in Tokyo Night palette) ---
UI_ACTIVE=false
UI_USE_VT_PALETTE=false
UI_DRAW_DONE=false
UI_CLEAR_ON_CLEANUP=false
UI_MODE="install"
UI_PERCENT=0
UI_STATUS="Preparando..."
UI_THEME_NAME="tokyo-night"
UI_BG="#1a1b26"; UI_FG="#a9b1d6"; UI_ACCENT="#7aa2f7"; UI_ACCENT2="#9ece6a"; UI_MUTED="#414868"
UI_HEADER_LINES=0
UI_LOGO_LINES=()
if [[ -r /usr/share/omarchy/logo.txt ]]; then
  mapfile -t UI_LOGO_LINES < /usr/share/omarchy/logo.txt
else
  mapfile -t UI_LOGO_LINES <<'LOGO'
                 ▄▄▄
 ▄█████▄    ▄███████████▄    ▄███████   ▄███████   ▄███████   ▄█   █▄    ▄█   █▄
███   ███  ███   ███   ███  ███   ███  ███   ███  ███   ███  ███   ███  ███   ███
███   ███  ███   ███   ███  ███   ███  ███   ███  ███   █▀   ███   ███  ███   ███
███   ███  ███   ███   ███ ▄███▄▄▄███ ▄███▄▄▄██▀  ███       ▄███▄▄▄███▄ ███▄▄▄███
███   ███  ███   ███   ███ ▀███▀▀▀███ ▀███▀▀▀▀    ███      ▀▀███▀▀▀███  ▀▀▀▀▀▀███
███   ███  ███   ███   ███  ███   ███ ██████████  ███   █▄   ███   ███  ▄██   ███
███   ███  ███   ███   ███  ███   ███  ███   ███  ███   ███  ███   ███  ███   ███
 ▀█████▀    ▀█   ███   █▀   ███   █▀   ███   ███  ███████▀   ███   █▀    ▀█████▀
                                       ███   █▀
LOGO
fi

ui_hex_rgb() { local hex="${1#\#}"; printf '%d;%d;%d' "0x${hex:0:2}" "0x${hex:2:2}" "0x${hex:4:2}"; }
ui_vt_fg_code() {
  case "$1" in
    "$UI_BG") printf '30' ;;
    "$UI_ACCENT2") printf '32' ;;
    "$UI_ACCENT") printf '34' ;;
    "$UI_FG") printf '37' ;;
    "$UI_MUTED") printf '90' ;;
    *) printf '37' ;;
  esac
}
ui_fg() {
  if $UI_USE_VT_PALETTE; then
    printf '\033[22;%sm' "$(ui_vt_fg_code "$1")"
  else
    local c; c=$(ui_hex_rgb "$1"); printf '\033[22;38;2;%sm' "$c"
  fi
}
ui_bg() {
  if $UI_USE_VT_PALETTE; then
    printf '\033[40m'
  else
    local c; c=$(ui_hex_rgb "$1"); printf '\033[48;2;%sm' "$c"
  fi
}
ui_rst() { printf '\033[0m'; $UI_ACTIVE && printf '%s%s' "$(ui_bg "$UI_BG")" "$(ui_fg "$UI_FG")" || true; }
ui_repeat() { local n=$1 ch=$2 out=""; while (( ${#out} < n )); do out+="$ch"; done; printf '%s' "${out:0:n}"; }
ui_cols() { tput cols 2>/dev/null || echo 100; }
ui_lines() { tput lines 2>/dev/null || echo 30; }

ui_apply_theme() {
  $UI_ACTIVE || return 0
  if $UI_USE_VT_PALETTE; then
    # Linux virtual console (TERM=linux) supports exact 16-color palette
    # reprogramming via OSC P without 24-bit truecolor quantization artifacts.
    printf '\033]P01a1b26\033]P1f7768e\033]P29ece6a\033]P3e0af68\033]P47aa2f7\033]P5ad8ee6\033]P6449dab\033]P7a9b1d6' 2>/dev/null || true
    printf '\033]P8414868\033]P9ff7a93\033]Pab9f27c\033]Pbff9e64\033]Pc7da6ff\033]Pdbb9af7\033]Pe0db9d7\033]Pfc0caf5' 2>/dev/null || true
    printf '\033[40m\033[37m\033[2J\033[H' 2>/dev/null || true
  else
    local bgc; bgc=$(ui_hex_rgb "$UI_BG")
    printf '\033]10;rgb:%02x/%02x/%02x\007' "0x${UI_FG:1:2}" "0x${UI_FG:3:2}" "0x${UI_FG:5:2}" 2>/dev/null || true
    printf '\033]11;rgb:%02x/%02x/%02x\007' "0x${UI_BG:1:2}" "0x${UI_BG:3:2}" "0x${UI_BG:5:2}" 2>/dev/null || true
    printf '\033]12;rgb:%02x/%02x/%02x\007' "0x${UI_ACCENT:1:2}" "0x${UI_ACCENT:3:2}" "0x${UI_ACCENT:5:2}" 2>/dev/null || true
    printf '\033[48;2;%sm\033[2J\033[H' "$bgc" 2>/dev/null || true
  fi
}

ui_center_pad() {
  local text="$1" cols width
  cols=$(ui_cols)
  width=$(python3 - "$text" <<'PY'
import sys,unicodedata
s=sys.argv[1]; n=0
for c in s:
    if unicodedata.east_asian_width(c) in ('W','F'): n+=2
    elif unicodedata.combining(c): pass
    else: n+=1
print(n)
PY
  )
  ui_repeat $(( (cols - width) / 2 )) " "
}

ui_draw() {
  $UI_ACTIVE || return 0
  local percent="$UI_PERCENT" status="$UI_STATUS" cols logo_width=0 line lw
  local fill_percent=$percent vt_flag=0
  [[ "$UI_MODE" == "uninstall" ]] && fill_percent=$((100 - percent))
  $UI_USE_VT_PALETTE && vt_flag=1
  cols=$(ui_cols)
  if $UI_DRAW_DONE; then
    printf '\0337'
  fi
  tput cup 0 0 2>/dev/null || printf '\033[H'
  for line in "${UI_LOGO_LINES[@]}"; do
    lw=$(python3 - "$line" <<'PY'
import sys,unicodedata
s=sys.argv[1]; n=0
for c in s:
    if unicodedata.east_asian_width(c) in ('W','F'): n+=2
    elif unicodedata.combining(c): pass
    else: n+=1
print(n)
PY
)
    (( lw > logo_width )) && logo_width=$lw
  done
  (( logo_width > cols-4 )) && logo_width=$((cols-4))
  local pad=$(( (cols - logo_width) / 2 )); (( pad < 0 )) && pad=0
  local padstr; padstr=$(ui_repeat "$pad" " ")
  printf '%s%*s\033[K\n' "$(ui_bg "$UI_BG")" "$cols" ""
  local i=0 total=${#UI_LOGO_LINES[@]}
  for line in "${UI_LOGO_LINES[@]}"; do
    printf '%s%s' "$(ui_bg "$UI_BG")" "$padstr"
    python3 - "$line" "$fill_percent" "$i" "$total" "$UI_ACCENT2" "$UI_ACCENT" "$UI_MUTED" "$UI_BG" "$vt_flag" <<'PY'
import sys
s=sys.argv[1]; percent=int(sys.argv[2]); row=int(sys.argv[3]); total=int(sys.argv[4])
acc2,acc,mut,bg=sys.argv[5:9]; vt=int(sys.argv[9])
def hr(h): h=h.lstrip('#'); return f"{int(h[0:2],16)};{int(h[2:4],16)};{int(h[4:6],16)}"
filled_rows=(percent/100.0)*total; from_bottom=(total-1-row)
if percent>=100: color, vt_fg = acc2, 32
elif percent<=0: color, vt_fg = mut, 90
elif from_bottom < int(filled_rows): color, vt_fg = acc2, 32
elif from_bottom == int(filled_rows) and (filled_rows-int(filled_rows))>0: color, vt_fg = acc, 34
else: color, vt_fg = mut, 90
if vt:
    sys.stdout.write(f"\033[0;{vt_fg};40m{s}\033[K")
else:
    sys.stdout.write(f"\033[0;38;2;{hr(color)};48;2;{hr(bg)}m{s}\033[K")
PY
    printf '\n'
    ((i++)) || true
  done
  local bar_width=$logo_width; (( bar_width < 20 )) && bar_width=$((cols-10)); (( bar_width > cols-4 )) && bar_width=$((cols-4))
  local bpad; bpad=$(( (cols-bar_width)/2 )); (( bpad < 0 )) && bpad=0
  local bpadstr; bpadstr=$(ui_repeat "$bpad" " ")
  local filled=$(( bar_width * fill_percent / 100 )); local empty=$(( bar_width - filled ))
  printf '%s%s%s%s%s%s\033[K\n' "$(ui_bg "$UI_BG")" "$bpadstr" "$(ui_fg "$UI_ACCENT2")" "$(ui_repeat "$filled" "█")" "$(ui_fg "$UI_MUTED")" "$(ui_repeat "$empty" "░")"
  local info_line; info_line=$(printf ' %3d%%  •  tema: %s  •  %s ' "$percent" "$UI_THEME_NAME" "$UI_MODE")
  local ip; ip=$(ui_center_pad "$info_line")
  printf '%s%s%s%s%s\033[K\n' "$(ui_bg "$UI_BG")" "$ip" "$(ui_fg "$UI_ACCENT")" "$info_line" "$(ui_rst)"
  local sp; sp=$(ui_center_pad "$status")
  printf '%s%s%s%s%s\033[K\n' "$(ui_bg "$UI_BG")" "$sp" "$(ui_fg "$UI_FG")" "$status" "$(ui_rst)"
  printf '%s%s%s\033[K\n' "$(ui_bg "$UI_BG")" "$(ui_fg "$UI_MUTED")" "$(ui_repeat "$cols" "─")"
  if $UI_DRAW_DONE; then
    printf '\0338'
  else
    ui_rst
    tput cup "$UI_HEADER_LINES" 0 2>/dev/null || true
    UI_DRAW_DONE=true
  fi
}

ui_step() {
  local percent="$1" status="$2"
  UI_PERCENT="$percent"
  UI_STATUS="$status"
  if $UI_ACTIVE; then ui_draw; else info "$status"; fi
}

ui_cleanup() {
  local status=$?
  if $UI_ACTIVE; then
    local lines; lines=$(ui_lines)
    tput sgr0 2>/dev/null || true
    tput csr 0 "$((lines-1))" 2>/dev/null || true
    if $UI_CLEAR_ON_CLEANUP; then
      tput cup 0 0 2>/dev/null || true
      tput cnorm 2>/dev/null || true
      if $UI_USE_VT_PALETTE; then
        printf '\033]R\033[0m\033[2J\033[H' 2>/dev/null || true
      else
        printf '\033]110\007\033]111\007\033]112\007\033[0m\033[2J\033[H' 2>/dev/null || true
      fi
    else
      tput cup "$((lines-1))" 0 2>/dev/null || true
      tput cnorm 2>/dev/null || true
      if $UI_USE_VT_PALETTE; then
        printf '\033[0;37;40m\n' 2>/dev/null || true
      else
        printf '\033]110\007\033]111\007\033]112\007\033[0m\n' 2>/dev/null || true
      fi
    fi
  fi
  return "$status"
}

ui_init() {
  UI_MODE="$1"
  [[ -t 1 ]] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  local lines; lines=$(ui_lines)
  local header_lines=$(( 1 + ${#UI_LOGO_LINES[@]} + 4 ))
  (( lines <= header_lines + 3 )) && return 0
  UI_ACTIVE=true
  UI_DRAW_DONE=false
  UI_HEADER_LINES=$header_lines
  [[ ${TERM:-} == linux ]] && UI_USE_VT_PALETTE=true || UI_USE_VT_PALETTE=false
  ui_apply_theme
  tput clear 2>/dev/null || printf '\033[2J\033[H'
  tput civis 2>/dev/null || true
  tput csr "$UI_HEADER_LINES" "$((lines-1))" 2>/dev/null || true
  tput cup "$UI_HEADER_LINES" 0 2>/dev/null || true
  ui_draw
}


trap ui_cleanup EXIT

confirm() {
  local prompt=$1 default=${2:-no} answer
  $UI_ACTIVE && tput cnorm 2>/dev/null || true
  while true; do
    if [[ $default == yes ]]; then
      read -r -p "$prompt [Y/n]: " answer
    else
      read -r -p "$prompt [y/N]: " answer
    fi

    case ${answer,,} in
      y|yes) $UI_ACTIVE && tput civis 2>/dev/null || true; return 0 ;;
      n|no) $UI_ACTIVE && tput civis 2>/dev/null || true; return 1 ;;
      '')
        if [[ $default == yes ]]; then
          $UI_ACTIVE && tput civis 2>/dev/null || true; return 0
        else
          $UI_ACTIVE && tput civis 2>/dev/null || true; return 1
        fi
        ;;
      *) printf 'Please answer yes or no.\n' >&2 ;;
    esac
  done
}

[[ $EUID -ne 0 ]] || die 'Run as your regular user, not with sudo.'
command -v pacman >/dev/null || die 'pacman is required.'
command -v sudo >/dev/null || die 'sudo is required.'

mapfile -t packages < <(pacman -Qq | grep -E '^omarchy($|-)' || true)
if ((${#packages[@]} == 0)) && ! grep -q '^\[omarchy\]' "$PACMAN_CONF"; then
  die 'No Omarchy packages or [omarchy] repository were found.'
fi

printf 'Omarchy packages selected for removal:\n'
if ((${#packages[@]})); then
  printf '  %s\n' "${packages[@]}"
else
  printf '  (none installed)\n'
fi

cat <<'NOTICE'
This removes installed packages whose names start with "omarchy", removes the
[omarchy] pacman repository and local signing key, and archives Omarchy-specific
user state before removing it.

It does NOT remove shared dependencies, KDE, generic Hyprland configs, personal
files, or edit bootloader entries. Review the package list before continuing.
If this installer enabled SDDM, changed the default boot target, or added a
generic Wayland session link, those installer-managed changes will be handled
separately below.
NOTICE

confirm 'Continue with the uninstallation?' no || die 'Cancelled; no changes made.'

ui_init "uninstall"
ui_step 5 "Preparando desinstalación"

backup="$HOME/.local/backups/omarchy-uninstall-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$backup"
state_paths=(
  .config/omarchy
  .local/state/omarchy
  .local/share/omarchy
  .cache/omarchy
  .config/autostart/limine-snapper-notify.desktop
)
existing_paths=()
for path in "${state_paths[@]}"; do
  if [[ -e "$HOME/$path" || -L "$HOME/$path" ]]; then
    existing_paths+=("$path")
  fi
done

if ((${#existing_paths[@]})); then
  ui_step 15 "Archivando datos de usuario de Omarchy"
info 'Archiving Omarchy-specific user data'
  tar -C "$HOME" -cpf "$backup/user-data.tar" -- "${existing_paths[@]}"
fi

if ((${#packages[@]})); then
  ui_step 35 "Quitando paquetes Omarchy"
info 'Removing Omarchy-named packages only'
  # No -s or -n: do not cascade into shared dependencies or purge user data.
  sudo pacman -R -- "${packages[@]}"
fi

if [[ -f $GREETD_ENABLED_MARKER || -f $SDDM_ENABLED_MARKER ]] && command -v systemctl >/dev/null 2>&1; then
  dm_service="sddm.service"
  dm_label="SDDM"
  if [[ -f $GREETD_ENABLED_MARKER ]]; then
    dm_service="greetd.service"
    dm_label="greetd (Omarchy login)"
  fi
  current_target=$(systemctl get-default 2>/dev/null || true)
  if [[ -f $DEFAULT_TARGET_MARKER && $current_target == graphical.target ]]; then
    original_target=$(<"$DEFAULT_TARGET_MARKER")
    if systemctl is-enabled --quiet "$dm_service" 2>/dev/null; then
      if ! confirm "This installer enabled $dm_label and changed the default target from $original_target to graphical.target. Keep both?" yes; then
        sudo systemctl disable "$dm_service" || printf 'Warning: could not disable %s; disable it manually if desired.\n' "$dm_label" >&2
        sudo systemctl set-default "$original_target" || printf 'Warning: could not restore the previous default target (%s).\n' "$original_target" >&2
      else
        printf 'Keeping %s and graphical.target enabled.\n' "$dm_label"
      fi
    else
      if confirm "$dm_label is already disabled. Restore the previous default target ($original_target)?" yes; then
        sudo systemctl set-default "$original_target" || printf 'Warning: could not restore the previous default target (%s).\n' "$original_target" >&2
      else
        printf 'Leaving graphical.target unchanged.\n'
      fi
    fi
  elif systemctl is-enabled --quiet "$dm_service" 2>/dev/null; then
    if ! confirm "This installer enabled $dm_label. Keep it enabled after removing Omarchy?" yes; then
      sudo systemctl disable "$dm_service" || printf 'Warning: could not disable %s; disable it manually if desired.\n' "$dm_label" >&2
    else
      printf 'Keeping %s enabled. It may still be useful for another installed desktop.\n' "$dm_label"
    fi
  fi
fi

if [[ -f $NO_ENCRYPT_MARKER ]]; then
  sudo rm -f -- "$NO_ENCRYPT_DROPIN" "$NO_ENCRYPT_MARKER"
fi

sudo rm -f -- "$UPDATE_COMPAT_HOOK" "$UPDATE_COMPAT_HELPER" "$TITLEBARS_HOOK" "$TITLEBARS_HELPER" "$TITLEBARS_STAMP"
sudo rm -rf -- "$CACHE_DIR"

if [[ -f $SESSION_LINK_MARKER ]]; then
  if [[ -L $SESSION_COMPAT_LINK && $(readlink -- "$SESSION_COMPAT_LINK") == "$SESSION_SOURCE" ]]; then
    if session_owner=$(pacman -Qqo "$SESSION_COMPAT_LINK" 2>/dev/null); then
      printf 'Keeping %s because it is now owned by package %s.\n' "$SESSION_COMPAT_LINK" "$session_owner"
    else
      sudo rm -f -- "$SESSION_COMPAT_LINK"
      ui_step 55 "Limpiando integración de sesión"
info 'Removed the generic Wayland session link created by this installer'
    fi
  fi
fi

sudo rm -f -- "$SESSION_LINK_MARKER" "$SDDM_ENABLED_MARKER" "$GREETD_ENABLED_MARKER" "$DEFAULT_TARGET_MARKER" "$NO_ENCRYPT_MARKER"
sudo rmdir "$INSTALL_STATE_DIR" 2>/dev/null || true

if ((${#existing_paths[@]})); then
  if confirm 'Remove the archived Omarchy-specific user paths?' no; then
    for path in "${existing_paths[@]}"; do
      rm -rf -- "$HOME/$path"
    done
  else
    printf 'Kept user data in place; archive is at %s/user-data.tar\n' "$backup"
  fi
fi

if grep -Eq '^\[(omarchy|omarchy-cachyos-pins)\]|^# >>> omarchy-on-cachyos$' "$PACMAN_CONF"; then
  ui_step 65 "Restaurando configuración de pacman/repos"
  info 'Removing the Omarchy repository configuration'
  conf_backup="${PACMAN_CONF}.before-omarchy-uninstall.$(date +%Y%m%d-%H%M%S)"
  sudo cp -a "$PACMAN_CONF" "$conf_backup"
  temporary_conf=$(mktemp)
  awk '
    /^# >>> omarchy-on-cachyos$/ { skipping = 1; next }
    /^# <<< omarchy-on-cachyos$/ { skipping = 0; in_omarchy = 0; next }
    skipping { next }
    /^\[[^]]+\]/ {
      in_omarchy = ($0 == "[omarchy]" || $0 == "[omarchy-cachyos-pins]")
    }
    !in_omarchy { print }
  ' "$PACMAN_CONF" >"$temporary_conf"
  sudo install -m 644 -o root -g root "$temporary_conf" "$PACMAN_CONF"
  rm -f "$temporary_conf"
  printf 'Saved pacman.conf backup: %s\n' "$conf_backup"
fi


if sudo pacman-key --list-keys "$OMARCHY_KEY_FINGERPRINT" >/dev/null 2>&1; then
  ui_step 92 "Eliminando llave de firma Omarchy"
info 'Removing the locally trusted Omarchy signing key'
  sudo pacman-key --delete "$OMARCHY_KEY_FINGERPRINT" || printf 'Warning: key removal failed; remove it manually if desired.\n' >&2
fi

ui_step 100 "Desinstalación completada"
cat <<DONE

Omarchy packages and repository configuration have been removed.
User-data backup (if any): $backup

Shared dependencies and all bootloader entries/configuration were left alone.
Inspect the boot menu and /etc/default/limine manually before removing any
Omarchy-related entry; this script deliberately does not alter boot settings.
DONE
