#!/bin/bash
set -Eeuo pipefail

# Uses Omarchy's signed edge binary repository so rolling CachyOS packages
# (including modern Hyprland versions and plugins) stay synchronized, while
# preserving `omarchy update` as the supported updater.

readonly OMARCHY_KEY_FINGERPRINT="40DFB630FF42BCFFB047046CF0134EE680CAC571"
readonly OMARCHY_REPO="https://pkgs.omarchy.org/edge/\$arch"
readonly MIN_OMARCHY_VERSION="4.5.0"
readonly MIN_OMARCHY_DEV_VERSION="4.0.0.r7000"

# Optional Omarchy bundled apps/tools (same package list as omarchy-remove-preinstalls).
# These are not required for Omarchy to work.
readonly -a OMARCHY_BUNDLED_PACKAGES=(
  aether
  cliamp
  libreoffice-fresh
  pinta
  obsidian
  omacut
  monologue
  omacalc
  omawrite
  hype
  signed
  fantasi
  flowtunes
)
readonly PACMAN_CONF="/etc/pacman.conf"
readonly OMARCHY_SESSION_LOCAL="/usr/local/share/wayland-sessions/omarchy.desktop"
readonly OMARCHY_SESSION_STANDARD="/usr/share/wayland-sessions/omarchy.desktop"
readonly OMARCHY_SESSION_COMPAT="/usr/share/wayland-sessions/omarchy-cachyos.desktop"
readonly INSTALL_STATE_DIR="/var/lib/omarchy-on-cachyos"
readonly SESSION_LINK_MARKER="$INSTALL_STATE_DIR/created-wayland-session-link"
readonly SDDM_ENABLED_MARKER="$INSTALL_STATE_DIR/enabled-sddm"
readonly GREETD_ENABLED_MARKER="$INSTALL_STATE_DIR/enabled-greetd"
readonly DEFAULT_TARGET_MARKER="$INSTALL_STATE_DIR/default-target-before-sddm"
readonly NO_ENCRYPT_DROPIN="/etc/mkinitcpio.conf.d/99-omarchy-cachyos-no-encrypt.conf"
readonly NO_ENCRYPT_MARKER="$INSTALL_STATE_DIR/created-no-encrypt-dropin"
readonly VERSION_CHECK_BIN="/usr/local/bin/omarchy-cachyos-version-check"
readonly VERSION_CHECK_CONFIG="$INSTALL_STATE_DIR/version-check.conf"
readonly PINS_DIR="$INSTALL_STATE_DIR/pins"
readonly PINS_REPO_NAME="omarchy-cachyos-pins"
readonly SKEL_POST_UPDATE_HOOK="/etc/skel/.config/omarchy/hooks/post-update.d/omarchy-cachyos-version-check"
readonly USER_POST_UPDATE_HOOK="$HOME/.config/omarchy/hooks/post-update.d/omarchy-cachyos-version-check"
SUDO_KEEPALIVE_PID=""
PACMAN_CONF_BACKUP=""
PACMAN_CONF_CHANGED=false
LIMINE_UPDATE_REQUIRED=false
LIMINE_SNAPSHOT_SYNC_TARGETED=false

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
info() { if $UI_ACTIVE; then printf '%s%s==>%s %s%s\n' "$(ui_bg "$UI_BG")" "$(ui_fg "$UI_ACCENT")" "$(ui_fg "$UI_FG")" "$*" "$(ui_rst)"; else printf '\n==> %s\n' "$*"; fi; }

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

stop_sudo_keepalive() {
  if [[ -n $SUDO_KEEPALIVE_PID ]]; then
    kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    wait "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    SUDO_KEEPALIVE_PID=""
  fi
}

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
    printf '\033[0;37;40m\033[2J\033[H' 2>/dev/null || true
  else
    local bgc; bgc=$(ui_hex_rgb "$UI_BG")
    printf '\033]10;rgb:%02x/%02x/%02x\007' "0x${UI_FG:1:2}" "0x${UI_FG:3:2}" "0x${UI_FG:5:2}" 2>/dev/null || true
    printf '\033]11;rgb:%02x/%02x/%02x\007' "0x${UI_BG:1:2}" "0x${UI_BG:3:2}" "0x${UI_BG:5:2}" 2>/dev/null || true
    printf '\033]12;rgb:%02x/%02x/%02x\007' "0x${UI_ACCENT:1:2}" "0x${UI_ACCENT:3:2}" "0x${UI_ACCENT:5:2}" 2>/dev/null || true
    printf '\033[0;48;2;%sm\033[2J\033[H' "$bgc" 2>/dev/null || true
  fi
}

ui_display_width() {
  python3 - "$1" <<'PY'
import sys,unicodedata
s=sys.argv[1]; n=0
for c in s:
    if unicodedata.east_asian_width(c) in ('W','F'): n+=2
    elif unicodedata.combining(c): pass
    else: n+=1
print(n)
PY
}

ui_center_pad() {
  local text="$1" cols width
  cols=$(ui_cols)
  width=$(ui_display_width "$text")
  local p=$(( (cols - width) / 2 )); (( p < 0 )) && p=0
  ui_repeat "$p" " "
}

ui_logo_max_width() {
  local maxw=0 line lw
  for line in "${UI_LOGO_LINES[@]}"; do
    lw=$(ui_display_width "$line")
    (( lw > maxw )) && maxw=$lw
  done
  printf '%d' "$maxw"
}

ui_draw() {
  $UI_ACTIVE || return 0
  local percent="$UI_PERCENT" status="$UI_STATUS" cols logo_width
  local fill_percent=$percent vt_flag=0
  [[ "$UI_MODE" == "uninstall" ]] && fill_percent=$((100 - percent))
  $UI_USE_VT_PALETTE && vt_flag=1
  cols=$(ui_cols)
  if $UI_DRAW_DONE; then
    printf '\0337'
  fi
  tput cup 0 0 2>/dev/null || printf '\033[H'
  logo_width=$(ui_logo_max_width)
  (( logo_width > cols-4 )) && logo_width=$((cols-4))
  local pad=$(( (cols - logo_width) / 2 )); (( pad < 0 )) && pad=0
  local padstr; padstr=$(ui_repeat "$pad" " ")
  printf '\033[0m%s%*s\033[K\n' "$(ui_bg "$UI_BG")" "$cols" ""
  local i=0 total=${#UI_LOGO_LINES[@]} line
  for line in "${UI_LOGO_LINES[@]}"; do
    printf '\033[0m%s%s' "$(ui_bg "$UI_BG")" "$padstr"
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
  printf '\033[0m%s%s%s%s%s%s\033[K\n' "$(ui_bg "$UI_BG")" "$bpadstr" "$(ui_fg "$UI_ACCENT2")" "$(ui_repeat "$filled" "█")" "$(ui_fg "$UI_MUTED")" "$(ui_repeat "$empty" "░")"
  local info_line; info_line=$(printf ' %3d%%  •  tema: %s  •  %s ' "$percent" "$UI_THEME_NAME" "$UI_MODE")
  local ip; ip=$(ui_center_pad "$info_line")
  printf '\033[0m%s%s%s%s%s\033[K\n' "$(ui_bg "$UI_BG")" "$ip" "$(ui_fg "$UI_ACCENT")" "$info_line" "$(ui_rst)"
  local sp; sp=$(ui_center_pad "$status")
  printf '\033[0m%s%s%s%s%s\033[K\n' "$(ui_bg "$UI_BG")" "$sp" "$(ui_fg "$UI_FG")" "$status" "$(ui_rst)"
  printf '\033[0m%s%s%s\033[K\n' "$(ui_bg "$UI_BG")" "$(ui_fg "$UI_MUTED")" "$(ui_repeat "$cols" "─")"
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

ui_finish_screen() {
  # Returns 0 if the user selects Reboot, 1 if the user selects Salir.
  $UI_ACTIVE || return 1
  local cols lines logo_width selected=0 key extra
  cols=$(ui_cols)
  lines=$(ui_lines)
  logo_width=$(ui_logo_max_width)
  (( logo_width > cols - 4 )) && logo_width=$((cols - 4))
  local lpad=$(( (cols - logo_width) / 2 )); (( lpad < 0 )) && lpad=0
  local lpadstr; lpadstr=$(ui_repeat "$lpad" " ")
  local block_height=$(( ${#UI_LOGO_LINES[@]} + 8 ))
  local top_row=$(( (lines - block_height) / 2 )); (( top_row < 1 )) && top_row=1

  tput csr 0 "$((lines-1))" 2>/dev/null || true
  tput civis 2>/dev/null || true

  render_finish() {
    local bg_s sel_s unsel_s txt_s mut_s acc_b
    if $UI_USE_VT_PALETTE; then
      bg_s=$'\033[0;37;40m'
      sel_s=$'\033[0;30;42m'
      acc_b=$'\033[0;32;40m'
      unsel_s=$'\033[0;90;40m'
      txt_s=$'\033[0;37;40m'
      mut_s=$'\033[0;90;40m'
    else
      local bgc fgc gnc mutc
      bgc=$(ui_hex_rgb "$UI_BG"); fgc=$(ui_hex_rgb "$UI_FG")
      gnc=$(ui_hex_rgb "$UI_ACCENT2"); mutc=$(ui_hex_rgb "$UI_MUTED")
      bg_s="\033[0;38;2;${fgc};48;2;${bgc}m"
      sel_s="\033[0;38;2;${bgc};48;2;${gnc}m"
      acc_b="\033[0;38;2;${gnc};48;2;${bgc}m"
      unsel_s="\033[0;38;2;${mutc};48;2;${bgc}m"
      txt_s="\033[0;38;2;${fgc};48;2;${bgc}m"
      mut_s="\033[0;38;2;${mutc};48;2;${bgc}m"
    fi

    printf '%b\033[2J\033[H' "$bg_s"
    tput cup "$top_row" 0 2>/dev/null || true
    local line
    for line in "${UI_LOGO_LINES[@]}"; do
      printf '%b%s%b%s%b\n' "$bg_s" "$lpadstr" "$acc_b" "$line" "$bg_s"
    done
    printf '\n'
    local msg="Instalación terminada"
    local mp; mp=$(ui_center_pad "$msg")
    printf '%b%s%b%s%b\n\n' "$bg_s" "$mp" "$txt_s" "$msg" "$bg_s"

    # Odd total width (16 + 5 + 16 = 37) matches logo/title parity, and explicit
    # $acc_b/$bg_s resets prevent the selected green background from bleeding
    # onto the closing box border.
    local b_top="┌──────────────┐     ┌──────────────┐"
    local bp; bp=$(ui_center_pad "$b_top")
    if (( selected == 0 )); then
      printf '%b%s%b┌──────────────┐%b     %b┌──────────────┐%b\n' "$bg_s" "$bp" "$acc_b" "$bg_s" "$unsel_s" "$bg_s"
      printf '%b%s%b│ %b   Reboot   %b │%b     %b│    Salir     │%b\n' "$bg_s" "$bp" "$acc_b" "$sel_s" "$acc_b" "$bg_s" "$unsel_s" "$bg_s"
      printf '%b%s%b└──────────────┘%b     %b└──────────────┘%b\n' "$bg_s" "$bp" "$acc_b" "$bg_s" "$unsel_s" "$bg_s"
    else
      printf '%b%s%b┌──────────────┐%b     %b┌──────────────┐%b\n' "$bg_s" "$bp" "$unsel_s" "$bg_s" "$acc_b" "$bg_s"
      printf '%b%s%b│    Reboot    │%b     %b│ %b   Salir    %b │%b\n' "$bg_s" "$bp" "$unsel_s" "$bg_s" "$acc_b" "$sel_s" "$acc_b" "$bg_s"
      printf '%b%s%b└──────────────┘%b     %b└──────────────┘%b\n' "$bg_s" "$bp" "$unsel_s" "$bg_s" "$acc_b" "$bg_s"
    fi
    printf '\n'
    local hint="Usa ←/→ o Tab para elegir • Enter = confirmar"
    local hp; hp=$(ui_center_pad "$hint")
    printf '%b%s%b%s%b\n' "$bg_s" "$hp" "$mut_s" "$hint" "$bg_s"
  }

  while true; do
    render_finish
    if ! IFS= read -rsn1 key; then
      return 1
    fi
    case "$key" in
      '')
        (( selected == 0 )) && return 0 || return 1
        ;;
      $'\t'|h|H|l|L)
        selected=$((1 - selected))
        ;;
      r|R)
        return 0
        ;;
      q|Q)
        return 1
        ;;
      $'\x1b')
        if IFS= read -rsn2 -t 0.05 extra; then
          case "$extra" in
            '[C'|'[D'|'OC'|'OD') selected=$((1 - selected)) ;;
          esac
        else
          return 1
        fi
        ;;
    esac
  done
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
        # Do not emit OSC R without clearing the screen: Linux simpledrm/fbcon
        # leaves stale Tokyo Night background cells mixed with VGA black cells.
        printf '\033[0;37;40m\n' 2>/dev/null || true
      else
        printf '\033]110\007\033]111\007\033]112\007\033[0m\n' 2>/dev/null || true
      fi
    fi
  fi
  stop_sudo_keepalive
  if ((status != 0)) && [[ $PACMAN_CONF_CHANGED == true && -n $PACMAN_CONF_BACKUP && -f $PACMAN_CONF_BACKUP ]]; then
    printf '\nInstall failed. Restoring pacman.conf from %s\n' "$PACMAN_CONF_BACKUP" >&2
    sudo cp -a "$PACMAN_CONF_BACKUP" "$PACMAN_CONF" || printf 'Warning: could not restore pacman.conf; restore it manually from %s.\n' "$PACMAN_CONF_BACKUP" >&2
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
  UI_CLEAR_ON_CLEANUP=false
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

