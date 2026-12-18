#!/usr/bin/env bash
set -euo pipefail

state_dir="${MEOARCH_INSTALLER_STATE_DIR:-/tmp/meoarch-installer}"
generated_dir="${state_dir}/generated"
log_dir="${state_dir}/logs"
log_file="${log_dir}/install.log"
events_file="${log_dir}/install-events.jsonl"
confirm_file="${state_dir}/summary_confirmed"
consumed_confirm_file="${state_dir}/.summary_confirmed_consumed"
install_lock="${state_dir}/.installation_started"
lock_acquired=false
destructive_started=false
confirmation_consumed=false
state_safe=false
events_ready=false
current_stage="preflight"

require_private_directory() {
  python3 - "$1" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
if path.is_symlink() or not path.is_dir():
    raise SystemExit("installer state directory is missing or symlinked")
info = path.stat()
if info.st_uid != os.geteuid() or info.st_mode & 0o077:
    raise SystemExit("installer state directory is not private")
PY
}

make_private_child_directory() {
  python3 - "$1" <<'PY'
import os
import stat
import sys
from pathlib import Path

path = Path(sys.argv[1])
if path.is_symlink():
    raise SystemExit("installer state child must not be a symlink")
path.mkdir(parents=True, exist_ok=True, mode=0o700)
info = path.stat()
if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid():
    raise SystemExit("installer state child has unsafe ownership")
os.chmod(path, 0o700)
PY
}

cleanup_network_handoff() {
  rm -f -- "${generated_dir}/network-handoff.nmconnection"
}

