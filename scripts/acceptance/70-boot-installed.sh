#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/acceptance/70-boot-installed.sh [DISK_PATH]

Boot the installed acceptance VM without the ISO. Temporary qcow2, OVMF, and
QMP state defaults to tmp/<UTC-run-id>/vm; validation records remain under
validation/<UTC-run-id>/vm. Set MEOARCH_VM_HANDOFF=1 (or
MEOARCH_INSTALL_DIR) only when a bootable VM handoff must be retained.

Set MEOARCH_QEMU_SHARE to a directory below the configured output root to make
it available read-only at the guest's 9p tag `meo-candidates`. Set
MEOARCH_VM_AUDIO=1 to expose a discard-only virtual HDA output for audio UI
acceptance; it never reads or writes host audio.
EOF
}

case "${1:-}" in
  -h|--help)
    usage
    exit 0
    ;;
esac
[ "$#" -le 1 ] || { usage >&2; exit 2; }

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
projects_root="$(cd "${repo_root}/.." && pwd)"
default_outputs_root="${MEO_OUTPUT_ROOT:-${projects_root}/outputs}/meo-arch-os-workspace"
outputs_root="${MEOARCH_OUTPUT_ROOT:-${default_outputs_root}}"
if [ -n "${MEOARCH_RUN_DIR:-}" ]; then
  run_dir="${MEOARCH_RUN_DIR}"
  run_id="${MEOARCH_RUN_ID:-$(basename "${run_dir}")}"
else
  run_id="${MEOARCH_RUN_ID:-$(date -u +%Y-%m-%dT%H%M%SZ)-acceptance}"
  run_dir="${outputs_root}/validation/${run_id}"
fi
tmp_dir="${MEOARCH_TMP_DIR:-${outputs_root}/tmp/${run_id}}"
if [ -n "${MEOARCH_VM_DIR:-}" ]; then
  vm_dir="${MEOARCH_VM_DIR}"
elif [ -n "${MEOARCH_INSTALL_DIR:-}" ] || [ "${MEOARCH_VM_HANDOFF:-0}" = "1" ]; then
  vm_dir="${MEOARCH_INSTALL_DIR:-${outputs_root}/install/${run_id}}"
else
  vm_dir="${tmp_dir}/vm"
fi
evidence_dir="${run_dir}/vm"
if [ -n "${1:-}" ]; then
  disk_path="$1"
elif [ -f "${evidence_dir}/disk-path.txt" ]; then
  disk_path="$(<"${evidence_dir}/disk-path.txt")"
else
  disk_path="${vm_dir}/meoarch-test.qcow2"
fi
# Keep acceptance usable alongside the user's desktop. Explicit overrides are
# validated before creating firmware/socket state or launching QEMU.
vm_cpus="${MEOARCH_VM_CPUS:-2}"
vm_memory="${MEOARCH_VM_MEMORY_MIB:-4096}"
[[ "$vm_cpus" =~ ^[1-9][0-9]{0,1}$ ]] && ((vm_cpus <= 16)) || {
  echo "MEOARCH_VM_CPUS must be an integer between 1 and 16." >&2; exit 2;
}
[[ "$vm_memory" =~ ^[1-9][0-9]{2,4}$ ]] && ((vm_memory >= 1024 && vm_memory <= 32768)) || {
  echo "MEOARCH_VM_MEMORY_MIB must be an integer between 1024 and 32768." >&2; exit 2;
}
display_mode="${MEOARCH_QEMU_DISPLAY:-gtk}"
qemu_gl="${MEOARCH_QEMU_GL:-on}"
qemu_vga="${MEOARCH_QEMU_VGA:-auto}"
vm_width="${MEOARCH_VM_WIDTH:-1920}"
vm_height="${MEOARCH_VM_HEIGHT:-1080}"
vm_name="${MEOARCH_VM_NAME:-MeoArch Installed Acceptance}"
candidate_share="${MEOARCH_QEMU_SHARE:-}"
vm_audio="${MEOARCH_VM_AUDIO:-0}"
mkdir -p "${vm_dir}" "${evidence_dir}"
case "${qemu_gl}" in
  on|off) ;;
  *) echo "MEOARCH_QEMU_GL must be on or off." >&2; exit 2 ;;
esac
case "${qemu_vga}" in
  auto)
    if grep -qi microsoft /proc/version 2>/dev/null; then
      qemu_vga="std"
    else
      qemu_vga="virtio"
    fi
    ;;
  virtio|std) ;;
  *) echo "MEOARCH_QEMU_VGA must be auto, virtio, or std." >&2; exit 2 ;;
esac
case "${vm_audio}" in
  0|1) ;;
  *) echo "MEOARCH_VM_AUDIO must be 0 or 1." >&2; exit 2 ;;
esac
case "${vm_width}x${vm_height}" in
  *[!0-9x]*|x*|*x) echo "MEOARCH_VM_WIDTH and MEOARCH_VM_HEIGHT must be positive integers." >&2; exit 2 ;;
esac
[ "${vm_width}" -ge 960 ] && [ "${vm_height}" -ge 600 ] || {
  echo "The acceptance VM must be at least 960x600 so the installed desktop is not tested in a clipped layout." >&2
  exit 2
}