start_sudo_keepalive() {
  if [[ -n $SUDO_KEEPALIVE_PID ]] && kill -0 "$SUDO_KEEPALIVE_PID" 2>/dev/null; then
    return 0
  fi

  info 'Authenticating with sudo; the installer will reuse this authorization'
  sudo -v || die 'Could not authenticate with sudo.'

  # Keep the sudo timestamp alive while pacman and provisioning run. Never add a
  # passwordless sudo rule or store the password in the installer.
  (
    sleep_pid=""
    cleanup_keepalive() {
      [[ -n $sleep_pid ]] && kill "$sleep_pid" 2>/dev/null || true
    }
    trap cleanup_keepalive EXIT

    while :; do
      sleep 45 &
      sleep_pid=$!
      wait "$sleep_pid" || exit 0
      sleep_pid=""
      sudo -n -v || exit 0
    done
  ) <&0 >/dev/null 2>&1 &
  SUDO_KEEPALIVE_PID=$!
}

ensure_chromium_theme_policy() {
  local policy_dir=/etc/chromium/policies/managed
  local policy_setup=/usr/share/omarchy/install/config/browser-policy.sh

  command -v chromium >/dev/null 2>&1 || return 0
  [[ -d $policy_dir && ! -L $policy_dir ]] && return 0

  if [[ -e $policy_dir || -L $policy_dir ]]; then
    printf 'Warning: Chromium policy path exists but is not a normal directory: %s\n' "$policy_dir" >&2
    return 1
  fi

  [[ -r $policy_setup ]] || {
    printf 'Warning: Omarchy Chromium policy setup was not found: %s\n' "$policy_setup" >&2
    return 1
  }

  info 'Creating Omarchy managed Chromium policy directory'
  sudo env OMARCHY_PATH=/usr/share/omarchy bash "$policy_setup"
}