cleanup_secrets() {
  # Do not truncate first: truncating a malicious symlink would write outside
  # the state tree, whereas rm removes the link itself.
  rm -f -- "${generated_dir}/user_credentials.json"
  if [ -f /var/log/archinstall/user_credentials.json ] \
      && [ ! -L /var/log/archinstall/user_credentials.json ]; then
    rm -f -- /var/log/archinstall/user_credentials.json
  fi
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  # Tell the GUI exactly how far a failed attempt got. diskTouched=false is
  # emitted only while no disk-writing command has been started, so the GUI can
  # offer an in-place retry without guessing from stage names.
  if [ "${status}" -ne 0 ] && [ "${events_ready}" = true ] && [ ! -L "${events_file}" ]; then
    printf '{"event":"failed","stage":"%s","exitCode":%s,"diskTouched":%s}\n' \
      "${current_stage}" "${status}" "${destructive_started}" >>"${events_file}" 2>/dev/null || true
  fi
  if [ "${state_safe}" = true ]; then
    cleanup_secrets
    cleanup_network_handoff
  fi
  # Before archinstall begins it is safe to let the user regenerate and
  # reconfirm after fixing a transient preflight issue.  Once disk work starts,
  # keep the lock as an explicit no-automatic-retry barrier.
  if [ "${destructive_started}" = false ]; then
    [ "${confirmation_consumed}" = false ] || rm -f -- "${consumed_confirm_file}"
    [ "${lock_acquired}" = false ] || rmdir "${install_lock}" 2>/dev/null || true
  fi
  exit "${status}"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

require_private_directory "${state_dir}"
require_private_directory "${generated_dir}"
make_private_child_directory "${log_dir}"
state_safe=true

if [ -L "${log_file}" ] || [ -L "${events_file}" ]; then
  echo "Installer log path is unsafe." >&2
  exit 2
fi
umask 077
: >"${events_file}"
: >"${log_file}"
events_ready=true

log() {
  printf '%s\n' "$1" | tee -a "${log_file}"
}

progress() {
  local id="$1"
  local percent="$2"
  local message="$3"
  current_stage="${id}"
  printf '{"event":"stage","id":"%s","progress":%s,"message":"%s"}\n' \
    "${id}" "${percent}" "${message//\"/\\\"}" >>"${events_file}"
  printf '[%s%%] %s\n' "${percent}" "${message}" | tee -a "${log_file}"
}

prepare_selected_mounts() {
  local mount_plan
  if ! mount_plan="$(python3 - "${manifest_file}" <<'PY'
import json
import os
import re
import subprocess
import sys

manifest = json.load(open(sys.argv[1], encoding="utf-8"))
identity = manifest.get("handoff", {}).get("disk", {})
device = identity.get("devicePath")
mode = identity.get("mode")
if not isinstance(device, str) or not re.fullmatch(
    r"/dev/(?:vd[a-z]+|sd[a-z]+|xvd[a-z]+|nvme\d+n\d+|mmcblk\d+|pmem\d+)", device
):
    raise SystemExit("selected disk identity is invalid")

selected = set()
if mode == "partition":
    partitions = identity.get("partitions")
    if not isinstance(partitions, list) or len(partitions) != 2:
        raise SystemExit("selected partition identity is invalid")
    selected = {entry.get("path") for entry in partitions if isinstance(entry, dict)}
    if None in selected or len(selected) != 2:
        raise SystemExit("selected partition identity is invalid")

topology_result = subprocess.run(
    ["lsblk", "-J", "-p", "-o", "PATH,TYPE"],
    check=False, capture_output=True, text=True,
)
if topology_result.returncode != 0:
    raise SystemExit("could not inspect selected storage topology")
try:
    topology = json.loads(topology_result.stdout or "{}").get("blockdevices", [])
except json.JSONDecodeError:
    raise SystemExit("selected storage topology was invalid")

active_paths = set()
mapped_records = []
found_device = False

def collect(entry, under_selected=False, depth=0):
    global found_device
    if not isinstance(entry, dict):
        return
    path = entry.get("path")
    kind = entry.get("type")
    under_selected = under_selected or path == device
    if under_selected and isinstance(path, str):
        found_device = found_device or path == device
        active_paths.add(path)
        active_paths.add(os.path.realpath(path))
        if path != device and kind not in {"disk", "part"}:
            mapped_records.append((depth, str(kind or ""), path))
    for child in entry.get("children") or []:
        collect(child, under_selected, depth + 1)

for root in topology if isinstance(topology, list) else []:
    collect(root)
if not found_device:
    raise SystemExit("selected disk disappeared while preparing storage")

partition_suffix = (r"(?:p[0-9]+)?"
                    if re.fullmatch(r"/dev/(?:nvme\d+n\d+|mmcblk\d+|pmem\d+)", device)
                    else r"(?:[0-9]+)?")
device_re = re.compile(re.escape(device) + partition_suffix + r"(?:\[.*\])?$")
protected = ("/", "/boot", "/usr", "/etc", "/var", "/home", "/opt", "/run", "/proc", "/sys", "/dev", "/tmp")

def selected_source(source):
    # Archinstall needs the whole modified disk quiescent even in existing-
    # partition mode. Include active mapper/LVM/RAID descendants in addition
    # to ordinary kernel partition paths.
    base_source = source.split("[", 1)[0]
    resolved_source = os.path.realpath(base_source) if base_source.startswith("/dev/") else base_source
    return (base_source in active_paths or resolved_source in active_paths
            or bool(device_re.fullmatch(base_source)))

result = subprocess.run(
    ["findmnt", "-J", "-o", "TARGET,SOURCE"],
    check=False, capture_output=True, text=True,
)
if result.returncode != 0:
    raise SystemExit("could not inspect mounted filesystems")
payload = json.loads(result.stdout or "{}")
filesystems = payload.get("filesystems", [])

targets = []
for entry in filesystems if isinstance(filesystems, list) else []:
    if not isinstance(entry, dict):
        continue
    target = entry.get("target")
    source = entry.get("source")
    if not isinstance(target, str) or not isinstance(source, str) or not selected_source(source):
        continue
    if target in protected or target.startswith("/run/archiso"):
        raise SystemExit(f"selected target backs protected Live mount {target}")
    targets.append(target)

swap_sources = []
try:
    swap_lines = open("/proc/swaps", encoding="utf-8").read().splitlines()[1:]
except OSError:
    swap_lines = []
for line in swap_lines:
    fields = line.split()
    if not fields:
        continue
    source = fields[0]
    matches = selected_source(source)
    if not matches and source.startswith("/"):
        backing = subprocess.run(
            ["findmnt", "-rn", "-o", "SOURCE", "-T", source],
            check=False, capture_output=True, text=True,
        ).stdout.strip()
        matches = bool(backing) and selected_source(backing.split("[", 1)[0])
    if matches:
        swap_sources.append(source)

for source in sorted(set(swap_sources)):
    print("SWAP\t" + source)
for target in sorted(set(targets), key=lambda value: (value.count("/"), len(value)), reverse=True):
    print("MOUNT\t" + target)
for depth, kind, path in sorted(mapped_records, key=lambda item: item[0], reverse=True):
    print("MAP\t" + kind + "\t" + path)
PY
)"; then
    echo "Selected target has mounted filesystems that cannot be prepared safely." | tee -a "${log_file}" >&2
    return 1
  fi

  [ -z "${mount_plan}" ] && return 0

  resolve_dm_name() {
    local path="$1"
    local name
    command -v dmsetup >/dev/null 2>&1 || return 1
    [ -b "${path}" ] || return 1
    name="$(dmsetup info -c --noheadings -o name "${path}" 2>>"${log_file}" | tr -d '[:space:]')"
    [ -n "${name}" ] || return 1
    printf '%s\n' "${name}"
  }

  mapping_changed=false
  while IFS="$(printf '\t')" read -r action first second; do
    case "${action}" in
      SWAP)
        [ -n "${first}" ] || return 1
        log "Disabling selected target swap: ${first}"
        if ! swapoff -- "${first}" >>"${log_file}" 2>&1; then
          echo "Could not disable selected target swap: ${first}" | tee -a "${log_file}" >&2
          return 1
        fi
        ;;
      MOUNT)
        [ -n "${first}" ] || return 1
        log "Unmounting selected target filesystem: ${first}"
        if ! umount -- "${first}" >>"${log_file}" 2>&1; then
          echo "Could not unmount selected target filesystem: ${first}" | tee -a "${log_file}" >&2
          return 1
        fi
        ;;
      MAP)
        [ -n "${first}" ] && [ -n "${second}" ] || return 1
        log "Deactivating selected target mapping: ${second} (${first})"
        case "${first}" in
          crypt)
            command -v cryptsetup >/dev/null 2>&1 || {
              echo "cryptsetup is required to release ${second}." | tee -a "${log_file}" >&2
              return 1
            }
            map_name="$(resolve_dm_name "${second}")" || {
              echo "Could not resolve encrypted mapping name for ${second}." | tee -a "${log_file}" >&2
              return 1
            }
            cryptsetup close "${map_name}" >>"${log_file}" 2>&1 || return 1
            mapping_changed=true
            ;;
          lvm)
            command -v lvchange >/dev/null 2>&1 || {
              echo "lvchange is required to release ${second}." | tee -a "${log_file}" >&2
              return 1
            }
            map_name="$(resolve_dm_name "${second}")" || {
              echo "Could not resolve LVM mapping name for ${second}." | tee -a "${log_file}" >&2
              return 1
            }
            lvchange -an "/dev/mapper/${map_name}" >>"${log_file}" 2>&1 || return 1
            mapping_changed=true
            ;;
          raid*|md)
            command -v mdadm >/dev/null 2>&1 || {
              echo "mdadm is required to release ${second}." | tee -a "${log_file}" >&2
              return 1
            }
            mdadm --stop "${second}" >>"${log_file}" 2>&1 || return 1
            mapping_changed=true
            ;;
          *)
            map_name="$(resolve_dm_name "${second}")" || {
              echo "Unsupported active storage mapping ${second} (${first}); cannot resolve it safely." | tee -a "${log_file}" >&2
              return 1
            }
            dmsetup remove "${map_name}" >>"${log_file}" 2>&1 || return 1
            mapping_changed=true
            ;;
        esac
        ;;
      *)
        echo "Invalid selected-target preparation action." | tee -a "${log_file}" >&2
        return 1
        ;;
    esac
  done <<<"${mount_plan}"

  if [ "${mapping_changed}" = true ] && command -v udevadm >/dev/null 2>&1; then
    log "Waiting for released storage mappings to settle"
    if ! udevadm settle --timeout=10 >>"${log_file}" 2>&1; then
      log "udev settle timed out; strict storage verification will decide whether the target is ready"
    fi
  fi
}

