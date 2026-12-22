#!/bin/bash
set -Eeuo pipefail

# Uses Omarchy's signed stable binary repository ONLY to install the packages
# that Omarchy owns (desktop scripts, settings, themes, and Omarchy apps).
# Everything Arch/CachyOS already publishes is installed from CachyOS rolling
# repositories, and the [omarchy] repo is disabled after installation so the
# desktop stays on a calm stable release while CachyOS libraries keep updating.

readonly OMARCHY_KEY_FINGERPRINT="40DFB630FF42BCFFB047046CF0134EE680CAC571"
readonly OMARCHY_REPO="https://pkgs.omarchy.org/stable/\$arch"
readonly MIN_OMARCHY_VERSION="4.6.0"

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
readonly GITHUB_ISSUES_URL="https://github.com/SplashyMorningstar/omarchy-on-cachyos/issues"
readonly UPDATE_COMPAT_HELPER="/usr/local/bin/omarchy-on-cachyos-patch-update"
readonly UPDATE_COMPAT_HOOK="/etc/pacman.d/hooks/95-omarchy-on-cachyos-update-compat.hook"
readonly TITLEBARS_HELPER="/usr/local/bin/omarchy-cachyos-rebuild-titlebars"
readonly TITLEBARS_HOOK="/etc/pacman.d/hooks/95-omarchy-cachyos-titlebars.hook"
readonly TITLEBARS_STAMP="$INSTALL_STATE_DIR/titlebars-built-for.stamp"
readonly CACHE_DIR="/var/cache/omarchy-on-cachyos"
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
  pacman -Q omarchy >/dev/null 2>&1 || die 'Omarchy is not installed yet.'
  pacman -Q omarchy-settings >/dev/null 2>&1 || die 'The Omarchy settings package is not installed.'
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

  local package_list='/usr/share/omarchy/install/omarchy-base.packages'
  [[ -r $package_list ]] || die "Omarchy base package list not found: $package_list"

  local install_bundled_apps=${INSTALL_BUNDLED_APPS:-yes}
  [[ $install_bundled_apps == yes ]] || info 'Skipping Omarchy bundled apps/tools as requested'
  if pacman -Q tealdeer >/dev/null 2>&1; then
    info 'Keeping CachyOS tealdeer; omitting the conflicting tldr package'
  fi

  resolve_pacman_targets base "$package_list"
  local -a base_packages=("${OMARCHY_TARGETS[@]}" "${SYSTEM_TARGETS[@]}")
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

# Repository handling and package target selection.
#
# CachyOS/Arch stays authoritative for every package it publishes. The
# [omarchy] stable repository is enabled only while installing the packages
# Omarchy owns, then commented out so `pacman -Syu` / `omarchy update` never
# replace a rolling CachyOS build with an Omarchy stable build.

OMARCHY_CONF_BEGIN='# >>> omarchy-on-cachyos'
OMARCHY_CONF_END='# <<< omarchy-on-cachyos'

strip_omarchy_conf_markers() {
  awk -v begin="$OMARCHY_CONF_BEGIN" -v end="$OMARCHY_CONF_END" '
    $0 == begin { skipping = 1; next }
    $0 == end { skipping = 0; in_omarchy = 0; next }
    skipping { next }
    /^\[[^]]+\]/ {
      in_omarchy = ($0 == "[omarchy]" || $0 == "[omarchy-cachyos-pins]")
    }
    !in_omarchy { print }
  ' "$1"
}