configure_limine_update_compatibility() {
  local hook_config=/etc/mkinitcpio.conf.d/10-limine-snapper-sync.conf
  local limine_config=/etc/default/limine
  local boot_config=/boot/limine.conf
  local backup temporary_conf current_target

  if command -v limine-mkinitcpio >/dev/null 2>&1 &&
    sudo test -r "$hook_config" &&
    sudo grep -Fxq 'HOOKS+=(sd-btrfs-overlayfs)' "$hook_config"; then
    backup="${hook_config}.before-omarchy.$(date +%Y%m%d-%H%M%S)"
    sudo cp -a "$hook_config" "$backup" || die "Could not back up $hook_config."
    temporary_conf=$(mktemp)
    if ! awk '
      $0 == "HOOKS+=(sd-btrfs-overlayfs)" {
        print "# Select the Limine snapshot overlay hook that matches Omarchy initramfs."
        print "if [[ \" ${HOOKS[*]:-} \" == *\" systemd \"* ]]; then"
        print "  [[ \" ${HOOKS[*]:-} \" == *\" sd-btrfs-overlayfs \"* ]] || HOOKS+=(sd-btrfs-overlayfs)"
        print "elif [[ \" ${HOOKS[*]:-} \" != *\" btrfs-overlayfs \"* ]]; then"
        print "  HOOKS+=(btrfs-overlayfs)"
        print "fi"
        replaced = 1
        next
      }
      { print }
      END { if (!replaced) exit 1 }
    ' "$hook_config" >"$temporary_conf"; then
      rm -f -- "$temporary_conf"
      die "Could not adapt the Limine snapshot hook in $hook_config."
    fi
    sudo install -m 644 -o root -g root "$temporary_conf" "$hook_config" || die "Could not update $hook_config."
    rm -f -- "$temporary_conf"
    printf 'Saved incompatible Limine hook configuration: %s\n' "$backup"
    LIMINE_UPDATE_REQUIRED=true
  fi

  if ! command -v limine-entry-tool >/dev/null 2>&1 ||
    ! sudo test -r "$boot_config" ||
    ! sudo grep -Eq '^/[+]?CachyOS([[:space:]]|$)' "$boot_config"; then
    return 0
  fi

  if sudo test -r "$limine_config"; then
    current_target=$(sudo awk -F= '
      /^[[:space:]]*TARGET_OS_NAME[[:space:]]*=/ {
        value = $2
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
        gsub(/^"|"$/, "", value)
        target = value
      }
      END { print target }
    ' "$limine_config") || die "Could not read $limine_config."
  else
    current_target=""
  fi

  if [[ $current_target == CachyOS ]]; then
    LIMINE_SNAPSHOT_SYNC_TARGETED=true
    return 0
  fi
  if [[ -n $current_target && $current_target != Omarchy ]]; then
    printf 'Warning: keeping the custom Limine target %q; it does not match the detected CachyOS boot entry.\n' "$current_target" >&2
    return 0
  fi

  if sudo test -e "$limine_config"; then
    backup="${limine_config}.before-omarchy.$(date +%Y%m%d-%H%M%S)"
    sudo cp -a "$limine_config" "$backup" || die "Could not back up $limine_config."
    printf 'Saved Limine settings: %s\n' "$backup"
  fi
  temporary_conf=$(mktemp)
  if sudo test -r "$limine_config"; then
    awk '
      /^[[:space:]]*TARGET_OS_NAME[[:space:]]*=/ {
        if (!replaced) print "TARGET_OS_NAME=\"CachyOS\""
        replaced = 1
        next
      }
      { print }
      END { if (!replaced) print "TARGET_OS_NAME=\"CachyOS\"" }
    ' "$limine_config" >"$temporary_conf" || die "Could not prepare $limine_config."
  else
    printf 'TARGET_OS_NAME="CachyOS"\n' >"$temporary_conf"
  fi
  sudo install -m 644 -o root -g root "$temporary_conf" "$limine_config" || die "Could not update $limine_config."
  rm -f -- "$temporary_conf"
  LIMINE_UPDATE_REQUIRED=true
  LIMINE_SNAPSHOT_SYNC_TARGETED=true
  info 'Pointed Limine snapshot synchronization at the existing CachyOS boot entry'
}

is_root_encrypted() {
  local root_src
  root_src=$(findmnt -n -o SOURCE / 2>/dev/null || true)
  root_src=${root_src%%\[*}
  if [[ -n $root_src ]] && command -v lsblk >/dev/null 2>&1; then
    if lsblk -srno TYPE "$root_src" 2>/dev/null | grep -qx 'crypt'; then
      return 0
    fi
  fi
  if [[ -r /proc/cmdline ]] && grep -Eq '(^|[[:space:]])(cryptdevice=|rd\.luks\.)' /proc/cmdline; then
    return 0
  fi
  return 1
}

configure_unencrypted_initramfs_hooks() {
  # Omarchy 4.6's 00-omarchy-hooks.conf always includes `encrypt` in HOOKS,
  # even on standard unencrypted CachyOS installs. Strip `encrypt`/`sd-encrypt`
  # via a late drop-in when root is not LUKS-encrypted so boot avoids spurious
  # disk-encryption prompts/warnings.
  if is_root_encrypted; then
    return 0
  fi
  [[ -r /etc/mkinitcpio.conf.d/00-omarchy-hooks.conf ]] || return 0

  local tmp
  tmp=$(mktemp)
  cat >"$tmp" <<'NO_ENCRYPT'
# Managed by install-omarchy-on-cachyos.sh: root filesystem is not encrypted.
# Remove encrypt/sd-encrypt from Omarchy's default HOOKS baseline so initramfs
# does not expect a LUKS volume on a standard unencrypted CachyOS installation.
_omarchy_cachyos_hooks=()
for _omarchy_cachyos_hook in "${HOOKS[@]:-}"; do
  [[ $_omarchy_cachyos_hook == "encrypt" || $_omarchy_cachyos_hook == "sd-encrypt" ]] && continue
  _omarchy_cachyos_hooks+=("$_omarchy_cachyos_hook")
done
HOOKS=("${_omarchy_cachyos_hooks[@]}")
unset _omarchy_cachyos_hooks _omarchy_cachyos_hook
NO_ENCRYPT
  if sudo install -m 644 -o root -g root "$tmp" "$NO_ENCRYPT_DROPIN" &&
    sudo install -d -m 755 "$INSTALL_STATE_DIR" &&
    sudo touch "$NO_ENCRYPT_MARKER"; then
    info 'Root is not encrypted; disabled the initramfs encrypt hook for CachyOS'
    LIMINE_UPDATE_REQUIRED=true
  else
    printf 'Warning: could not write %s; initramfs may include the unused encrypt hook.\n' "$NO_ENCRYPT_DROPIN" >&2
  fi
  rm -f -- "$tmp"
}

rebuild_limine_boot_files() {
  local build_log sync_log
  if [[ $LIMINE_UPDATE_REQUIRED == true ]]; then
    if ! command -v limine-mkinitcpio >/dev/null 2>&1; then
      printf 'Limine configuration changed, but limine-mkinitcpio is unavailable. Do not reboot until boot files are rebuilt.\n' >&2
      return 1
    fi

    info 'Rebuilding Limine boot files with the compatible initramfs hooks'
    build_log=$(mktemp)
    if ! sudo limine-mkinitcpio 2>&1 | tee "$build_log"; then
      printf 'Limine kernel image rebuild failed. Do not reboot until it is resolved. Log: %s\n' "$build_log" >&2
      return 1
    fi
    if grep -q 'mkinitcpio failed for kernel' "$build_log"; then
      printf 'At least one Limine kernel image failed to rebuild. Do not reboot until it is resolved. Log: %s\n' "$build_log" >&2
      return 1
    fi
    rm -f -- "$build_log"
  fi

  if [[ $LIMINE_SNAPSHOT_SYNC_TARGETED == true ]] && command -v limine-snapper-sync >/dev/null 2>&1; then
    info 'Synchronizing Snapper recovery entries with the CachyOS Limine entry'
    sync_log=$(mktemp)
    if ! sudo limine-snapper-sync 2>&1 | tee "$sync_log"; then
      printf 'Limine snapshot synchronization failed. Review the boot entries before rebooting. Log: %s\n' "$sync_log" >&2
      return 1
    fi
    if grep -q "Target OS name .* not found" "$sync_log"; then
      printf 'Limine could not find its CachyOS target entry. Review the boot configuration before rebooting. Log: %s\n' "$sync_log" >&2
      return 1
    fi
    rm -f -- "$sync_log"
  fi
}

seed_sddm_last_user() {
  local username=${1:-}
  [[ -n $username ]] || return 1

  sudo python3 - "$username" <<'PY'
import os
import pwd
import re
import stat
import sys
import tempfile

state_file = "/var/lib/sddm/state.conf"
username = sys.argv[1]

try:
    account = pwd.getpwnam(username)
    if account.pw_uid < 1000:
        raise ValueError("refusing to preselect a system account")
    sddm = pwd.getpwnam("sddm")

    parent = os.path.dirname(state_file)
    if not stat.S_ISDIR(os.lstat(parent).st_mode):
        raise ValueError(f"SDDM state directory is not a real directory: {parent}")

    try:
        file_info = os.lstat(state_file)
    except FileNotFoundError:
        lines = []
    else:
        if not stat.S_ISREG(file_info.st_mode):
            raise ValueError(f"SDDM state file is not a regular file: {state_file}")
        with open(state_file, "r", encoding="utf-8", newline="") as state:
            lines = state.readlines()

    section = None
    last_header = None
    last_end = None
    user_index = None
    existing_user = ""
    for index, line in enumerate(lines):
        stripped = line.strip()
        if stripped.startswith("[") and stripped.endswith("]"):
            if section == "Last" and last_end is None:
                last_end = index
            section = stripped[1:-1]
            if section == "Last":
                last_header = index
                last_end = len(lines)
        elif section == "Last" and re.match(r"^\s*User\s*=", line):
            user_index = index
            existing_user = line.split("=", 1)[1].strip()

    if existing_user:
        print(f"SDDM already remembers user '{existing_user}'; leaving its state unchanged.")
        sys.exit(0)

    if user_index is not None:
        old_line = lines[user_index]
        ending = "\r\n" if old_line.endswith("\r\n") else "\n" if old_line.endswith("\n") else ""
        lines[user_index] = f"User={username}{ending}"
    elif last_header is not None:
        insert_at = last_end if last_end is not None else len(lines)
        if insert_at and not lines[insert_at - 1].endswith(("\n", "\r")):
            lines[insert_at - 1] += "\n"
        lines.insert(insert_at, f"User={username}\n")
    else:
        if lines and not lines[-1].endswith(("\n", "\r")):
            lines[-1] += "\n"
        if lines and lines[-1].strip():
            lines.append("\n")
        lines.extend(("[Last]\n", f"User={username}\n"))

    fd, staged = tempfile.mkstemp(prefix=".state.conf.", dir=parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as output:
            output.writelines(lines)
            output.flush()
            os.fsync(output.fileno())
        os.chown(staged, sddm.pw_uid, sddm.pw_gid)
        os.chmod(staged, 0o600)
        os.replace(staged, state_file)
        directory_fd = os.open(parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)
    finally:
        if os.path.exists(staged):
            os.unlink(staged)

    print(f"Seeded SDDM's first-login user as '{username}'. A password is still required.")
except Exception as error:
    print(f"Could not initialize SDDM's first-login user: {error}", file=sys.stderr)
    sys.exit(1)
PY
}

detect_display_manager() {
  local target units unit
  command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]] || {
    printf 'unknown\n'
    return
  }

  target=$(systemctl show -p Id --value display-manager.service 2>/dev/null || true)
  target=${target%.service}
  if [[ -n $target && $target != display-manager ]]; then
    printf '%s\n' "$target"
    return
  fi

  units=$(
    {
      systemctl list-units --type=service --state=active --no-legend --plain 2>/dev/null || true
      systemctl list-unit-files --type=service --state=enabled --no-legend 2>/dev/null || true
    } | awk 'NF { print $1 }' | sort -u
  )
  while IFS= read -r unit; do
    case $unit in
      sddm.service) printf 'sddm\n'; return ;;
      gdm.service) printf 'gdm\n'; return ;;
      lightdm.service) printf 'lightdm\n'; return ;;
      lxdm.service) printf 'lxdm\n'; return ;;
      ly.service|ly@*.service) printf 'ly\n'; return ;;
      greetd.service) printf 'greetd\n'; return ;;
      emptty.service|emptty@*.service) printf 'emptty\n'; return ;;
      *greeter*.service|*display-manager*.service) printf 'other\n'; return ;;
    esac
  done <<<"$units"

  printf 'none\n'
}