if [ ! -f "${confirm_file}" ] || [ -L "${confirm_file}" ]; then
  echo "Summary has not been confirmed; refusing to call archinstall." | tee -a "${log_file}" >&2
  exit 3
fi

config_file="${generated_dir}/user_configuration.json"
creds_file="${generated_dir}/user_credentials.json"

if [ ! -f "${config_file}" ] || [ -L "${config_file}" ] \
    || [ ! -f "${creds_file}" ] || [ -L "${creds_file}" ]; then
  echo "Generated archinstall config files are missing." | tee -a "${log_file}" >&2
  exit 4
fi

manifest_file="${state_dir}/config_manifest.json"
if [ ! -f "${manifest_file}" ] || [ -L "${manifest_file}" ] \
    || ! python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1], encoding="utf-8")).get("realInstallReady") else 1)' "${manifest_file}"; then
  echo "Generated configuration is preview-only; refusing real installation." | tee -a "${log_file}" >&2
  exit 5
fi

preflight_file="${state_dir}/preflight_status.json"
if [ ! -f "${preflight_file}" ] || [ -L "${preflight_file}" ] || ! python3 - "${preflight_file}" "${manifest_file}" <<'PY'
import hashlib
import json
import sys
from pathlib import Path

status_path, manifest_path = map(Path, sys.argv[1:])
if status_path.is_symlink() or manifest_path.is_symlink():
    raise SystemExit(1)
