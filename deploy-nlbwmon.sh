#!/usr/bin/env bash
set -Eeuo pipefail

VERSION='25.12.6'
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VERSION_FILE="$SCRIPT_DIR/openwrt/fork-version.mk"
[[ -f "$VERSION_FILE" ]] || { echo "Missing $VERSION_FILE" >&2; exit 1; }
FORK_VERSION="$(sed -n 's/^FORK_PKG_VERSION:=//p' "$VERSION_FILE")"
FORK_RELEASE="$(sed -n 's/^FORK_PKG_RELEASE:=//p' "$VERSION_FILE")"
[[ "$FORK_VERSION" =~ ^[0-9A-Za-z._]+$ && "$FORK_RELEASE" =~ ^[0-9]+$ ]] || { echo 'Invalid package version' >&2; exit 1; }
PACKAGE="nlbwmon-${FORK_VERSION}-r${FORK_RELEASE}.apk"
BASE="$HOME/projects/openwrt-packages/$VERSION"
BACKUP_ROOT="$HOME/nlbwmon-deploy-backups"
LAB_HOST=''
FILOGIC_HOST=''
CONFIG="$SCRIPT_DIR/deploy-nlbwmon.local.conf"
[[ -f "$CONFIG" ]] && source "$CONFIG"
SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=10)
TARGET='' HOST='' MODE=''
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
usage() { printf 'Usage: %s [--help]\nInteractive nlbwmon check/deploy/rollback for OpenWrt %s.\n' "$0" "$VERSION"; }
[[ $# -eq 0 ]] || { [[ $# -eq 1 && $1 == --help ]] && { usage; exit 0; }; usage; exit 2; }
[[ -t 0 && -t 1 ]] || fail 'Interactive terminal required'
for c in ssh scp sha256sum tar mktemp awk cmp; do command -v "$c" >/dev/null || fail "Missing: $c"; done
valid_host() { [[ "$HOST" =~ ^[a-zA-Z0-9_.-]+@[a-zA-Z0-9_.:-]+$ ]]; }
remote() { ssh "${SSH_OPTS[@]}" "$HOST" "$@"; }

choose_target() {
  printf '\nChoose platform:\n  1) x86-64 — lab VM\n  2) filogic — MediaTek\n  0) Cancel\n'
  local n; read -r -p 'Selection: ' n
  case "$n" in
    1) TARGET=x86-64; HOST=$LAB_HOST; RELEASE_TARGET=x86/64; RELEASE_ARCH=x86_64; APK_DIR=x86-64 ;;
    2) TARGET=filogic; HOST=$FILOGIC_HOST; RELEASE_TARGET=mediatek/filogic; RELEASE_ARCH=aarch64_cortex-a53; APK_DIR=mediatek-filogic ;;
    0) exit 0 ;;
    *) printf 'Invalid choice\n'; return 1 ;;
  esac
}
choose_host() {
  local prefix var answer i
  local -a names=() hosts=()
  case "$TARGET" in x86-64) prefix=LAB_HOST ;; filogic) prefix=FILOGIC_HOST ;; esac
  while IFS= read -r var; do
    [[ "$var" == "$prefix" || "$var" == "${prefix}_"* ]] || continue
    [[ -n "${!var}" ]] || continue
    names+=("$var")
    hosts+=("${!var}")
  done < <(compgen -A variable "$prefix" | LC_ALL=C sort)
  printf '\nSSH destination:\n'
  for i in "${!hosts[@]}"; do
    printf '  %d) %s — %s\n' "$((i+1))" "${names[i]}" "${hosts[i]}"
  done
  printf '  %d) Enter manually\n  0) Back\n' "$((${#hosts[@]}+1))"
  read -r -p 'Selection: ' answer
  [[ "$answer" =~ ^[1-9][0-9]{0,5}$ ]] || return 1
  if (( answer == ${#hosts[@]}+1 )); then
    read -r -p 'SSH destination (user@host): ' HOST
  elif (( answer <= ${#hosts[@]} )); then
    HOST=${hosts[answer-1]}
  else
    return 1
  fi
  valid_host || { printf 'Invalid SSH destination\n'; return 1; }
}
choose_mode() {
  printf '\nOperation:\n  1) Check only (read-only)\n  2) Deploy custom package\n  3) Roll back to official repository package\n  0) Cancel\n'
  local n; read -r -p 'Selection: ' n
  case "$n" in 1) MODE=check ;; 2) MODE=deploy ;; 3) MODE=rollback ;; 0) exit 0 ;; *) return 1 ;; esac
}
while :; do
  choose_target || continue
  choose_host || continue
  choose_mode || continue
  APK="$BASE/$APK_DIR/$PACKAGE"
  printf '\n========== REVIEW ==========\n'
  printf 'Operation:       %s\nPlatform:        %s\nSSH destination: %s\nOpenWrt version: %s\nOpenWrt target:  %s\nPackage arch:    %s\nPackage version: %s\nCustom APK:      %s\nBackup root:     %s\n' "$MODE" "$TARGET" "$HOST" "$VERSION" "$RELEASE_TARGET" "$RELEASE_ARCH" "${FORK_VERSION}-r${FORK_RELEASE}" "$APK" "$BACKUP_ROOT"
  printf '============================\n  1) Continue\n  2) Choose again\n  0) Cancel\n'
  read -r -p 'Selection: ' answer
  case "$answer" in 1) break ;; 2) continue ;; 0) exit 0 ;; esac