enable_omarchy_repo() {
  [[ -n $PACMAN_CONF_BACKUP && -f $PACMAN_CONF_BACKUP ]] ||
    die 'No pacman.conf backup is available to configure the Omarchy repository.'
  temporary_conf=$(mktemp)
  strip_omarchy_conf_markers "$PACMAN_CONF_BACKUP" >"$temporary_conf" ||
    die 'Could not prepare the pacman configuration.'
  cat >>"$temporary_conf" <<EOF
$OMARCHY_CONF_BEGIN
[omarchy]
SigLevel = Required DatabaseOptional
Server = $OMARCHY_REPO
$OMARCHY_CONF_END
EOF
  sudo install -m 644 -o root -g root "$temporary_conf" "$PACMAN_CONF" ||
    die 'Could not apply the pacman configuration.'
  rm -f -- "$temporary_conf"
  grep -qx 'omarchy' <<<"$(pacman-conf --repo-list)" ||
    die 'The [omarchy] repository is not active; restoring the previous configuration.'
}

disable_omarchy_repo() {
  [[ -n $PACMAN_CONF_BACKUP && -f $PACMAN_CONF_BACKUP ]] ||
    die 'No pacman.conf backup is available to finalize the repository configuration.'
  temporary_conf=$(mktemp)
  strip_omarchy_conf_markers "$PACMAN_CONF_BACKUP" >"$temporary_conf" ||
    die 'Could not prepare the final pacman configuration.'
  cat >>"$temporary_conf" <<EOF
$OMARCHY_CONF_BEGIN
# Omarchy stable packages stay installed from $OMARCHY_REPO.
# This repository is intentionally disabled so CachyOS rolling builds remain
# authoritative for all packages Arch publishes. Uncomment the three lines
# below if you want to receive Omarchy stable package updates.
# [omarchy]
# SigLevel = Required DatabaseOptional
# Server = $OMARCHY_REPO
$OMARCHY_CONF_END
EOF
  sudo install -m 644 -o root -g root "$temporary_conf" "$PACMAN_CONF" ||
    die 'Could not apply the final pacman configuration.'
  rm -f -- "$temporary_conf"
  if pacman-conf --repo-list | grep -qx 'omarchy'; then
    die 'The [omarchy] repository is still active; restoring the previous configuration.'
  fi
}

install_update_compat() {
  local tmp_helper tmp_hook
  tmp_helper=$(mktemp)
  cat >"$tmp_helper" <<'PATCH_UPDATE_EOF'
#!/bin/bash
set -euo pipefail

# Managed by omarchy-on-cachyos: keep `omarchy update` working while [omarchy]
# is disabled, and add the CachyOS installer's GitHub Issues link to update
# failure messages alongside Omarchy's Discord link.

python3 - <<'PY'
from pathlib import Path
import sys

ISSUES_URL = "https://github.com/SplashyMorningstar/omarchy-on-cachyos/issues"
KEYRING_MARKER = "# omarchy-on-cachyos: filter unavailable omarchy-keyring"
UPDATE_MARKER = "omarchy-on-cachyos/issues"

def patch_keyring():
    path = Path("/usr/bin/omarchy-update-keyring")
    if not path.is_file():
        return
    text = path.read_text(encoding="utf-8")
    if KEYRING_MARKER in text:
        return
    target = 'echo -e "\\e[32m\\n$(omarchy-i18n update.signingKeys)\\e[0m"'
    if target not in text:
        print("Warning: omarchy-update-keyring changed upstream; skipped CachyOS keyring patch.", file=sys.stderr)
        return
    snippet = (
        f"{KEYRING_MARKER}\n"
        "if ! pacman-conf --repo-list 2>/dev/null | grep -qx 'omarchy'; then\n"
        "  _ooc_keyrings=()\n"
        '  for _ooc_k in "${keyrings[@]}"; do\n'
        '    [[ $_ooc_k == "omarchy-keyring" ]] && continue\n'
        '    _ooc_keyrings+=("$_ooc_k")\n'
        "  done\n"
        '  keyrings=("${_ooc_keyrings[@]}")\n'
        "  unset _ooc_keyrings _ooc_k\n"
        "fi\n"
        "if pacman -Qq cachyos-keyring &>/dev/null && pacman -Sl cachyos 2>/dev/null | grep -q ' cachyos-keyring '; then\n"
        '  [[ " ${keyrings[*]} " == *" cachyos-keyring "* ]] || keyrings+=(cachyos-keyring)\n'
        "fi\n"
    )
    path.write_text(text.replace(target, snippet + target, 1), encoding="utf-8")

def patch_update():
    path = Path("/usr/bin/omarchy-update")
    if not path.is_file():
        return
    text = path.read_text(encoding="utf-8")
    if UPDATE_MARKER in text:
        return
    old = "$(omarchy-i18n update.failedHelp https://omarchy.org/discord)\\033[0m"
    new = (
        "$(omarchy-i18n update.failedHelp https://omarchy.org/discord)"
        f"\\nFor Omarchy on CachyOS issues, report bugs at {ISSUES_URL}\\033[0m"
    )
    if old not in text:
        print("Warning: omarchy-update changed upstream; skipped GitHub issues link patch.", file=sys.stderr)
        return
    path.write_text(text.replace(old, new, 1), encoding="utf-8")

patch_keyring()
patch_update()
PY
PATCH_UPDATE_EOF

  tmp_hook=$(mktemp)
  cat >"$tmp_hook" <<EOF
[Trigger]
Operation = Install
Operation = Upgrade
Type = Package
Target = omarchy

[Action]
Description = Applying Omarchy on CachyOS update compatibility...
When = PostTransaction
Exec = $UPDATE_COMPAT_HELPER
EOF

  sudo install -d -m 755 /usr/local/bin /etc/pacman.d/hooks
  sudo install -m 755 -o root -g root "$tmp_helper" "$UPDATE_COMPAT_HELPER"
  sudo install -m 644 -o root -g root "$tmp_hook" "$UPDATE_COMPAT_HOOK"
  rm -f -- "$tmp_helper" "$tmp_hook"

  info 'Applying CachyOS compatibility for `omarchy update`'
  sudo "$UPDATE_COMPAT_HELPER" || printf 'Warning: could not apply `omarchy update` compatibility patch.\n' >&2
}