status = json.loads(status_path.read_text(encoding="utf-8"))
digest = hashlib.sha256(manifest_path.read_bytes()).hexdigest()
if status.get("state") != "complete" or status.get("manifestSha256") != digest:
    raise SystemExit(1)
PY
then
  echo "Archinstall preflight is stale or has not completed successfully; refusing real installation." | tee -a "${log_file}" >&2
  exit 6
fi

installer_root="${MEOARCH_INSTALLER_ROOT:-/opt/meoarch-installer}"
install_plan="${generated_dir}/install-plan.json"
[ -f "${install_plan}" ] || { echo "Generated Meo install plan is missing." | tee -a "${log_file}" >&2; exit 8; }
if ! command -v archinstall >/dev/null 2>&1; then
  echo "archinstall is not available." | tee -a "${log_file}" >&2
  exit 127
fi
if ! command -v timeout >/dev/null 2>&1; then
  echo "timeout is not available; refusing unbounded installation preflight." | tee -a "${log_file}" >&2
  exit 127
fi

resolve_target_root() {
  python3 - "$1" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
if path == Path("/") or path.is_symlink():
    raise SystemExit("target root is unsafe")
try:
    resolved = path.resolve(strict=True)
except OSError as error:
    raise SystemExit(error)
if resolved == Path("/"):
    raise SystemExit("target root is unsafe")
print(resolved)
PY
}

target_root="$(resolve_target_root "${MEOARCH_TARGET_ROOT:-/mnt}")" || {
  echo "Refusing unsafe target root." | tee -a "${log_file}" >&2
  exit 7
}

# First verify the exact generated files and disk identity without changing
# mount state. Network/package failure must never unmount a user's filesystem.
if ! python3 "${installer_root}/backend/generate-config.py" --state-dir "${state_dir}" --verify-handoff-for-preparation; then
  echo "Generated installation handoff changed or the selected disk is no longer safe." | tee -a "${log_file}" >&2
  exit 6
fi

if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1 \
    && systemctl cat pacman-init.service >/dev/null 2>&1; then
  progress "initializing_keyring" 2 "Waiting for Live package keyring initialization"
  systemctl start pacman-init.service >>"${log_file}" 2>&1 || true
fi

arch_package_preflight="${installer_root}/backend/preflight-arch-packages.sh"
if [ ! -f "${arch_package_preflight}" ] || [ -L "${arch_package_preflight}" ]; then
  echo "Arch package preflight helper is missing or unsafe." | tee -a "${log_file}" >&2
  exit 127
fi
progress "preflighting_arch_packages" 3 "Rechecking Arch mirrors and required packages"
set +e
timeout --signal=TERM --kill-after=10s 180s \
  bash "${arch_package_preflight}" "${config_file}" "${state_dir}" 2>&1 | tee -a "${log_file}"