socket_dir="${MEOARCH_QEMU_SOCKET_DIR:-${tmp_dir}/q/installed}"
mkdir -p "${socket_dir}"
qmp_socket="${socket_dir}/q"
monitor_socket="${socket_dir}/m"
[ "${#qmp_socket}" -lt 104 ] && [ "${#monitor_socket}" -lt 104 ] || {
  echo "QMP socket path is too long; set MEOARCH_QEMU_SOCKET_DIR to a shorter temporary directory." >&2
  exit 2
}
printf '%s\n' "${qmp_socket}" >"${evidence_dir}/installed-qmp-path.txt"
printf '%s\n' "${monitor_socket}" >"${evidence_dir}/installed-monitor-path.txt"

[ -f "${disk_path}" ] || { echo "VM disk not found: ${disk_path}" >&2; exit 2; }
case "${disk_path}" in /dev/*) echo "Refusing host device." >&2; exit 2 ;; esac

ovmf_code="${MEOARCH_OVMF_CODE:-}"
if [ -z "${ovmf_code}" ]; then
  for candidate in /usr/share/edk2/x64/OVMF_CODE.4m.fd /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/edk2/x64/OVMF_CODE.fd /usr/share/OVMF/OVMF_CODE.fd; do
    if [ -r "${candidate}" ]; then
      ovmf_code="${candidate}"
      break
    fi
  done
  ovmf_code="${ovmf_code:-/usr/share/edk2/x64/OVMF_CODE.4m.fd}"
fi
ovmf_vars_template="${MEOARCH_OVMF_VARS:-}"
if [ -z "${ovmf_vars_template}" ]; then
  for candidate in /usr/share/edk2/x64/OVMF_VARS.4m.fd /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/edk2/x64/OVMF_VARS.fd /usr/share/OVMF/OVMF_VARS.fd; do
    if [ -r "${candidate}" ]; then
      ovmf_vars_template="${candidate}"
      break
    fi
  done
  ovmf_vars_template="${ovmf_vars_template:-/usr/share/edk2/x64/OVMF_VARS.4m.fd}"
fi
[ -f "${ovmf_code}" ] && [ -f "${ovmf_vars_template}" ] || {
  echo "OVMF firmware files are missing." >&2
  exit 2
}
ovmf_vars="${vm_dir}/OVMF_VARS.4m.fd"
if [ ! -e "${ovmf_vars}" ]; then
  cp "${ovmf_vars_template}" "${ovmf_vars}"
fi

accel_args=(-accel tcg,thread=multi)
if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
  accel_args=(-enable-kvm -cpu host)
fi

share_args=()
resolved_share="none"
if [ -n "${candidate_share}" ]; then
  [ -d "${candidate_share}" ] || {
    echo "MEOARCH_QEMU_SHARE must name an existing directory." >&2
    exit 2
  }
  resolved_share="$(realpath -e -- "${candidate_share}")"
  resolved_outputs_root="$(realpath -e -- "${outputs_root}")"
  case "${resolved_share}" in
    "${resolved_outputs_root}"/*) ;;
    *)
      echo "MEOARCH_QEMU_SHARE must remain below ${resolved_outputs_root}." >&2
      exit 2
      ;;
  esac
  share_args=(-virtfs "local,path=${resolved_share},mount_tag=meo-candidates,security_model=none,readonly=on,id=meo_candidates")
fi

audio_args=()
if [ "${vm_audio}" = "1" ]; then
  audio_args=(-audiodev driver=none,id=meo_audio -device ich9-intel-hda -device hda-duplex,audiodev=meo_audio)
fi

if [ "${qemu_vga}" = "std" ]; then
  if [ "${display_mode}" = "none" ]; then
    display_args=(-vga std -display none)
  else
    display_args=(-vga std -display "${display_mode}")
  fi
else
  display_args=(-device "virtio-vga-gl,xres=${vm_width},yres=${vm_height}" -display "${display_mode},gl=on")
  if [ "${qemu_gl}" = "off" ]; then
    display_args=(-device "virtio-vga,xres=${vm_width},yres=${vm_height}" -display "${display_mode}")
  fi
  if [ "${display_mode}" = "none" ]; then
    display_args=(-device "virtio-vga,xres=${vm_width},yres=${vm_height}" -display none)
  fi
fi

cat >"${evidence_dir}/installed-vm-config.txt" <<EOF
firmware=UEFI OVMF
cpus=${vm_cpus}
memory=${vm_memory} MiB
disk=${disk_path}
iso=none
network=user/NAT hostfwd tcp 127.0.0.1:2222 to guest 22
display=${display_mode}
gl=${qemu_gl}
resolution=${vm_width}x${vm_height}
candidate_share=${resolved_share}
audio=${vm_audio}
EOF

# Stable USB input IDs make QMP-driven login acceptance deterministic.
exec qemu-system-x86_64 \
  "${accel_args[@]}" \
  -machine q35 \
  -smp "${vm_cpus}" \
  -m "${vm_memory}" \
  -drive "if=pflash,format=raw,readonly=on,file=${ovmf_code}" \
  -drive "if=pflash,format=raw,file=${ovmf_vars}" \
  -drive "file=${disk_path},if=none,id=install_disk,format=qcow2,cache=writeback" \
  -device "nvme,drive=install_disk,serial=MEOARCH-ACC-0001" \
  "${display_args[@]}" \
  "${share_args[@]}" \
  "${audio_args[@]}" \
  -device virtio-net-pci,netdev=net0 \
  -netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 \
  -device qemu-xhci \
  -device usb-tablet,id=meo_tablet \
  -device usb-kbd,id=meo_keyboard \
  -qmp "unix:${qmp_socket},server=on,wait=off" \
  -monitor "unix:${monitor_socket},server=on,wait=off" \
  -serial "file:${evidence_dir}/installed-serial.log" \
  -boot menu=on,order=c \
  -name "${vm_name}"