install_titlebars_rebuild_helper() {
  local tmp_helper tmp_hook
  tmp_helper=$(mktemp)
  cat >"$tmp_helper" <<'REBUILD_TITLEBARS_EOF'
#!/bin/bash
set -euo pipefail

# Managed by omarchy-on-cachyos: rebuild omarchy-hyprland-titlebars against
# the locally installed CachyOS Hyprland headers/ABI so floating window
# titlebars load without version-mismatch errors.

FORCE=0
[[ ${1:-} == "--force" ]] && FORCE=1

TITLEBARS_SO="/usr/lib/omarchy-hyprland-titlebars/titlebars.so"
VERSION_H="/usr/include/hyprland/src/version.h"
STATE_DIR="/var/lib/omarchy-on-cachyos"
STAMP_FILE="$STATE_DIR/titlebars-built-for.stamp"
CACHE_DIR="/var/cache/omarchy-on-cachyos"

[[ -r $VERSION_H ]] || exit 0
pacman -Qq omarchy-hyprland-titlebars >/dev/null 2>&1 || exit 0

compute_stamp() {
  local so_hash="missing" commit_hash="unknown" pkgs
  if [[ -f $TITLEBARS_SO ]]; then
    so_hash=$(sha256sum "$TITLEBARS_SO" | awk '{print $1}')
  fi
  commit_hash=$(awk -F'"' '/^#define[[:space:]]+GIT_COMMIT_HASH[[:space:]]+"/ { print $2; exit }' "$VERSION_H" 2>/dev/null || echo unknown)
  pkgs=$(LC_ALL=C pacman -Q omarchy-hyprland-titlebars hyprland aquamarine hyprutils hyprgraphics hyprcursor hyprlang 2>/dev/null | sort | tr '\n' ' ' || true)
  printf 'so=%s\ncommit=%s\npkgs=%s\n' "$so_hash" "$commit_hash" "$pkgs"
}

current_stamp=$(compute_stamp)
if (( FORCE == 0 )) && [[ -r $STAMP_FILE ]] && [[ $(<"$STAMP_FILE") == "$current_stamp" ]]; then
  exit 0
fi

for cmd in curl tar cmake pkg-config c++; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Warning: '$cmd' not found; skipping omarchy-hyprland-titlebars rebuild." >&2
    exit 0
  fi
done

pkgver=$(pacman -Q omarchy-hyprland-titlebars | awk '{print $2}')
ver=${pkgver%%-*}
if [[ ! $ver =~ ^[0-9][0-9A-Za-z._-]*$ ]]; then
  echo "Warning: unexpected omarchy-hyprland-titlebars version '$pkgver'; skipping rebuild." >&2
  exit 0
fi

mkdir -p "$CACHE_DIR" "$STATE_DIR"
tarball="$CACHE_DIR/omarchy-hyprland-titlebars-v${ver}.tar.gz"
url="https://github.com/omacom/omarchy-hyprland-titlebars/archive/refs/tags/v${ver}.tar.gz"

if [[ ! -s $tarball ]]; then
  tmp_tar=$(mktemp "$CACHE_DIR/.titlebars.XXXXXX")
  if ! curl -fsSL --connect-timeout 5 --max-time 45 "$url" -o "$tmp_tar"; then
    rm -f -- "$tmp_tar"
    echo "Warning: could not download $url; run $0 later when online to rebuild floating titlebars." >&2
    exit 0
  fi
  mv -f -- "$tmp_tar" "$tarball"
fi

tmpdir=$(mktemp -d)
trap 'rm -rf -- "$tmpdir"' EXIT

if ! tar -xzf "$tarball" -C "$tmpdir"; then
  rm -f -- "$tarball"
  echo "Warning: could not extract $tarball; skipping rebuild." >&2
  exit 0
fi

src="$tmpdir/omarchy-hyprland-titlebars-${ver}"
if [[ ! -f $src/CMakeLists.txt ]]; then
  echo "Warning: unexpected archive layout for omarchy-hyprland-titlebars v${ver}; skipping rebuild." >&2
  exit 0
fi

echo "==> Rebuilding omarchy-hyprland-titlebars v${ver} for installed Hyprland ABI"
if ! cmake -S "$src" -B "$tmpdir/build" -DCMAKE_BUILD_TYPE=Release >/dev/null ||
   ! cmake --build "$tmpdir/build" -j"$(nproc)" >/dev/null; then
  echo "Warning: omarchy-hyprland-titlebars rebuild failed against current Hyprland headers." >&2
  echo "Warning: retry later with: sudo $0 --force" >&2
  exit 0
fi

if [[ ! -s $tmpdir/build/titlebars.so ]]; then
  echo "Warning: titlebars.so was not produced; skipping install." >&2
  exit 0
fi

install -d -m 755 "$(dirname -- "$TITLEBARS_SO")"
install -m 755 -o root -g root "$tmpdir/build/titlebars.so" "$TITLEBARS_SO"
compute_stamp >"$STAMP_FILE"
echo "==> Installed rebuilt titlebars.so"
REBUILD_TITLEBARS_EOF

  tmp_hook=$(mktemp)
  cat >"$tmp_hook" <<EOF
[Trigger]
Operation = Install
Operation = Upgrade
Type = Package
Target = omarchy-hyprland-titlebars
Target = hyprland
Target = aquamarine
Target = hyprutils
Target = hyprgraphics
Target = hyprcursor
Target = hyprlang

[Action]
Description = Rebuilding Omarchy floating titlebars for CachyOS Hyprland...
When = PostTransaction
Exec = $TITLEBARS_HELPER
EOF

  sudo install -d -m 755 /usr/local/bin /etc/pacman.d/hooks
  sudo install -m 755 -o root -g root "$tmp_helper" "$TITLEBARS_HELPER"
  sudo install -m 644 -o root -g root "$tmp_hook" "$TITLEBARS_HOOK"
  rm -f -- "$tmp_helper" "$tmp_hook"

  info 'Rebuilding Omarchy floating titlebars for CachyOS Hyprland'
  sudo "$TITLEBARS_HELPER" --force || printf 'Warning: floating titlebars rebuild did not complete.\n' >&2
}