arch_preflight_rc=${PIPESTATUS[0]}
set -e
case "${arch_preflight_rc}" in
  0) ;;
  124|137)
    echo "Arch package preflight timed out before disk preparation. Check the connection and retry." | tee -a "${log_file}" >&2
    exit 14
    ;;
  *)
    echo "Arch package preflight failed before disk preparation." | tee -a "${log_file}" >&2
    exit 14
    ;;
esac

progress "preflighting_meo_repository" 5 "Verifying signed Meo repository metadata and selected packages"
set +e
timeout --signal=TERM --kill-after=10s 240s \
  "${installer_root}/backend/preflight-meo-repository.sh" \
  "${install_plan}" "${installer_root}/bootstrap" 2>&1 | tee -a "${log_file}"
meo_preflight_rc=${PIPESTATUS[0]}
set -e
case "${meo_preflight_rc}" in
  0) ;;
  124|137)
    echo "Meo repository preflight timed out before disk preparation. Check the connection and retry." | tee -a "${log_file}" >&2
    exit 15
    ;;
  *)
    echo "Meo repository preflight failed before disk preparation." | tee -a "${log_file}" >&2
    exit 15
    ;;
esac

# The repository request can take long enough for removable media or partition
# state to change. Recheck identity before touching mounts, prepare the exact
# confirmed target, then require the strict unmounted handoff immediately
# before the only command that is allowed to write a disk.
if ! python3 "${installer_root}/backend/generate-config.py" --state-dir "${state_dir}" --verify-handoff-for-preparation; then
  echo "Selected disk or installation handoff changed before disk preparation." | tee -a "${log_file}" >&2
  exit 6
fi
if ! prepare_selected_mounts; then
  exit 6
fi
if ! python3 "${installer_root}/backend/generate-config.py" --state-dir "${state_dir}" --verify-handoff; then
  echo "Selected disk or installation handoff changed before disk preparation." | tee -a "${log_file}" >&2
  exit 6
fi
# Retain the identity verified above instead of rereading a mutable state file
# after archinstall has started.  It is used only to bind /mnt back to the
# disk that was confirmed before the destructive command.
confirmed_device="$(python3 - "${manifest_file}" <<'PY'
import json
import re
import sys

manifest = json.load(open(sys.argv[1], encoding="utf-8"))
device = manifest.get("handoff", {}).get("disk", {}).get("devicePath")
if not isinstance(device, str) or not re.fullmatch(r"/dev/(?:vd[a-z]+|sd[a-z]+|xvd[a-z]+|nvme\d+n\d+|mmcblk\d+|pmem\d+)", device):
    raise SystemExit("confirmed disk identity is missing")
print(device)
PY
)" || { echo "Confirmed disk identity is missing." | tee -a "${log_file}" >&2; exit 7; }
if ! mkdir -m700 "${install_lock}" 2>/dev/null; then
  echo "An installation has already started for this live session; refusing automatic retry." | tee -a "${log_file}" >&2
  exit 13
fi
lock_acquired=true
if ! mv -f "${confirm_file}" "${consumed_confirm_file}"; then
  echo "Summary confirmation could not be consumed safely." | tee -a "${log_file}" >&2
  exit 3
fi
confirmation_consumed=true
ensure_resilient_pacman_conf() {
  local conf="$1"
  [ -f "${conf}" ] && [ ! -L "${conf}" ] || return 0
  if ! grep -q '^DisableDownloadTimeout$' "${conf}"; then
    sed -i '/^\[options\]$/a DisableDownloadTimeout' "${conf}"
  fi
  if grep -q '^#ParallelDownloads' "${conf}"; then
    sed -i 's/^#ParallelDownloads.*/ParallelDownloads = 5/' "${conf}"
  elif ! grep -q '^ParallelDownloads' "${conf}"; then
    sed -i '/^\[options\]$/a ParallelDownloads = 5' "${conf}"
  fi
}

# Archinstall partitions and installs the base system in one long command, so
# report it as one stage instead of two back-to-back events.
ensure_resilient_pacman_conf /etc/pacman.conf
progress "installing_base" 10 "Partitioning the selected disk and installing the base system"
destructive_started=true
archinstall --silent --config "${config_file}" --creds "${creds_file}" 2>&1 | tee -a "${log_file}"