done

if [[ $MODE == deploy ]]; then [[ -f "$APK" ]] || fail "Custom APK missing: $APK"; fi
printf '\nChecking device identity and prerequisites...\n'
remote_check='set -eu
. /etc/openwrt_release
[ "$DISTRIB_RELEASE" = "$1" ] || { echo "OpenWrt release mismatch" >&2; exit 1; }
[ "$DISTRIB_TARGET" = "$2" ] || { echo "OpenWrt target mismatch" >&2; exit 1; }
[ "$DISTRIB_ARCH" = "$3" ] || { echo "OpenWrt architecture mismatch" >&2; exit 1; }
for c in apk sha256sum tar; do command -v "$c" >/dev/null || { echo "Missing remote command: $c" >&2; exit 1; }; done
if apk info -e nlbwmon >/dev/null; then
  [ -x /usr/sbin/nlbw ] && [ -x /etc/init.d/nlbwmon ] && [ -f /etc/config/nlbwmon ] || { echo "Installed nlbwmon is incomplete" >&2; exit 1; }
  echo installed
else
  echo absent
fi
'
INSTALL_STATE=$(remote "sh -s -- '$VERSION' '$RELEASE_TARGET' '$RELEASE_ARCH'" <<< "$remote_check") || fail 'Remote identity mismatch or missing prerequisites. No changes made.'
case "$INSTALL_STATE" in installed|absent) ;; *) fail 'Unexpected remote package state';; esac
printf 'Package state: %s\n' "$INSTALL_STATE"
if [[ $INSTALL_STATE == absent && $MODE == rollback ]]; then fail 'No installed nlbwmon to roll back'; fi
remote 'printf "Hostname: "; cat /proc/sys/kernel/hostname; if apk info -e nlbwmon >/dev/null; then apk list --installed nlbwmon; printf "Binary SHA256: "; sha256sum /usr/sbin/nlbwmon; fi; flow=$(uci -q get nlbwmon.flow_export.enabled 2>/dev/null || true); printf "Flow export enabled: %s\n" "${flow:-not configured}"'
if [[ $MODE == deploy ]]; then LOCAL_SHA=$(sha256sum "$APK" | awk '{print $1}'); printf 'Local APK SHA256: %s\n' "$LOCAL_SHA"; fi
if [[ $MODE == check ]]; then printf '\nCHECK OK. No changes made.\n'; exit 0; fi

INSTALL_LUCI=0
if [[ $MODE == deploy && $INSTALL_STATE == absent ]]; then
  if remote 'apk info -e luci-app-nlbwmon >/dev/null'; then
    printf 'LuCI application already installed.\n'
  else
    while :; do
      printf '\nOptional components:\n  1) nlbwmon only\n  2) nlbwmon + LuCI\n  0) Cancel\n'
      read -r -p 'Selection: ' answer
      case "$answer" in
        1) break ;;
        2) INSTALL_LUCI=1; break ;;
        0) exit 0 ;;
        *) printf 'Invalid choice\n' ;;
      esac
    done
  fi
  printf 'Install LuCI application: %s\n' "$INSTALL_LUCI"
fi