# Resolve repository-qualified pacman targets so an Omarchy stable build can
# never be chosen for a package that CachyOS/Arch also publishes (pacman picks
# the highest available version, not the first repository in pacman.conf).
# mode "core": dependency closure of omarchy + omarchy-settings.
# mode "base": Omarchy packages in omarchy-base.packages and their dependencies,
#              plus the repo-qualified system packages from that same list.
# Sets OMARCHY_TARGETS and SYSTEM_TARGETS arrays.
resolve_pacman_targets() {
  local mode=$1 package_list=${2:-}
  local output
  output=$(python3 - "$mode" "$package_list" "$INSTALL_BUNDLED_APPS" "${OMARCHY_BUNDLED_PACKAGES[*]}" <<'PY'
import re
import subprocess
import sys

mode, package_list, bundled, bundled_arg = sys.argv[1:5]

import os

def run(cmd):
    env = dict(os.environ, LC_ALL="C")
    return subprocess.run(cmd, capture_output=True, text=True, env=env)

system_repo = {}
for line in run(["pacman", "-Sl"]).stdout.splitlines():
    parts = line.split()
    if len(parts) >= 2 and parts[0] != "omarchy" and "pins" not in parts[0]:
        system_repo.setdefault(parts[1], parts[0])

omarchy_names = set(run(["pacman", "-Slq", "omarchy"]).stdout.split())
omarchy_only = omarchy_names - set(system_repo)

def parse_si(output):
    res = {}
    for block in output.split("\n\n"):
        cur, key = {}, None
        for line in block.splitlines():
            m = re.match(r'^([A-Za-z ]+?)\s*:\s*(.*)$', line)
            if m:
                key = m.group(1).strip()
                cur[key] = m.group(2).strip()
            elif key and line.startswith(" "):
                cur[key] += " " + line.strip()
        name = cur.get("Name")
        if name:
            deps = []
            for dep in cur.get("Depends On", "").split():
                dm = re.match(r'^([^<>=]+?)(?:(>=|>|=)(.+))?$', dep)
                if dm and ".so" not in dm.group(1):
                    deps.append(dm.group(1))
            res[name] = deps
    return res

def deps_for(names):
    out = {}
    names = sorted(set(names))
    for i in range(0, len(names), 150):
        chunk = names[i:i + 150]
        out.update(parse_si(run(["pacman", "-Si"] + [f"omarchy/{n}" for n in chunk]).stdout))
    return out

deps = deps_for(omarchy_only)

base = []
if mode == "base":
    with open(package_list) as f:
        base = [line.strip() for line in f if line.strip() and not line.startswith("#")]
    if bundled != "yes":
        skip = set(bundled_arg.split())
        base = [p for p in base if p not in skip]
    if run(["pacman", "-Q", "tealdeer"]).returncode == 0:
        base = [p for p in base if p != "tldr"]

seed = {"omarchy", "omarchy-settings"} if mode == "core" else set(base) & omarchy_only
seen = set()
frontier = list(seed)
while frontier:
    p = frontier.pop()
    if p in seen or p not in omarchy_only:
        continue
    seen.add(p)
    for d in deps.get(p, []):
        if d in omarchy_only and d not in seen:
            frontier.append(d)

own = seen
sys_names = set()
for p in own:
    for d in deps.get(p, []):
        # Only repo-qualify dependencies that [omarchy] also publishes.
        # Non-overlapping deps (e.g. zlib) must be left for pacman to resolve
        # so CachyOS provider packages like zlib-ng-compat stay satisfied
        # instead of forcing a conflicting literal package install.
        if d in system_repo and d in omarchy_names and d not in own:
            sys_names.add(d)
if mode == "base":
    for p in base:
        if p in system_repo:
            sys_names.add(p)
        elif p not in omarchy_only and run(["pacman", "-Q", p]).returncode != 0:
            print(f"Warning: base package '{p}' was not found in the configured repositories", file=sys.stderr)

for p in sorted(own):
    print("omarchy/" + p)
for p in sorted(sys_names):
    print(system_repo[p] + "/" + p)
PY
) || die 'Could not resolve Omarchy package targets.'

  OMARCHY_TARGETS=()
  SYSTEM_TARGETS=()
  local line
  while IFS= read -r line; do
    [[ -n $line ]] || continue
    case $line in
      omarchy/*) OMARCHY_TARGETS+=("$line") ;;
      *) SYSTEM_TARGETS+=("$line") ;;
    esac
  done <<<"$output"
}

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
  pacman -Q omarchy >/dev/null 2>&1 || die 'Omarchy is not installed.'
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
  pacman -Q omarchy >/dev/null 2>&1 || die 'Omarchy is not installed.'
  command -v sddm >/dev/null || die 'SDDM is not installed.'

  start_sudo_keepalive
  seed_sddm_last_user "$(id -un)" || die 'Could not initialize SDDM; inspect the error above.'
  info 'SDDM will use this account on its next start; the password prompt remains enabled.'
  exit 0
fi

if [[ ${1:-} == '--apply-cachyos-compat' ]]; then
  [[ $# -eq 1 ]] || die 'Usage: install-omarchy-on-cachyos.sh --apply-cachyos-compat'
  [[ $EUID -ne 0 ]] || die 'Run this as the regular user, not with sudo.'
  command -v sudo >/dev/null || die 'sudo is required.'
  command -v pacman >/dev/null || die 'pacman is required.'
  pacman -Q omarchy >/dev/null 2>&1 || die 'Omarchy is not installed.'

  start_sudo_keepalive
  install_update_compat
  install_titlebars_rebuild_helper
  info 'CachyOS compatibility helpers applied. Reload Hyprland (hyprctl reload) if you are already in a session.'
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

if installed_omarchy=$(pacman -Q omarchy 2>/dev/null); then
  installed_version=$(awk '{print $2}' <<<"$installed_omarchy")
  die "Omarchy $installed_version is already installed. Log into Omarchy and run 'omarchy update' to upgrade it safely."
fi
if grep -q '^\[omarchy\]' "$PACMAN_CONF"; then
  die "An [omarchy] repository is already configured in $PACMAN_CONF. Inspect it and rerun; no changes made."
fi

cat <<'NOTICE'
This installs Omarchy's official stable packages on this existing CachyOS
installation. It does NOT format or repartition disks and does NOT uninstall
your existing desktop or switch an enabled display manager. Omarchy 4.6 uses
greetd (with Omarchy's native login screen) instead of SDDM.

Only the packages Omarchy owns are taken from pkgs.omarchy.org/stable;
everything Arch publishes is installed from CachyOS rolling repositories.
After installation the [omarchy] repository is disabled so Omarchy's frozen
stable desktop stays calm while CachyOS keeps updating the rest of the system.

It also backs up and applies Omarchy's defaults to this existing user's home
and runs Omarchy user provisioning. You can optionally skip Omarchy's bundled
apps/tools (the same optional app list as Omarchy's "Remove preinstalled
apps"); core Omarchy packages are still installed either way. Matching user
config files are replaced after being backed up under ~/.local/backups/.
Make a verified backup and Snapper snapshot first. Later system upgrades use
`omarchy update`.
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

ui_step 10 "Actualizando CachyOS y preparando repositorios"
info 'Refreshing and upgrading existing CachyOS packages before installing Omarchy'
sudo pacman -Syy
sudo pacman -Su

info 'Importing and locally trusting the Omarchy repository signing key'
sudo pacman-key --recv-keys "$OMARCHY_KEY_FINGERPRINT" --keyserver keys.openpgp.org
sudo pacman-key --lsign-key "$OMARCHY_KEY_FINGERPRINT"

configure_limine_update_compatibility

ui_step 30 "Habilitando repositorio Omarchy stable para la instalación"
info "Enabling the official Omarchy stable repository: $OMARCHY_REPO"
PACMAN_CONF_CHANGED=true
enable_omarchy_repo
sudo pacman -Syy

package_metadata=$(LC_ALL=C pacman -Si omarchy/omarchy) ||
  die 'Could not find omarchy in the official [omarchy] stable repository.'
package_repo=$(awk -F: '$1 ~ /^Repository[[:space:]]*$/ { sub(/^[[:space:]]+/, "", $2); sub(/[[:space:]]+$/, "", $2); print $2; exit }' <<<"$package_metadata")
repo_version=$(awk -F: '$1 ~ /^Version[[:space:]]*$/ { sub(/^[[:space:]]+/, "", $2); sub(/[[:space:]]+$/, "", $2); print $2; exit }' <<<"$package_metadata")
[[ $package_repo == omarchy ]] || die "Expected the official [omarchy] repository, found '${package_repo:-none}'."
[[ -n $repo_version ]] || die 'Could not determine the Omarchy package version.'
if (( $(vercmp "$repo_version" "$MIN_OMARCHY_VERSION") < 0 )); then
  die "The official stable repository offers omarchy $repo_version; this installer requires $MIN_OMARCHY_VERSION or newer. No system upgrade was started."
fi
info "Official Omarchy stable version selected: $repo_version"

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

ui_step 52 "Instalando paquetes propios de Omarchy (stable)"
info 'Installing the core Omarchy packages from stable, with CachyOS dependencies'
resolve_pacman_targets core
sudo pacman -S --needed --ask=4 "${pacman_args[@]}" -- "${OMARCHY_TARGETS[@]}" "${SYSTEM_TARGETS[@]}"

installed_omarchy=$(pacman -Q omarchy 2>/dev/null | awk '{print $2}')
[[ -n $installed_omarchy ]] || die 'Package omarchy was not found after the package transaction.'
ui_step 62 "Paquetes Omarchy instalados"
info "Installed Omarchy stable version: $installed_omarchy"

ui_step 70 "Instalando paquetes base y aplicando defaults"
printf '\nApplying Omarchy defaults and provisioning this existing user.\n'
sync_existing_user_configs yes

ui_step 74 "Deshabilitando repositorio Omarchy (CachyOS rolling al día)"
info 'Disabling [omarchy] so CachyOS rolling builds stay authoritative'
disable_omarchy_repo
PACMAN_CONF_CHANGED=false

ui_step 78 "Configurando compatibilidad de omarchy update"
install_update_compat

ui_step 82 "Compilando barras de título para Hyprland de CachyOS"
install_titlebars_rebuild_helper

ui_step 88 "Verificando archivos de arranque (Limine/UKI)"
configure_unencrypted_initramfs_hooks
if ! rebuild_limine_boot_files; then
  die 'Limine boot-file preparation did not complete. Do not reboot until the reported issue is fixed.'
fi

if [[ -r $OMARCHY_SESSION_LOCAL || -r $OMARCHY_SESSION_STANDARD ]]; then
  printf '\nOmarchy Wayland session entry is installed.\n'
else
  printf '\nWarning: the Omarchy Wayland session entry was not found.\n' >&2
fi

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

Omarchy stable packages and user defaults are installed. The [omarchy]
repository is disabled so CachyOS rolling builds stay authoritative for all
Arch packages. Existing desktops and enabled display managers were left in
place. Log out and choose the Omarchy Wayland session in a compatible display
manager.

For future system updates, use `omarchy update` from an Omarchy session.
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