if [ -L "${target_root}" ] || [ "$(resolve_target_root "${target_root}")" != "${target_root}" ] \
  || [ -L "${target_root}/etc" ] || [ -L "${target_root}/usr" ] || [ -L "${target_root}/boot" ] \
  || [ ! -d "${target_root}/etc" ] || [ ! -d "${target_root}/usr" ] || [ ! -d "${target_root}/boot" ] \
  || [ ! -s "${target_root}/etc/fstab" ] \
  || [ ! -s "${target_root}/boot/grub/grub.cfg" ]; then
  echo "Archinstall did not produce a complete bootable target." | tee -a "${log_file}" >&2
  exit 7
fi
target_source="$(findmnt -rn -o SOURCE -T "${target_root}" 2>/dev/null || true)"
case "${target_source}" in
  "${confirmed_device}"|"${confirmed_device}"[0-9]*|"${confirmed_device}"p[0-9]*|"${confirmed_device}"\[* ) ;;
  *)
    echo "Installed target is not mounted from the confirmed disk." | tee -a "${log_file}" >&2
    exit 7
    ;;
esac
progress "configuring_meo_repository" 70 "Configuring the selected signed Meo repository"
"${installer_root}/backend/configure-meo-repository.sh" \
  "${target_root}" "${generated_dir}" "${installer_root}/bootstrap" 2>&1 | tee -a "${log_file}"
ensure_resilient_pacman_conf "${target_root}/etc/pacman.conf"
mapfile -t meo_packages < <(python3 - "${install_plan}" <<'PY'
import json,sys
payload=json.load(open(sys.argv[1], encoding='utf-8'))
for package in payload['package']['packages']:
    print(package)
PY
)
[ "${#meo_packages[@]}" -gt 0 ] || { echo "Resolved Meo package set is empty." | tee -a "${log_file}" >&2; exit 9; }
progress "installing_meo_packages" 82 "Installing selected MeoArch packages"
# The disk already holds a base system here, so a transient mirror or network
# failure must not end the whole installation. pacman transactions are atomic
# and --needed makes a repeat safe; retry a bounded number of times.
meo_install_ok=false
for attempt in 1 2 3; do
  set +e
  arch-chroot "${target_root}" pacman -Syu --needed --noconfirm "${meo_packages[@]}" 2>&1 | tee -a "${log_file}"
  meo_install_rc=${PIPESTATUS[0]}
  set -e
  if [ "${meo_install_rc}" -eq 0 ]; then
    meo_install_ok=true
    break
  fi
  if [ "${attempt}" -lt 3 ]; then
    progress "installing_meo_packages" 82 "Package download failed; retrying (${attempt}/2)"
    sleep $((attempt * 10))
  fi
done
if [ "${meo_install_ok}" != true ]; then
  echo "Installing the selected MeoArch packages failed after 3 attempts. Check the network connection." | tee -a "${log_file}" >&2
  exit 10
fi
for package in "${meo_packages[@]}"; do
  arch-chroot "${target_root}" pacman -Q "${package}" >/dev/null || {
    echo "Selected Meo package was not installed: ${package}" | tee -a "${log_file}" >&2
    exit 10
  }