# Explicit official package selection, not a generic 'apk upgrade'. Pre-fetch before stopping the service.
if [[ $MODE == rollback ]]; then
  printf '\nChecking official repository package availability (read-only)...\n'
  STOCK_LIST=$(remote 'apk update >/dev/null && apk list -a nlbwmon') || fail 'Cannot query official repository. No changes made.'
  printf '%s\n' "$STOCK_LIST"
  STOCK_VERSIONS=$(printf '%s\n' "$STOCK_LIST" | awk -v arch="$RELEASE_ARCH" '$1 ~ /^nlbwmon-/ && $2 == arch && index($0, "[upgradable from:") {v=$1; sub(/^nlbwmon-/, "", v); print v}')
  [[ $(printf '%s\n' "$STOCK_VERSIONS" | sed '/^$/d' | wc -l) -eq 1 ]] || fail 'Expected exactly one official package candidate for target architecture. No changes made.'
  STOCK_VERSION=$STOCK_VERSIONS
  [[ "$STOCK_VERSION" =~ ^[0-9A-Za-z.~_+-]+$ ]] || fail 'Invalid stock version'
  [[ "$STOCK_VERSION" != "$FORK_VERSION-r$FORK_RELEASE" ]] || fail 'Stock version equals fork version'
  printf 'Selected official package: nlbwmon-%s (%s)\n' "$STOCK_VERSION" "$RELEASE_ARCH"
fi