register_wayland_session() {
  local display_manager=${1:-unknown}
  local session_source

  case $display_manager in
    sddm)
      info 'SDDM is configured by Omarchy to read its packaged session from /usr/local/share/wayland-sessions.'
      return 0
      ;;
    none)
      return 0
      ;;
    lxdm)
      printf 'Warning: LXDM is not a reliable launcher for Wayland sessions; switch to SDDM, GDM, LightDM, or Ly to use Omarchy.\n' >&2
      return 0
      ;;
  esac

  if [[ -r $OMARCHY_SESSION_STANDARD ]]; then
    info "Omarchy Wayland session is already available at $OMARCHY_SESSION_STANDARD"
    return 0
  fi

  if [[ -r $OMARCHY_SESSION_LOCAL ]]; then
    session_source=$OMARCHY_SESSION_LOCAL
  else
    printf 'Warning: Omarchy Wayland session file was not found; could not register it for %s.\n' "$display_manager" >&2
    return 0
  fi

  if [[ -e $OMARCHY_SESSION_COMPAT || -L $OMARCHY_SESSION_COMPAT ]]; then
    if [[ -L $OMARCHY_SESSION_COMPAT && $(readlink -- "$OMARCHY_SESSION_COMPAT") == "$session_source" ]]; then
      info "Omarchy Wayland session link is already present at $OMARCHY_SESSION_COMPAT"
    else
      printf 'Warning: leaving existing session entry untouched: %s\n' "$OMARCHY_SESSION_COMPAT" >&2
    fi
    return 0
  fi

  if ! sudo install -d -m 755 /usr/share/wayland-sessions ||
    ! sudo ln -s -- "$session_source" "$OMARCHY_SESSION_COMPAT"; then
    printf "%s\n" "Warning: could not register Omarchy's standard Wayland session entry." >&2
    return 0
  fi

  if sudo install -d -m 755 "$INSTALL_STATE_DIR" && sudo touch "$SESSION_LINK_MARKER"; then
    info "Registered the Omarchy Wayland session for $display_manager at $OMARCHY_SESSION_COMPAT"
  else
    sudo rm -f -- "$OMARCHY_SESSION_COMPAT"
    printf 'Warning: could not save the session-link cleanup marker; removed the untracked link.\n' >&2
  fi
}

configure_greetd_login() {
  local username=${1:-}
  [[ -n $username ]] || return 1
  command -v omarchy-system-login >/dev/null 2>&1 || return 1
  command -v greetd >/dev/null 2>&1 || return 1

  # Standard unencrypted CachyOS installs should prompt for the user password
  # in greetd instead of enabling autologin (Omarchy ISO uses autologin only
  # because LUKS already authenticated the owner at boot).
  info "Configuring Omarchy's greetd login screen for '$username'"
  if ! sudo omarchy-system-login "$username"; then
    printf 'Warning: could not configure greetd via omarchy-system-login.\n' >&2
    return 1
  fi
  if command -v omarchy-theme-set-splash >/dev/null 2>&1; then
    omarchy-theme-set-splash || printf 'Warning: could not theme the greetd login screen; next theme change will retry.\n' >&2
  fi
  return 0
}

offer_enable_sddm_if_no_manager() {
  local default_target service_name label marker
  [[ ${1:-unknown} == none ]] || return 0
  [[ -d /run/systemd/system ]] || {
    printf 'No systemd display manager was detected. Configure a Wayland-capable login manager manually.\n' >&2
    return 0
  }

  # Omarchy 4.6 replaced SDDM with greetd + Omarchy's splash greeter.
  if command -v greetd >/dev/null 2>&1 && command -v omarchy-system-login >/dev/null 2>&1; then
    service_name="greetd.service"
    label="Omarchy login screen (greetd)"
    marker="$GREETD_ENABLED_MARKER"
    cat <<'GREETD_NOTICE'
No enabled display manager was detected. Omarchy 4.6 uses greetd for its
native login screen instead of SDDM. Enabling greetd may also change the
system default target to graphical.target.
GREETD_NOTICE
  elif command -v sddm >/dev/null 2>&1; then
    service_name="sddm.service"
    label="SDDM"
    marker="$SDDM_ENABLED_MARKER"
    cat <<'SDDM_NOTICE'
No enabled display manager was detected. SDDM is installed, and this installer
will not enable a login manager without consent. Enabling SDDM may also change
the system default target to graphical.target.
SDDM_NOTICE
  else
    printf 'No enabled display manager (greetd or SDDM) was found. Enable a Wayland-capable login manager manually.\n' >&2
    return 0
  fi

  if confirm "Enable $label for the next boot?" yes; then
    if [[ $service_name == "greetd.service" ]]; then
      configure_greetd_login "$(id -un)" || true
    fi
    default_target=$(systemctl get-default 2>/dev/null || true)
    [[ -n $default_target ]] || {
      printf 'Warning: could not determine the system default target; %s was not enabled.\n' "$label" >&2
      return 0
    }
    if ! sudo install -d -m 755 "$INSTALL_STATE_DIR"; then
      printf 'Warning: could not prepare installer state; %s was not enabled.\n' "$label" >&2
      return 0
    fi
    if [[ $default_target != graphical.target ]] &&
      ! printf '%s\n' "$default_target" | sudo tee "$DEFAULT_TARGET_MARKER" >/dev/null; then
      printf 'Warning: could not save the current default target; %s was not enabled.\n' "$label" >&2
      return 0
    fi
    if ! sudo systemctl enable "$service_name"; then
      sudo rm -f -- "$DEFAULT_TARGET_MARKER"
      printf 'Warning: could not enable %s. Enable a Wayland-capable display manager manually.\n' "$service_name" >&2
      return 0
    fi

    if [[ $default_target != graphical.target ]] && ! sudo systemctl set-default graphical.target; then
      sudo systemctl disable "$service_name" || true
      sudo rm -f -- "$DEFAULT_TARGET_MARKER"
      printf 'Warning: could not select graphical.target; %s was disabled again.\n' "$label" >&2
      return 0
    fi

    if ! sudo touch "$marker"; then
      sudo systemctl disable "$service_name" || true
      [[ $default_target == graphical.target ]] || sudo systemctl set-default "$default_target" || true
      sudo rm -f -- "$DEFAULT_TARGET_MARKER"
      printf 'Warning: could not save installer state; %s was disabled again.\n' "$label" >&2
      return 0
    fi

    printf '%s is enabled. Reboot to reach the Omarchy login session.\n' "$label"
  else
    printf '%s remains disabled. To use it later, run: sudo systemctl enable %s\n' "$label" "$service_name"
  fi
}