done
if printf '%s\n' "${meo_packages[@]}" | grep -qx 'meo-plasma-login-manager'; then
  for login_path in /usr/bin/plasmalogin /usr/lib/systemd/system/plasmalogin.service; do
    [ -e "${target_root}${login_path}" ] || {
      echo "Meo login manager is missing ${login_path}." | tee -a "${log_file}" >&2
      exit 12
    }
    login_owner="$(arch-chroot "${target_root}" env LC_ALL=C pacman -Qo "${login_path}" 2>&1)" || {
      echo "Meo login manager payload has no package owner: ${login_path}" | tee -a "${log_file}" >&2
      exit 12
    }
    case "${login_owner}" in
      "${login_path} is owned by meo-plasma-login-manager "*) ;;
      *)
        echo "Login manager payload is not owned by meo-plasma-login-manager: ${login_path}" | tee -a "${log_file}" >&2
        exit 12
        ;;
    esac
  done
  # A named pacman query also matches virtual providers. The Meo fork provides
  # plasma-login-manager, so compare the actual installed names instead.
  installed_package_names="$(arch-chroot "${target_root}" pacman -Qq)" || {
    echo "Could not enumerate installed packages to verify login manager isolation." | tee -a "${log_file}" >&2
    exit 12
  }
  if grep -Fxq 'plasma-login-manager' <<<"${installed_package_names}"; then
    echo "The upstream plasma-login-manager package is installed alongside the Meo fork." | tee -a "${log_file}" >&2
    exit 12
  fi
  login_check="$(arch-chroot "${target_root}" env LC_ALL=C pacman -Qkk meo-plasma-login-manager)" || {
    echo "Meo login manager package integrity check failed." | tee -a "${log_file}" >&2
    exit 12
  }
  grep -F '0 altered files' <<<"${login_check}" >/dev/null || {
    echo "Meo login manager package integrity check found altered files." | tee -a "${log_file}" >&2
    exit 12
  }
fi

mapfile -t application_packages < <(python3 - "${install_plan}" <<'PY'
import json,sys
payload=json.load(open(sys.argv[1], encoding='utf-8'))
for package in payload.get('applications', {}).get('nativePackages', []):
    print(package)
PY
)
for package in "${application_packages[@]}"; do
  arch-chroot "${target_root}" pacman -Q "${package}" >/dev/null || {
    echo "Selected application package was not installed: ${package}" | tee -a "${log_file}" >&2
    exit 11
  }
done
progress "applying_meo" 89 "Applying target settings"
"${installer_root}/backend/apply-target-customizations.sh" \
  "${target_root}" "${generated_dir}" 2>&1 | tee -a "${log_file}"
progress "final_validation" 94 "Validating the installed target"
arch-chroot "${target_root}" systemd-tmpfiles --create --remove 2>&1 | tee -a "${log_file}"
python3 "${installer_root}/backend/verify-target.py" "${target_root}" 2>&1 | tee -a "${log_file}"
if printf '%s\n' "${meo_packages[@]}" | grep -qx 'meo-settings'; then
  studio_path=/usr/bin/meo-app-icon-studio
  [ -x "${target_root}${studio_path}" ] || {
    echo "Meo Settings requires the package-owned Icon Studio executable." | tee -a "${log_file}" >&2
    exit 12
  }
  studio_owner="$(arch-chroot "${target_root}" env LC_ALL=C pacman -Qo "${studio_path}" 2>&1)" || {
    echo "Icon Studio executable has no package owner." | tee -a "${log_file}" >&2
    exit 12
  }
  case "${studio_owner}" in
    "${studio_path} is owned by meo-icon-studio "*) ;;
    *)
      echo "Icon Studio executable is not owned by meo-icon-studio." | tee -a "${log_file}" >&2
      exit 12
      ;;
  esac
  studio_check="$(arch-chroot "${target_root}" env LC_ALL=C pacman -Qkk meo-icon-studio)" || {
    echo "Icon Studio package integrity check failed." | tee -a "${log_file}" >&2
    exit 12
  }
  grep -F '0 altered files' <<<"${studio_check}" >/dev/null || {
    echo "Icon Studio package integrity check found altered files." | tee -a "${log_file}" >&2
    exit 12
  }
fi
if printf '%s\n' "${meo_packages[@]}" | grep -qx 'omnistore-bin'; then
  for command_path in usr/bin/omnistore usr/bin/omnistore-cli usr/bin/omnistore-apps-export usr/bin/meo-update; do
    [ -x "${target_root}/${command_path}" ] || {
      echo "OmniStore integration is missing ${command_path}." | tee -a "${log_file}" >&2
      exit 12
    }
  done
  for integration_path in \
    usr/lib/omnistore/meo-repository-helper.py \
    usr/lib/systemd/user/omnistore-update.service \
    usr/lib/systemd/user/omnistore-update.timer; do
    [ -e "${target_root}/${integration_path}" ] || {
      echo "Unified update integration is missing ${integration_path}." | tee -a "${log_file}" >&2
      exit 12
    }
  done
fi
progress "complete" 100 "Installation complete"