printf '\nWARNING: %s will stop/restart nlbwmon. No automatic rollback on failure.\n' "$MODE"
printf 'Live database is preserved. A backup is taken while the service runs and may not be fully consistent.\n'
read -r -p "Type exactly '${MODE^^}' to proceed: " confirm
[[ "$confirm" == "${MODE^^}" ]] || { echo 'Cancelled'; exit 0; }

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
SAFE_HOST=${HOST//@/_}; SAFE_HOST=${SAFE_HOST//:/_}
BACKUP_DIR="$BACKUP_ROOT/$SAFE_HOST-$TARGET-$STAMP"
(umask 077; mkdir -p "$BACKUP_DIR")
printf '%s\n' "$HOST" > "$BACKUP_DIR/host.txt"
if [[ $MODE == deploy ]]; then cp -- "$APK" "$BACKUP_DIR/custom.apk"; sha256sum "$BACKUP_DIR/custom.apk" > "$BACKUP_DIR/SHA256SUMS"; fi
BACKUP_PATHS=$(remote 'set -eu; for p in /etc/config/nlbwmon /etc/nlbwmon /var/lib/nlbwmon /usr/share/nlbwmon; do if [ -e "$p" ]; then printf "%s " "${p#/}"; fi; done') || fail 'Cannot inspect backup paths'
if [[ -n $BACKUP_PATHS ]]; then
  remote "tar -czf - -C / $BACKUP_PATHS" > "$BACKUP_DIR/router-data.tar.gz" || fail "Backup failed. No install performed. Directory: $BACKUP_DIR"
  tar -tzf "$BACKUP_DIR/router-data.tar.gz" >/dev/null || fail 'Backup archive corrupt. No install performed.'
elif [[ $INSTALL_STATE == absent ]]; then
  printf 'No existing nlbwmon files to back up.\n' | tee "$BACKUP_DIR/no-router-data.txt"
else
  fail 'Installed package has no backup paths. No install performed.'
fi
remote 'if [ -f /etc/config/nlbwmon ]; then sha256sum /etc/config/nlbwmon; else echo absent; fi' > "$BACKUP_DIR/config-before.sha256" || fail 'Cannot fingerprint configuration'
printf '%s\n' "$INSTALL_STATE" > "$BACKUP_DIR/package-state-before.txt"
remote 'if apk info -e nlbwmon >/dev/null; then apk list --installed nlbwmon; fi' > "$BACKUP_DIR/installed-before.txt"
printf 'Backup saved locally: %s\n' "$BACKUP_DIR"

REMOTE_APK="/tmp/nlbwmon-deploy-$$.apk"
if [[ $MODE == deploy ]]; then
  scp "${SSH_OPTS[@]}" -O -q "$APK" "$HOST:$REMOTE_APK" || fail 'Upload failed; service unchanged'
  REMOTE_SHA=$(remote "sha256sum '$REMOTE_APK'" | awk '{print $1}')
  [[ $LOCAL_SHA == "$REMOTE_SHA" ]] || fail 'Transferred APK checksum mismatch; service unchanged'
else
  # Fetch repository candidate, then verify exact version and architecture before installing.
  STOCK_DIR="/tmp/nlbwmon-stock-$$"
  remote "set -eu; mkdir -p '$STOCK_DIR'; apk fetch --from repositories --output '$STOCK_DIR' nlbwmon" || fail 'Official package fetch failed. Service unchanged.'
  remote "set -eu; candidate='$STOCK_DIR/nlbwmon-$STOCK_VERSION.apk'; test -f \"\$candidate\"; meta=\$(apk adbdump \"\$candidate\"); printf '%s\\n' \"\$meta\" | grep -Fx '  name: nlbwmon' >/dev/null; printf '%s\\n' \"\$meta\" | grep -Fx '  version: $STOCK_VERSION' >/dev/null; printf '%s\\n' \"\$meta\" | grep -Fx '  arch: $RELEASE_ARCH' >/dev/null; cp \"\$candidate\" '$REMOTE_APK'; test -s '$REMOTE_APK'" || fail 'Official package identity check failed. Service unchanged.'
fi

printf '\nChecking package dependencies (simulation)...\n'
if ! remote "apk add --simulate --allow-untrusted --force-reinstall '$REMOTE_APK'"; then
  remote "rm -f '$REMOTE_APK'; rm -rf '/tmp/nlbwmon-stock-$'" || true
  fail 'Package simulation failed. Service unchanged; no install performed.'
fi

if ! remote "set -eu; if [ '$INSTALL_STATE' = installed ]; then /etc/init.d/nlbwmon stop; fi; if ! apk add --allow-untrusted --force-reinstall '$REMOTE_APK'; then if [ '$INSTALL_STATE' = installed ]; then /etc/init.d/nlbwmon start || true; fi; exit 1; fi; if [ '$INSTALL_STATE' = absent ]; then /etc/init.d/nlbwmon enable; fi; /etc/init.d/nlbwmon start; /etc/init.d/nlbwmon status; nlbw -c csv >/dev/null"; then
  printf '%s FAILED. Inspect device; no automatic rollback. Backup: %s\n' "$MODE" "$BACKUP_DIR" >&2
  exit 1
fi
remote 'sha256sum /etc/config/nlbwmon' > "$BACKUP_DIR/config-after.sha256" || fail 'Unable to verify configuration after install'
if grep -qx absent "$BACKUP_DIR/config-before.sha256"; then
  printf 'New configuration created. Review before enabling flow export.\n'
elif ! cmp -s "$BACKUP_DIR/config-before.sha256" "$BACKUP_DIR/config-after.sha256"; then
  printf 'WARNING: Configuration changed! Backup: %s\n' "$BACKUP_DIR" >&2
  exit 1
fi
remote "rm -f '$REMOTE_APK'; rm -rf '/tmp/nlbwmon-stock-$$'" || printf 'WARNING: temporary package may remain on device\n' >&2
if [[ $INSTALL_LUCI == 1 ]]; then
  printf '\nChecking optional LuCI transaction (simulation)...\n'
  LUCI_CHECK='set -eu
before=$(sha256sum /usr/sbin/nlbwmon)
plan=$(LC_ALL=C apk add --simulate luci-app-nlbwmon 2>&1) || { printf "%s\n" "$plan"; exit 1; }
printf "%s\n" "$plan"
# Only additive transactions are permitted; never replace the custom package.
printf "%s\n" "$plan" | awk '\''/^\\([0-9]+\\/[0-9]+\\)/ { if ($2 != "Installing" || $3 == "nlbwmon") bad=1; else if ($3 == "luci-app-nlbwmon") luci=1 } END { exit (bad || !luci) }'\'' || { echo "Unsafe or unexpected LuCI transaction" >&2; exit 1; }
apk add luci-app-nlbwmon
apk info -e luci-app-nlbwmon >/dev/null
[ "$before" = "$(sha256sum /usr/sbin/nlbwmon)" ]
/etc/init.d/nlbwmon status
nlbw -c csv >/dev/null
'
  if ! remote 'sh -s' <<< "$LUCI_CHECK"; then
    printf 'nlbwmon deployment succeeded before optional LuCI step; LuCI step failed. Inspect installed packages and service. Backup: %s\n' "$BACKUP_DIR" >&2
    exit 1
  fi
  printf 'LuCI installed; nlbwmon binary unchanged.\n'
fi
printf '\n%s OK. Backup: %s\n' "${MODE^^}" "$BACKUP_DIR"