sync_existing_user_configs() {
  local confirmed=${1:-no}
  [[ $EUID -ne 0 ]] || die 'Run this as the regular desktop user, not with sudo.'
  pacman -Q omarchy >/dev/null 2>&1 || pacman -Q omarchy-dev >/dev/null 2>&1 || die 'Omarchy is not installed yet.'
  pacman -Q omarchy-settings >/dev/null 2>&1 || pacman -Q omarchy-settings-dev >/dev/null 2>&1 || die 'The Omarchy settings package is not installed.'
  [[ -d /etc/skel ]] || die 'The system user skeleton (/etc/skel) is missing.'
  command -v omarchy-provision-user >/dev/null 2>&1 || die 'Omarchy user provisioning is unavailable.'

  if [[ $confirmed != yes ]]; then
    cat <<'WARNING'
This copies Omarchy's shipped defaults from /etc/skel into your existing home.
Files with matching paths will be replaced. A backup of every existing file
that would be replaced is made first. Your unrelated files are left in place.
WARNING
    confirm "Apply Omarchy's defaults to this home directory?" no || die 'Cancelled; no user files changed.'
  fi

  local package_list
  local -a base_packages
  package_list='/usr/share/omarchy/install/omarchy-base.packages'
  [[ -r $package_list ]] || die "Omarchy base package list not found: $package_list"
  mapfile -t base_packages < <(sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' "$package_list")

  local install_bundled_apps=${INSTALL_BUNDLED_APPS:-yes}
  if [[ $install_bundled_apps != yes ]]; then
    local -a filtered_packages=() bundled
    local package skip
    for package in "${base_packages[@]}"; do
      skip=false
      for bundled in "${OMARCHY_BUNDLED_PACKAGES[@]}"; do
        if [[ $package == "$bundled" ]]; then
          skip=true
          break
        fi
      done
      [[ $skip == true ]] || filtered_packages+=("$package")
    done
    base_packages=("${filtered_packages[@]}")
    info 'Skipping Omarchy bundled apps/tools as requested'
  fi

  if pacman -Q tealdeer >/dev/null 2>&1; then
    local -a filtered_packages=()
    local package
    for package in "${base_packages[@]}"; do
      [[ $package == tldr ]] || filtered_packages+=("$package")
    done
    base_packages=("${filtered_packages[@]}")
    info 'Keeping CachyOS tealdeer; omitting the conflicting tldr package'
  fi
  ((${#base_packages[@]})) || die 'Omarchy base package list is empty.'

  info 'Installing Omarchy base packages required for user provisioning'
  start_sudo_keepalive
  # Pacman's ask value 4 accepts only removal of a conflicting package; leave
  # the transaction confirmation and all unrelated prompts interactive.
  sudo pacman -S --needed --ask=4 -- "${base_packages[@]}"

  local backup source relative destination
  backup="$HOME/.local/backups/omarchy-configs-before-sync-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$backup"

  while IFS= read -r -d '' source; do
    relative=${source#/etc/skel/}
    destination="$HOME/$relative"
    if [[ -e $destination || -L $destination ]]; then
      mkdir -p "$backup/$(dirname "$relative")"
      cp -a "$destination" "$backup/$relative"
    fi
  done < <(find /etc/skel -mindepth 1 \( -type f -o -type l \) -print0)

  # Keep this to the user files only. Upstream omarchy-reinstall-configs also
  # refreshes Limine/Plymouth, which is deliberately outside this installer's scope.
  cp -a /etc/skel/. "$HOME/"
  printf 'Previous matching files backed up to: %s\n' "$backup"

  omarchy-provision-user --force
  configure_legacy_screencast_picker

  if ! ensure_chromium_theme_policy; then
    printf 'Warning: Chromium theme policy could not be initialized.\n' >&2
  fi

  if command -v omarchy-theme-set-browser >/dev/null 2>&1; then
    info 'Applying the current Omarchy theme to installed Chromium-based browsers'
    if ! omarchy-theme-set-browser; then
      printf 'Warning: Chromium theme synchronization did not complete. Try `omarchy-theme-set-browser` from the Omarchy session.\n' >&2
    fi
  else
    printf 'Warning: omarchy-theme-set-browser is unavailable; browser colors may not follow Omarchy themes.\n' >&2
  fi

  if command -v greetd >/dev/null 2>&1 && command -v omarchy-system-login >/dev/null 2>&1; then
    configure_greetd_login "$(id -un)" || true
  elif command -v sddm >/dev/null 2>&1; then
    if ! seed_sddm_last_user "$(id -un)"; then
      printf 'Warning: SDDM may need a last-user value before its password-only Omarchy greeter can log in.\n' >&2
    fi
  fi

  register_wayland_session "$(detect_display_manager)"
  info 'Omarchy user defaults are now in place.'
}

configure_legacy_screencast_picker() {
  local picker_info picker_version config_file
  config_file="$HOME/.config/hypr/xdph.conf"

  [[ -f $config_file && ! -L $config_file ]] || return 0
  picker_info=$(pacman -Q hyprland-preview-share-picker 2>/dev/null) || return 0
  picker_version=${picker_info##* }

  # Preview picker versions before 0.3.0 depend on Hyprland's monitor JSON
  # schema and can fail to build both the window and output pages on newer
  # Hyprland releases. Use XDPH's built-in picker until the fixed release is
  # installed; region sharing continues to work either way.
  (( $(vercmp "$picker_version" '0.3.0') < 0 )) || return 0
  grep -Eq '^[[:space:]]*custom_picker_binary[[:space:]]*=[[:space:]]*hyprland-preview-share-picker([[:space:]]*(#.*)?)?$' "$config_file" || return 0

  sed -i -E 's/^([[:space:]]*custom_picker_binary[[:space:]]*=[[:space:]]*)hyprland-preview-share-picker([[:space:]]*(#.*)?)$/\1hyprland-share-picker\2/' "$config_file"
  info "Using XDPH's built-in share picker; installed preview picker $picker_version is incompatible with current Hyprland monitor metadata"
}

# CachyOS has to stay the first normal repository so its optimized builds keep
# being used. A small local repository goes before it only for packages that
# are deliberately newer than the CachyOS candidate (or must track [omarchy]).
# This is what stops pacman's "local is newer than ..." warnings without a
# downgrade, and the post-update hook keeps the pin set correct over time.
#
# The guard itself is embedded below and installed as a self-contained system
# binary, so the installer always refreshes the installed copy on every run.
install_version_guard() {
  info 'Installing the CachyOS/Omarchy version guard'
  sudo install -d -m 755 -o root -g root "$INSTALL_STATE_DIR" ||
    die "Could not create $INSTALL_STATE_DIR."
  sudo install -d -m 755 -o root -g root "$PINS_DIR" ||
    die "Could not create $PINS_DIR."

  if [[ -r $VERSION_CHECK_CONFIG ]]; then
    info "Keeping the existing version guard policy: $VERSION_CHECK_CONFIG"
  else
    version_check_config_tmp=$(mktemp)
    cat >"$version_check_config_tmp" <<'CONFIG'
# <package> <pin|follow>
# pin: never upgrade from [omarchy]; keep CachyOS upgrades while versions match.
# follow: upgrade from [omarchy] when the local version is older.
#
# hyprland is pinned because Omarchy's titlebar plugin is tied to its 0.57.2
# build. The preview picker tracks Omarchy's fixed (>= 0.3.0) release, which
# understands current Hyprland monitor metadata.
hyprland pin
hyprland-preview-share-picker follow
CONFIG
    sudo install -m 644 -o root -g root "$version_check_config_tmp" "$VERSION_CHECK_CONFIG" ||
      die 'Could not install the version guard configuration.'
    rm -f -- "$version_check_config_tmp"
  fi

  version_guard_tmp=$(mktemp)
  cat >"$version_guard_tmp" <<'GUARD_SCRIPT'
#!/bin/bash
# Generated by install-omarchy-on-cachyos.sh. Do not edit this copy directly.
#
# Version guard for Omarchy installed on top of CachyOS.
#
# CachyOS packages must remain the default source so their build flags and
# optimizations keep being used. That means [omarchy] cannot simply be moved
# to the top of pacman.conf: every package it shares with CachyOS would be
# replaced by Omarchy's build.
#
# pacman only compares a local package against the FIRST enabled repository
# that contains it. When a package was deliberately installed from Omarchy
# (or built by hand) at a version newer than the CachyOS candidate, pacman
# prints "local (...) is newer than ..." on every upgrade. IgnorePkg does not
# suppress that message (checked against pacman 7.1.0's lib/libalpm/sync.c).
#
# This guard fixes the situation without changing which repository is the
# default:
#
#   1. Packages listed as "follow" are upgraded from [omarchy] when the local
#      version is older than the one published there.
#   2. Installed packages that are newer than the first CachyOS/Arch candidate
#      are published in a tiny local repository placed before CachyOS. pacman
#      then sees an equal version, stays quiet, and never downgrades them.
#   3. Everything else is left to pacman, so CachyOS remains the default.
#
# Configuration: /var/lib/omarchy-on-cachyos/version-check.conf
#   "<package> pin"     never upgrade from [omarchy]; pin when it is newer
#                       than the default candidate, but keep taking CachyOS
#                       upgrades while the versions are equal
#   "<package> follow"  track the version in [omarchy]

set -Eeuo pipefail

readonly STATE_DIR="/var/lib/omarchy-on-cachyos"
readonly PINS_DIR="$STATE_DIR/pins"
readonly CONFIG="$STATE_DIR/version-check.conf"
readonly PINS_REPO="omarchy-cachyos-pins"
readonly OMARCHY_REPO="omarchy"

log() { printf '==> %s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

if (( EUID != 0 )); then
  exec sudo "$0" "$@"
fi

for command_name in pacman pacman-conf vercmp repo-add awk find install mktemp bsdtar; do
  command -v "$command_name" >/dev/null 2>&1 || die "Required command not found: $command_name"
done

[[ -d $STATE_DIR ]] || die "State directory $STATE_DIR is missing. Run the CachyOS installer first."
[[ -r $CONFIG ]] || die "Configuration file $CONFIG is missing. Run the CachyOS installer first."

install -d -m 755 -o root -g root "$PINS_DIR" || die "Could not create $PINS_DIR."

mapfile -t cache_dirs < <(pacman-conf CacheDir 2>/dev/null) || cache_dirs=()
(( ${#cache_dirs[@]} )) || cache_dirs=("/var/cache/pacman/pkg")

declare -A policy=()
while read -r package_name mode _; do
  [[ -z ${package_name:-} || $package_name == \#* ]] && continue
  case ${mode:-} in
    pin | follow) policy[$package_name]=$mode ;;
  esac
done <"$CONFIG"

local_version() {
  pacman -Q "$1" 2>/dev/null | awk 'NF { print $2; exit }'
}

repo_version() {
  local repository=$1 package_name=$2 version
  version=$(LC_ALL=C pacman -Si "$repository/$package_name" 2>/dev/null |
    awk -F': ' '$1 ~ /^Version[[:space:]]*$/ { print $2; exit }') || return 1
  [[ -n $version ]] || return 1
  printf '%s\n' "$version"
}

# Version in the first enabled repository other than our pin repository; this
# is the candidate pacman would compare against without the guard.
default_candidate() {
  local package_name=$1 repository version
  while read -r repository; do
    [[ -n $repository && $repository != "$PINS_REPO" ]] || continue
    if version=$(repo_version "$repository" "$package_name"); then
      printf '%s\n' "$version"
      return 0
    fi
  done < <(pacman-conf --repo-list)
  return 1
}

version_is_newer() {
  (( $(vercmp "$1" "$2") > 0 ))
}

# A hand-installed package often has no copy left in pacman's cache. Rebuild a
# small package from the files that are actually installed so it can still be
# pinned. It is only a repository candidate: pacman sees the same version as
# the local one and never installs it.
build_pin_package() {
  local package_name=$1 version=$2 destination=$3
  local staging archive_name file
  local -a files=() bsdtar_args=()

  staging=$(mktemp -d) || return 1
  while IFS= read -r file; do
    [[ -n $file ]] || continue
    files+=("${file#/}")
  done < <(pacman -Qql "$package_name" 2>/dev/null) || {
    rm -rf -- "$staging"
    return 1
  }

  {
    printf 'pkgname = %s\n' "$package_name"
    printf 'pkgver = %s\n' "$version"
    printf 'pkgdesc = locally pinned %s\n' "$package_name"
    printf 'url = https://archlinux.org\n'
    printf 'packager = omarchy-cachyos-version-check\n'
    printf 'arch = %s\n' "$(uname -m)"
  } >"$staging/.PKGINFO"

  archive_name="$package_name-$version-$(uname -m).pkg.tar.zst"
  bsdtar_args=(--zstd --no-recursion -cf "$destination/$archive_name" -C "$staging" .PKGINFO -C /)
  for file in "${files[@]}"; do
    bsdtar_args+=("$file")
  done
  if ! bsdtar "${bsdtar_args[@]}"; then
    rm -rf -- "$staging"
    return 1
  fi
  rm -rf -- "$staging"
  printf '%s\n' "$destination/$archive_name"
}

# Rule 1: if a followed Omarchy package is behind the repository, upgrade it.
for package_name in "${!policy[@]}"; do
  [[ ${policy[$package_name]} == follow ]] || continue
  installed=$(local_version "$package_name") || continue
  available=$(repo_version "$OMARCHY_REPO" "$package_name") || continue
  if version_is_newer "$available" "$installed"; then
    log "Upgrading $package_name $installed -> $available from [$OMARCHY_REPO]"
    pacman -S --noconfirm --needed "$OMARCHY_REPO/$package_name"
  fi
done

# Rule 2: publish locally newer packages so pacman sees an equal version.
declare -A need_pin=()
while read -r package_name; do
  [[ -n $package_name ]] || continue
  installed=$(local_version "$package_name") || continue
  candidate=$(default_candidate "$package_name") || continue
  version_is_newer "$installed" "$candidate" && need_pin[$package_name]=$installed
done < <(comm -12 \
  <(pacman -Qnq | sort -u) \
  <(pacman -Slq "$OMARCHY_REPO" 2>/dev/null | sort -u))

# Rebuild the local repository from scratch so removed pins cannot linger.
staging=$(mktemp -d) || die 'Could not create a temporary directory.'
trap 'rm -rf -- "$staging"' EXIT
pin_count=0
for package_name in "${!need_pin[@]}"; do
  installed=${need_pin[$package_name]}
  package_file=""
  for cache_dir in "${cache_dirs[@]}"; do
    [[ -d $cache_dir ]] || continue
    while IFS= read -r candidate_file; do
      if [[ -n $candidate_file ]]; then
        package_file=$candidate_file
        break 2
      fi
    done < <(find "$cache_dir" -maxdepth 1 -type f \
      -name "$package_name-$installed-*.pkg.tar.zst" -print -quit)
  done

  if [[ -z $package_file ]]; then
    # The installed copy may still be in the pin directory from a prior run.
    while IFS= read -r existing_file; do
      [[ -n $existing_file ]] && package_file=$existing_file && break
    done < <(find "$PINS_DIR" -maxdepth 1 -type f \
      -name "$package_name-$installed-*.pkg.tar.zst" -print -quit)
  fi

  if [[ -n $package_file ]]; then
    install -m 644 -o root -g root "$package_file" "$staging/" ||
      die "Could not stage $package_name-$installed."
  else
    log "Rebuilding a pin package for $package_name-$installed from installed files"
    if ! package_file=$(build_pin_package "$package_name" "$installed" "$staging"); then
      warn "No package file found for $package_name-$installed; it cannot be pinned."
      continue
    fi
  fi
  ((pin_count += 1))
done

find "$PINS_DIR" -mindepth 1 -maxdepth 1 -type f -delete ||
  die "Could not clear $PINS_DIR."

if (( pin_count > 0 )); then
  (
    cd "$staging" || exit 1
    repo-add -n -R "$PINS_REPO.db.tar.gz" ./*.pkg.tar.zst
  ) || die 'Could not build the pin repository database.'
  install -m 644 -o root -g root "$staging"/* "$PINS_DIR/" ||
    die "Could not install the pin repository into $PINS_DIR."
else
  # repo-add silently creates nothing when there are no packages.
  tar -czf "$staging/$PINS_REPO.db.tar.gz" --files-from /dev/null ||
    die 'Could not build an empty pin repository database.'
  ln -sf "$PINS_REPO.db.tar.gz" "$staging/$PINS_REPO.db" ||
    die 'Could not create the empty pin repository database link.'
  install -m 644 -o root -g root "$staging"/* "$PINS_DIR/" ||
    die "Could not install the empty pin repository database."
fi

log "Pin repository ready with $pin_count package(s); CachyOS remains the default repository."
GUARD_SCRIPT
  sudo install -m 755 -o root -g root "$version_guard_tmp" "$VERSION_CHECK_BIN" ||
    die 'Could not install the version guard script.'
  rm -f -- "$version_guard_tmp"

  post_update_hook_tmp=$(mktemp)
  cat >"$post_update_hook_tmp" <<'HOOK'
#!/bin/bash
# Keep the CachyOS-first pin set in sync after every `omarchy update`.
command -v omarchy-cachyos-version-check >/dev/null 2>&1 || exit 0
omarchy-cachyos-version-check || true
HOOK
  sudo install -d -m 755 -o root -g root /etc/skel/.config/omarchy/hooks/post-update.d ||
    die 'Could not create the system-wide post-update hook directory.'
  sudo install -m 644 -o root -g root "$post_update_hook_tmp" "$SKEL_POST_UPDATE_HOOK" ||
    die 'Could not install the system-wide post-update hook.'
  mkdir -p "${USER_POST_UPDATE_HOOK%/*}" || die 'Could not create the user post-update hook directory.'
  install -m 644 "$post_update_hook_tmp" "$USER_POST_UPDATE_HOOK" ||
    die 'Could not install the user post-update hook.'
  rm -f -- "$post_update_hook_tmp"

  # pacman -Syy runs before the guard has pinned anything, so the file:// repo
  # needs a valid (empty) database from the very first transaction.
  if [[ ! -e $PINS_DIR/$PINS_REPO_NAME.db.tar.gz ]]; then
    empty_db_tmp=$(mktemp -d)
    tar -czf "$empty_db_tmp/$PINS_REPO_NAME.db.tar.gz" --files-from /dev/null ||
      die 'Could not create the initial pin repository database.'
    ln -sf "$PINS_REPO_NAME.db.tar.gz" "$empty_db_tmp/$PINS_REPO_NAME.db" ||
      die 'Could not link the initial pin repository database.'
    sudo install -m 644 -o root -g root "$empty_db_tmp"/* "$PINS_DIR/" ||
      die 'Could not install the initial pin repository database.'
    rm -rf -- "$empty_db_tmp"
  fi
}

# Always build the final layout from the pre-install backup: pins first,
# CachyOS untouched as the default, Omarchy last. A rerun cannot duplicate
# either block this way.
write_version_guard_pacman_conf() {
  [[ -n $PACMAN_CONF_BACKUP && -f $PACMAN_CONF_BACKUP ]] ||
    die 'No pacman.conf backup is available to apply the final repository order.'
  temporary_conf=$(mktemp)
  awk -v pins_repo="$PINS_REPO_NAME" -v omarchy_server="$OMARCHY_REPO" '
    function print_pins_repo() {
      print "[" pins_repo "]"
      print "SigLevel = Optional TrustAll"
      print "Server = file:///var/lib/omarchy-on-cachyos/pins"
      print ""
    }
    function print_omarchy_repo() {
      print "[omarchy]"
      print "SigLevel = Required DatabaseOptional"
      print "Server = " omarchy_server
      print ""
    }
    /^\[[^]]+\]/ {
      if ($0 == "[" pins_repo "]" || $0 == "[omarchy]") {
        skip_repo = 1
        next
      }
      skip_repo = 0
      if ($0 != "[options]" && !pins_inserted) {
        print_pins_repo()
        pins_inserted = 1
      }
    }
    !skip_repo { print }
    END {
      if (!pins_inserted) print_pins_repo()
      print_omarchy_repo()
    }
  ' "$PACMAN_CONF_BACKUP" >"$temporary_conf" ||
    die 'Could not prepare the final pacman configuration.'
  sudo install -m 644 -o root -g root "$temporary_conf" "$PACMAN_CONF" ||
    die 'Could not apply the final pacman configuration.'
  rm -f -- "$temporary_conf"

  repo_order=$(pacman-conf --repo-list) || die 'Could not read the configured pacman repository order.'
  first_repo=$(awk 'NF { print; exit }' <<<"$repo_order")
  [[ $first_repo == "$PINS_REPO_NAME" ]] ||
    die "The pin repository is not first in pacman.conf (found '$first_repo'); restoring the previous configuration."
  grep -qx 'omarchy' <<<"$repo_order" ||
    die 'The [omarchy] repository is missing after configuration; restoring the previous configuration.'
  last_repo=$(awk 'NF { last = $0 } END { print last }' <<<"$repo_order")
  [[ $last_repo == omarchy ]] ||
    die "Omarchy is not the last repository in pacman.conf (found '$last_repo'); restoring the previous configuration."
}

run_version_guard() {
  "$VERSION_CHECK_BIN" || die 'Could not synchronize the version guard.'
}

configure_version_sync() {
  install_version_guard
  write_version_guard_pacman_conf
  run_version_guard
}

if [[ ${1:-} == '--apply-version-guard' ]]; then
  [[ $# -eq 1 ]] || die 'Usage: install-omarchy-on-cachyos.sh --apply-version-guard'
  [[ $EUID -ne 0 ]] || die 'Run this as the regular user, not with sudo.'
  command -v sudo >/dev/null || die 'sudo is required.'
  command -v pacman >/dev/null || die 'pacman is required.'

  start_sudo_keepalive
  PACMAN_CONF_BACKUP="${PACMAN_CONF}.before-version-guard.$(date +%Y%m%d-%H%M%S)"
  sudo cp -a "$PACMAN_CONF" "$PACMAN_CONF_BACKUP" ||
    die "Could not back up $PACMAN_CONF."
  printf 'Saved: %s\n' "$PACMAN_CONF_BACKUP"
  PACMAN_CONF_CHANGED=true
  configure_version_sync
  PACMAN_CONF_CHANGED=false
  info 'Version guard applied. CachyOS remains the default repository.'
  exit 0
fi

if [[ ${1:-} == '--apply-user-configs' ]]; then
  INSTALL_BUNDLED_APPS=yes
  if [[ ${2:-} == '--skip-bundled-apps' ]]; then
    INSTALL_BUNDLED_APPS=no
    shift
  elif [[ ${2:-} == '--with-bundled-apps' ]]; then
    INSTALL_BUNDLED_APPS=yes
    shift
  fi
  [[ $# -eq 1 ]] || die 'Usage: install-omarchy-on-cachyos.sh --apply-user-configs [--skip-bundled-apps|--with-bundled-apps]'
  display_manager=$(detect_display_manager)
  sync_existing_user_configs
  offer_enable_sddm_if_no_manager "$display_manager"
  exit 0
fi

if [[ ${1:-} == '--sync-browser-theme' ]]; then
  [[ $# -eq 1 ]] || die 'Usage: install-omarchy-on-cachyos.sh --sync-browser-theme'
  [[ $EUID -ne 0 ]] || die 'Run this as the regular user, not with sudo.'
  command -v sudo >/dev/null || die 'sudo is required.'
  command -v pacman >/dev/null || die 'pacman is required.'
  pacman -Q omarchy >/dev/null 2>&1 || pacman -Q omarchy-dev >/dev/null 2>&1 || die 'Omarchy is not installed.'
  command -v omarchy-theme-set-browser >/dev/null || die 'Omarchy browser theme integration is unavailable.'

  start_sudo_keepalive
  ensure_chromium_theme_policy || die 'Could not initialize the Chromium theme policy; inspect the warning above.'
  omarchy-theme-set-browser || die 'Could not synchronize the current Omarchy theme to browsers.'
  info 'Current Omarchy theme synchronized to installed Chromium-based browsers.'
  exit 0
fi

if [[ ${1:-} == '--fix-sddm-first-login' ]]; then
  [[ $# -eq 1 ]] || die 'Usage: install-omarchy-on-cachyos.sh --fix-sddm-first-login'
  [[ $EUID -ne 0 ]] || die 'Run this as the regular user, not with sudo.'
  command -v sudo >/dev/null || die 'sudo is required.'
  command -v pacman >/dev/null || die 'pacman is required.'
  pacman -Q omarchy >/dev/null 2>&1 || pacman -Q omarchy-dev >/dev/null 2>&1 || die 'Omarchy is not installed.'
  command -v sddm >/dev/null || die 'SDDM is not installed.'

  start_sudo_keepalive
  seed_sddm_last_user "$(id -un)" || die 'Could not initialize SDDM; inspect the error above.'
  info 'SDDM will use this account on its next start; the password prompt remains enabled.'
  exit 0
fi

[[ $EUID -ne 0 ]] || die 'Run as your regular user, not with sudo.'
[[ $(uname -m) == x86_64 ]] || die 'This adaptation currently targets x86_64 CachyOS.'

is_cachyos=false
if [[ -r /etc/os-release ]]; then
  # Detect CachyOS through the standard distribution identifiers.
  . /etc/os-release
  id_like=${ID_LIKE:-}
  if [[ ${ID:-} == cachyos || " ${id_like,,} " == *" cachyos "* ]]; then
    is_cachyos=true
  fi
fi
if [[ $is_cachyos == false && -r /etc/lsb-release ]] && grep -Eiq '^(DISTRIB_ID|DISTRIB_DESCRIPTION)=.*cachy' /etc/lsb-release; then
  is_cachyos=true
fi
[[ $is_cachyos == true ]] || die 'CachyOS was not detected in /etc/os-release or /etc/lsb-release.'
command -v pacman >/dev/null || die 'pacman is required.'
command -v sudo >/dev/null || die 'sudo is required.'
command -v btrfs >/dev/null || die 'btrfs-progs is required to verify the root filesystem.'
command -v snapper >/dev/null || die 'snapper is required to verify the root snapshot configuration.'

root_fstype=$(findmnt -n -o FSTYPE /)
[[ $root_fstype == btrfs ]] || die "Root filesystem is '$root_fstype', not Btrfs. No changes made."

if [[ -n ${SSH_CONNECTION:-} ]]; then
  die 'Run this from the local desktop session, not over SSH.'
fi

display_manager=$(detect_display_manager)

if installed_omarchy=$(pacman -Q omarchy-dev 2>/dev/null || pacman -Q omarchy 2>/dev/null); then
  installed_name=$(awk '{print $1}' <<<"$installed_omarchy")
  installed_version=$(awk '{print $2}' <<<"$installed_omarchy")
  die "Omarchy ($installed_name $installed_version) is already installed. Log into Omarchy and run 'omarchy update' to upgrade it safely."
fi
if grep -q '^\[omarchy\]' "$PACMAN_CONF"; then
  die "An [omarchy] repository is already configured in $PACMAN_CONF. Inspect it and rerun; no changes made."
fi

cat <<'NOTICE'
This installs Omarchy's official edge packages on this existing CachyOS
installation. It does NOT format or repartition disks and does NOT uninstall
your existing desktop or switch an enabled display manager. Omarchy 4.6 uses
greetd (with Omarchy's native login screen) instead of SDDM.

It also installs Omarchy's base package set, backs up and applies Omarchy's
defaults to this existing user's home, and runs Omarchy user provisioning.
You can optionally skip Omarchy's bundled apps/tools (the same optional app
list as Omarchy's "Remove preinstalled apps"); core Omarchy packages are still
installed either way. Matching user config files are replaced after being backed
up under ~/.local/backups/. Make a verified backup and Snapper snapshot first.
Later Omarchy upgrades must be done with `omarchy update`.
NOTICE

case $display_manager in
  sddm)
    info 'Detected SDDM; Omarchy provides a native SDDM Wayland session.'
    ;;
  gdm|lightdm|ly)
    info "Detected $display_manager; the installer will register Omarchy in the standard Wayland session directory."
    ;;
  lxdm)
    printf 'Warning: LXDM does not reliably launch Wayland sessions. The Omarchy session may not be selectable; use a Wayland-capable display manager.\n' >&2
    ;;
  none)
    info 'No enabled display manager detected; after installation you can enable Omarchy login (greetd) or leave it disabled.'
    ;;
  unknown)
    info 'Could not identify the current display manager; it will not be switched automatically.'
    ;;
  *)
    info "Detected display manager '$display_manager'; it will not be switched automatically. A standard Wayland session entry will be added where possible."
    ;;
esac

confirm 'Continue with the installation?' no || die 'Cancelled; no changes made.'

INSTALL_BUNDLED_APPS=yes
printf '\nOptional Omarchy apps\n'
printf 'Omarchy includes optional bundled apps/tools (for example LibreOffice, Obsidian, Pinta, and Omarchy desktop apps).\n'
printf "They are not required for Omarchy to work. This uses the same package list as Omarchy's \"Remove preinstalled apps\".\n"
if confirm "Install Omarchy's bundled apps and tools?" yes; then
  INSTALL_BUNDLED_APPS=yes
else
  INSTALL_BUNDLED_APPS=no
  printf 'Bundled apps/tools will be skipped.\n'
fi

start_sudo_keepalive
ui_init "install"
ui_step 2 "Verificando Snapper y preparando instalación"

if ! sudo snapper -c root list-configs 2>/dev/null | grep -q '^root '; then
  die 'Btrfs is present, but a Snapper config named root was not detected. Configure and test Snapper snapshots first; no system changes were made.'
fi

ui_step 5 "Guardando respaldo de pacman.conf"
info 'Saving pacman configuration backup'
backup="${PACMAN_CONF}.before-omarchy.$(date +%Y%m%d-%H%M%S)"
sudo cp -a "$PACMAN_CONF" "$backup"
PACMAN_CONF_BACKUP=$backup
printf 'Saved: %s\n' "$backup"

ui_step 10 "Importando llave y confiando repositorio Omarchy"
info 'Importing and locally trusting the Omarchy repository signing key'
sudo pacman-key --recv-keys "$OMARCHY_KEY_FINGERPRINT" --keyserver keys.openpgp.org
sudo pacman-key --lsign-key "$OMARCHY_KEY_FINGERPRINT"

# CachyOS stays the default repository so its optimized builds keep being
# used. The pin repository is placed before it only for deliberate overrides,
# and [omarchy] goes last to supply the packages CachyOS does not publish.
ui_step 18 "Configurando repositorios (CachyOS por defecto, Omarchy al final)"
info 'Configuring repositories: CachyOS default, Omarchy last, pin repository first'
PACMAN_CONF_CHANGED=true
install_version_guard
write_version_guard_pacman_conf

configure_limine_update_compatibility

ui_step 35 "Refrescando bases de paquetes y verificando release"
info 'Refreshing package databases and checking the official Omarchy edge release'
sudo pacman -Syy
package_name=""
if package_metadata=$(LC_ALL=C pacman -Si omarchy-dev 2>/dev/null); then
  package_name="omarchy-dev"
elif package_metadata=$(LC_ALL=C pacman -Si omarchy 2>/dev/null); then
  package_name="omarchy"
else
  die 'Could not find omarchy-dev or omarchy in the configured repositories.'
fi

package_repo=$(awk -F: '$1 ~ /^Repository[[:space:]]*$/ { sub(/^[[:space:]]+/, "", $2); sub(/[[:space:]]+$/, "", $2); print $2; exit }' <<<"$package_metadata")
repo_version=$(awk -F: '$1 ~ /^Version[[:space:]]*$/ { sub(/^[[:space:]]+/, "", $2); sub(/[[:space:]]+$/, "", $2); print $2; exit }' <<<"$package_metadata")
[[ $package_repo == omarchy ]] || die "Expected the official [omarchy] repository, found '${package_repo:-none}'."
[[ -n $repo_version ]] || die 'Could not determine the Omarchy package version.'

if [[ $package_name == "omarchy-dev" ]]; then
  if (( $(vercmp "$repo_version" "$MIN_OMARCHY_DEV_VERSION") < 0 )); then
    die "The official edge repository offers $package_name $repo_version; this installer requires $MIN_OMARCHY_DEV_VERSION or newer. No system upgrade was started."
  fi
else
  if (( $(vercmp "$repo_version" "$MIN_OMARCHY_VERSION") < 0 )); then
    die "The official repository offers $package_name $repo_version; this installer requires $MIN_OMARCHY_VERSION or newer. No system upgrade was started."
  fi
fi
info "Official Omarchy edge version selected: $package_name $repo_version"

pacman_args=()
skel_alacritty='/etc/skel/.config/alacritty/alacritty.toml'
alacritty_owner=$(pacman -Qqo "$skel_alacritty" 2>/dev/null || true)
if [[ $alacritty_owner == cachyos-* ]]; then
  cat <<EOF
Detected a known CachyOS package file conflict:
  $skel_alacritty (owned by $alacritty_owner)

Omarchy's settings package also supplies this default for newly created users.
The installer will let Omarchy replace only this one /etc/skel template. This
does not change the current user's Alacritty configuration or remove the
CachyOS package.
EOF
  pacman_args+=(--overwrite "${skel_alacritty#/}")
fi

resolve_omarchy_dep_overrides() {
  # When a transitive dependency inside [omarchy] requires a newer rebuild of a
  # shared package (e.g. omarchy-splashd -> aquamarine>=0.16.0-2.3 while
  # cachyos-extra-v3 carries 0.16.0-2.1), another dep (e.g. hyprland) can pull
  # the older CachyOS candidate into the transaction first and cause libalpm to
  # fail resolution. Explicitly prefixing those packages with omarchy/ lets the
  # transaction pick the required version while keeping CachyOS default for all
  # other packages.
  local -a targets=("$@")
  ((${#targets[@]})) || return 0
  command -v python3 >/dev/null 2>&1 || return 0

  python3 - "${targets[@]}" <<'PY'
import os
import re
import subprocess
import sys

def run(cmd):
    env = os.environ.copy()
    env["LC_ALL"] = "C"
    return subprocess.run(cmd, capture_output=True, text=True, env=env)

def parse_si(output):
    blocks = []
    cur = {}
    last_key = None
    for line in output.splitlines():
        if not line.strip():
            if cur:
                blocks.append(cur)
                cur = {}
                last_key = None
            continue
        m = re.match(r'^([A-Za-z ]+?)\s*:\s*(.*)$', line)
        if m:
            last_key = m.group(1).strip()
            cur[last_key] = m.group(2).strip()
        elif last_key and line.startswith(' '):
            cur[last_key] = (cur[last_key] + ' ' + line.strip()).strip()
    if cur:
        blocks.append(cur)
    return blocks

def vercmp(a, b):
    r = run(["vercmp", a, b])
    return int(r.stdout.strip()) if r.returncode == 0 else 0

def satisfies(ver, op, req):
    if op == '=' and '-' not in req and '-' in ver:
        ver = ver.split('-', 1)[0]
    c = vercmp(ver, req)
    if op == '>=': return c >= 0
    if op == '>':  return c > 0
    if op == '=':  return c == 0
    return True

om_list = set(run(["pacman", "-Slq", "omarchy"]).stdout.split())
if not om_list:
    sys.exit(0)

om_info = {}
def get_om_info(names):
    missing = [n for n in names if n in om_list and n not in om_info]
    if not missing:
        return
    r = run(["pacman", "-Si"] + [f"omarchy/{n}" for n in missing])
    for blk in parse_si(r.stdout):
        name = blk.get("Name")
        if name:
            om_info[name] = blk

def get_default_and_om_versions(name):
    r = run(["pacman", "-Si", name])
    def_ver = om_ver = None
    for blk in parse_si(r.stdout):
        repo = blk.get("Repository")
        ver = blk.get("Version")
        if blk.get("Name") != name or not repo or not ver:
            continue
        if repo == "omarchy":
            om_ver = ver
        elif repo != "omarchy-cachyos-pins" and def_ver is None:
            def_ver = ver
    return def_ver, om_ver

seen = set()
frontier = [t for t in sys.argv[1:] if t in om_list]
overrides = []
overrides_set = set()
version_cache = {}

while frontier:
    get_om_info(frontier)
    next_frontier = []
    for pkg in frontier:
        if pkg in seen:
            continue
        seen.add(pkg)
        blk = om_info.get(pkg)
        if not blk:
            continue
        deps_raw = blk.get("Depends On", "")
        if not deps_raw or deps_raw == "None":
            continue
        for dep in deps_raw.split():
            m = re.match(r'^([^<>=]+?)(?:(>=|>|=)(.+))?$', dep)
            if not m:
                continue
            dname, op, req = m.groups()
            if '.so' in dname:
                continue
            if op and dname in om_list:
                if dname not in version_cache:
                    version_cache[dname] = get_default_and_om_versions(dname)
                def_ver, om_ver = version_cache[dname]
                if def_ver and om_ver and not satisfies(def_ver, op, req) and satisfies(om_ver, op, req):
                    if dname not in overrides_set:
                        overrides_set.add(dname)
                        overrides.append(f"omarchy/{dname}")
            if dname in om_list and dname not in seen:
                next_frontier.append(dname)
    frontier = next_frontier

for o in overrides:
    print(o)
PY
}

# Upgrade CachyOS first in its own transaction, then install Omarchy with any
# required versioned dependency overrides from [omarchy] listed first.
ui_step 42 "Actualizando sistema base de CachyOS"
info 'Upgrading existing CachyOS packages before installing Omarchy'
sudo pacman -Su

if [[ $package_name == "omarchy-dev" ]]; then
  target_packages=(omarchy-dev omarchy-settings-dev)
else
  target_packages=(omarchy)
fi
mapfile -t omarchy_dep_overrides < <(resolve_omarchy_dep_overrides "${target_packages[@]}")
if ((${#omarchy_dep_overrides[@]})); then
  info "Selecting required newer package(s) from [omarchy]: ${omarchy_dep_overrides[*]}"
fi

ui_step 52 "Instalando paquetes de Omarchy"
info "Installing $package_name"
sudo pacman -S --needed --ask=4 "${pacman_args[@]}" "${omarchy_dep_overrides[@]}" "${target_packages[@]}"

installed_omarchy=$(pacman -Q "$package_name" 2>/dev/null | awk '{print $2}')
[[ -n $installed_omarchy ]] || die "Package $package_name was not found after the package transaction."
ui_step 62 "Paquetes Omarchy instalados"
info "Installed Omarchy package version: $package_name $installed_omarchy"

# Now that the final repo order is active, pin anything installed at a newer
# version than the CachyOS candidate. Doing this earlier would compare against
# Omarchy's candidate and leave the next update printing warnings.
ui_step 70 "Sincronizando guardián de versiones"
run_version_guard
PACMAN_CONF_CHANGED=false

ui_step 72 "Verificando archivos de arranque (Limine/UKI)"
configure_unencrypted_initramfs_hooks
if ! rebuild_limine_boot_files; then
  die 'Limine boot-file preparation did not complete. Do not reboot until the reported issue is fixed.'
fi

if [[ -r $OMARCHY_SESSION_LOCAL || -r $OMARCHY_SESSION_STANDARD ]]; then
  printf '\nOmarchy Wayland session entry is installed.\n'
else
  printf '\nWarning: the Omarchy Wayland session entry was not found.\n' >&2
fi

ui_step 78 "Aplicando defaults y provisionando usuario"
printf '\nApplying Omarchy defaults and provisioning this existing user.\n'
sync_existing_user_configs yes
offer_enable_sddm_if_no_manager "$display_manager"

final_display_manager=$(detect_display_manager)

ui_step 100 "Instalación completada"

if $UI_ACTIVE; then
  if ui_finish_screen; then
    UI_CLEAR_ON_CLEANUP=true
    stop_sudo_keepalive
    sudo systemctl reboot || sudo reboot
    exit 0
  fi
  UI_CLEAR_ON_CLEANUP=true
  ui_cleanup
  UI_ACTIVE=false
fi

cat <<'DONE'

Omarchy packages and user defaults are installed. Existing desktops and
enabled display managers were left in place. Log out and choose the Omarchy
Wayland session in a compatible display manager.

For future Omarchy updates, use `omarchy update` from an Omarchy session.
DONE

case $final_display_manager in
  none)
    printf '\nNo display manager is enabled. Enable greetd (Omarchy 4.6) or another Wayland-capable manager before rebooting.\n'
    ;;
  greetd)
    printf '\nOmarchy login screen (greetd) is configured. Reboot to sign in directly to Omarchy.\n'
    ;;
  lxdm)
    printf '\nLXDM may not be able to launch the Omarchy Wayland session. Switch to greetd, SDDM, GDM, LightDM, or Ly if it is not listed.\n'
    ;;
  sddm)
    printf '\nUse the Omarchy (Hyprland uwsm) entry in SDDM.\n'
    ;;
  gdm|lightdm|ly)
    printf '\nUse the Omarchy session in %s. LightDM also needs a greeter that lists Wayland sessions.\n' "$final_display_manager"
    ;;
  *)
    printf '\nUse the Omarchy session if your display manager supports standard Wayland session files; custom managers may need manual configuration.\n'
    ;;
esac
