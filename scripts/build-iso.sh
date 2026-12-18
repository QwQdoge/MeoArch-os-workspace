#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/meo-cli-ui.sh
source "${repo_root}/scripts/lib/meo-cli-ui.sh"
projects_root="$(cd "${repo_root}/.." && pwd)"
cd "${repo_root}"
meoui_default="${projects_root}/MeoUI"
[ -d "${meoui_default}" ] || meoui_default="${projects_root}/meo-ui"
meoui_source="${MEOUI_SOURCE_DIR:-${meoui_default}}"
if [ ! -f "${meoui_source}/CMakeLists.txt" ] && [ -f "${projects_root}/MeoUI/CMakeLists.txt" ]; then
  meoui_source="${projects_root}/MeoUI"
fi
# Persistent releases and validation evidence are centralized by project.
# ArchISO staging and working state also stay under the project outputs tree.
default_outputs_root="${MEO_OUTPUT_ROOT:-${projects_root}/outputs}/meo-arch-os-workspace"
outputs_root="${MEOARCH_OUTPUT_ROOT:-${default_outputs_root}}"
source_profile="${repo_root}/meoarch-os"
build_root="${outputs_root}/tmp/archiso-staging"
out_dir="${outputs_root}/packages/iso"
clean=0
acceptance_mode=0
output_explicit=0

usage() {
  cat <<'EOF'
Usage: scripts/build-iso.sh [--clean] [--acceptance] [--output DIRECTORY]

Build the MeoArch ISO using a staged ArchISO profile. --clean removes only
reproducible ArchISO staging files under outputs; it never deletes existing ISOs.

--acceptance is required before an acceptance SSH key may be injected. Such
builds use the isolated packages/iso/acceptance/ output namespace.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --clean)
      clean=1
      shift
      ;;
    --output)
      [ "$#" -ge 2 ] || { echo "--output requires a directory" >&2; exit 2; }
      out_dir="$2"
      output_explicit=1
      shift 2
      ;;
    --acceptance)
      acceptance_mode=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "${out_dir}" in
  /*) ;;
  *) out_dir="${repo_root}/${out_dir}" ;;
esac

# Acceptance instrumentation deliberately creates a remotely reachable Live
# account and a diagnostic shell.  An inherited test-harness environment must
# never be enough to put either artifact in a normal/release ISO.
if [ -n "${MEOARCH_ACCEPTANCE_SSH_PUBLIC_KEY:-}" ] && [ "${acceptance_mode}" -ne 1 ]; then
  echo "Refusing acceptance SSH instrumentation without --acceptance." >&2
  exit 2
fi

command -v flock >/dev/null 2>&1 || {
  echo "Missing required tool: flock" >&2
  exit 127
}
mkdir -p "${outputs_root}/tmp"
iso_lock_path="${outputs_root}/tmp/.meoarch-iso-build.lock"
exec {iso_lock_fd}>"${iso_lock_path}"
if ! flock -n "${iso_lock_fd}"; then
  echo "Another MeoArch ISO build owns ${iso_lock_path}; refusing concurrent staging/work mutation." >&2
  exit 75
fi
printf 'pid=%s\nstarted_utc=%s\n' "$$" "$(date -u +%FT%TZ)" 1>&"${iso_lock_fd}"

for tool in cmake ninja pkg-config mkarchiso realpath sha256sum stat tee gpg tar; do
  command -v "${tool}" >/dev/null 2>&1 || {
    echo "Missing required tool: ${tool}" >&2
    exit 127
  }
done

for required in \
  "${source_profile}/profiledef.sh" \
  "${source_profile}/packages.x86_64" \
  "${repo_root}/installer/CMakeLists.txt" \
  "${meoui_source}/CMakeLists.txt"; do
  [ -f "${required}" ] || {
    echo "Required project file is missing: ${required}" >&2
    exit 3
  }
done

# The profile itself must be a version-controlled baseline.  Runtime payloads
# are injected later by sync-installer-to-airootfs.sh and recorded by the
# provenance gate; ignored leftovers in airootfs must never become ISO input.
if git status --porcelain --untracked-files=all -- "${source_profile}" | grep -q .; then
  echo "The ArchISO profile has uncommitted files. Refuse an ambiguous candidate; stage or resolve them first." >&2
  exit 7
fi
if git status --porcelain --untracked-files=all -- "${repo_root}/installer/bootstrap" | grep -q .; then
  echo "The ISO public keyring bootstrap has uncommitted files. Refuse an ambiguous trust root." >&2
  exit 7
fi

case "${build_root}" in
  "${outputs_root}/tmp/"*) ;;
  *) echo "Refusing unsafe build root: ${build_root}" >&2; exit 4 ;;
esac

run_id="$(date -u +%Y-%m-%dT%H%M%SZ)-iso-build"
out_dir="$(realpath -m -- "${out_dir}")"
acceptance_output_root="$(realpath -m -- "${outputs_root}/packages/iso/acceptance")"
if [ "${acceptance_mode}" -eq 1 ]; then
  if [ "${output_explicit}" -eq 1 ]; then
    case "${out_dir}" in
      "${acceptance_output_root}"/*) ;;
      *)
        echo "Acceptance ISO output must be isolated under ${acceptance_output_root}." >&2
        exit 2
        ;;
    esac
  else
    out_dir="${acceptance_output_root}/${run_id}"
  fi
fi
work_dir="${MEOARCH_ARCHISO_WORK_DIR:-${outputs_root}/tmp/${run_id}/archiso-work}"
staging_root="${build_root}/${run_id}"
baseline_profile="${staging_root}/baseline-profile"
staged_profile="${staging_root}/profile"
project_build_root="${MEOARCH_PROJECT_BUILD_ROOT:-${outputs_root}/tmp/${run_id}/project-build}"
log_dir="${outputs_root}/validation/${run_id}/logs"
mkdir -p "${log_dir}" "${build_root}" "${work_dir}" "${out_dir}"
log_file="${log_dir}/build-iso.log"
exec > >(tee -a "${log_file}") 2>&1

echo "MeoArch ISO build"
echo "Git commit: $(git -C "${repo_root}" rev-parse HEAD)"
echo "Profile: ${source_profile}"
echo "Output directory: ${out_dir}"
echo "Acceptance mode: ${acceptance_mode}"
echo "Log: ${log_file}"

if [ "${clean}" -eq 1 ] && [ -d "${build_root}" ]; then
  archived_build_dir="${outputs_root}/tmp/${run_id}/archiso-previous-build"
  mkdir -p "${archived_build_dir}"
  echo "Preserving prior generated ArchISO files at ${archived_build_dir}"
  find "${build_root}" -mindepth 1 -maxdepth 1 -exec mv -t "${archived_build_dir}" -- {} +
fi
mkdir -p "${baseline_profile}" "${staged_profile}"
git archive --format=tar HEAD meoarch-os | tar -x -C "${baseline_profile}" --strip-components=1
cp -a "${baseline_profile}/." "${staged_profile}/"
sed -i -e "s/iso_version=\".*\"/iso_version=\"$(date -u +%Y.%m.%d-%H%M%S)\"/g" "${staged_profile}/profiledef.sh"
squashfs_procs="${MEOARCH_SQUASHFS_PROCESSORS:-}"
if [ -z "${squashfs_procs}" ]; then
  host_cpus="$(nproc 2>/dev/null || echo 1)"
  squashfs_procs=$(( host_cpus > 4 ? 4 : host_cpus ))
fi
if [[ "${squashfs_procs}" =~ ^[1-9][0-9]*$ ]]; then
  sed -i -e "s/'-processors' '1'/'-processors' '${squashfs_procs}'/g" "${staged_profile}/profiledef.sh"
fi
"${repo_root}/scripts/stage-build-keyring.sh" \
  "${staged_profile}" "${repo_root}/installer/bootstrap" \
  "${log_dir}/build-keyring-provenance.tsv"

# Rootless pacstrap opens this keyring in the host build namespace. Keep its
# writable GnuPG home short enough for Unix sockets; never copy the host ring.
build_gpg_dir="$(mktemp -d /tmp/meo-archiso-build-gpg.XXXXXX)"
readonly build_gpg_dir
cleanup_build_gpg_dir() {
  gpgconf --homedir "${build_gpg_dir}" --kill gpg-agent >/dev/null 2>&1 || true
  find "${build_gpg_dir}" -mindepth 1 -delete 2>/dev/null || true
  rmdir "${build_gpg_dir}" 2>/dev/null || true
}
trap cleanup_build_gpg_dir EXIT
for public_file in pubring.gpg trustdb.gpg gpg.conf; do
  install -m 600 "${staged_profile}/airootfs/etc/pacman.d/gnupg/${public_file}" \
    "${build_gpg_dir}/${public_file}"
done
sed -i "/^\[options\]$/a GPGDir = ${build_gpg_dir}" "${staged_profile}/pacman.conf"
if [ "${acceptance_mode}" -eq 1 ]; then
  # Acceptance ISO validation runs against a local preview package set whose
  # signatures are not guaranteed to be present in the ephemeral build
  # keyring. Disable verification only for this isolated preview build; the
  # default/release profile keeps its normal trust policy.
  sed -Ei 's/^SigLevel[[:space:]]*=.*/SigLevel = Never/' "${staged_profile}/pacman.conf"
  sed -Ei 's/^LocalFileSigLevel[[:space:]]*=.*/LocalFileSigLevel = Never/' "${staged_profile}/pacman.conf"
fi
export MEOARCH_STAGING_ACCEPTANCE="${acceptance_mode}"

if [ -n "${MEOARCH_ACCEPTANCE_SSH_PUBLIC_KEY:-}" ]; then
  [ -f "${MEOARCH_ACCEPTANCE_SSH_PUBLIC_KEY}" ] || {
    echo "Acceptance SSH public key not found: ${MEOARCH_ACCEPTANCE_SSH_PUBLIC_KEY}" >&2
    exit 6
  }
  # The ArchISO profile deliberately disallows root SSH.  Keep acceptance
  # access scoped to the locked-down live account and only when an explicit,
  # ephemeral public key was supplied by the test harness.
  install -d -m 700 "${staged_profile}/airootfs/home/live/.ssh"
  install -m 600 "${MEOARCH_ACCEPTANCE_SSH_PUBLIC_KEY}" \
    "${staged_profile}/airootfs/home/live/.ssh/authorized_keys"
  install -d "${staged_profile}/airootfs/etc/systemd/system/sysinit.target.wants" \
             "${staged_profile}/airootfs/etc/systemd/system/multi-user.target.wants"
  ln -sfn /usr/lib/systemd/system/debug-shell.service \
    "${staged_profile}/airootfs/etc/systemd/system/sysinit.target.wants/debug-shell.service"
  ln -sfn /usr/lib/systemd/system/sshd.service \
    "${staged_profile}/airootfs/etc/systemd/system/multi-user.target.wants/sshd.service"
  echo "Injected an ephemeral acceptance-only SSH public key and enabled acceptance SSH."
fi

MEOARCH_STAGING_ACCEPTANCE="${acceptance_mode}" \
MEOARCH_BUILD_ROOT="${project_build_root}" \
MEO_OUTPUT_ROOT="${MEO_OUTPUT_ROOT:-${projects_root}/outputs}" \
MEOARCH_AIROOTFS="${staged_profile}/airootfs" \
  "${repo_root}/scripts/sync-installer-to-airootfs.sh"
"${repo_root}/scripts/verify-staging-provenance.sh" \
  "${baseline_profile}" "${staged_profile}" "${log_dir}/staging-provenance.tsv"

# ArchISO copies custom airootfs files before pacstrap. This profile contains
# source-managed files that are also owned by installed packages, so let the
# package transaction complete first and apply the exact staged filesystem
# overlay from customize_airootfs.sh afterward. The source profile remains
# intact; only this generated candidate tree is deferred.
airootfs_root="${staged_profile}/airootfs"
if [ -e "${airootfs_root}/root/customize_airootfs.sh" ] \
  || [ -L "${airootfs_root}/root/customize_airootfs.sh" ]; then
  echo "Refusing to replace a source-provided customize_airootfs.sh." >&2
  exit 4
fi
airootfs_overlay_tar="${work_dir}/meoarch-airootfs-overlay.tar"
resolv_link="$(readlink "${airootfs_root}/etc/resolv.conf")"
[ -n "${resolv_link}" ] || {
  echo "The source profile must provide a resolv.conf symlink." >&2
  exit 4
}
account_seed_dir="${work_dir}/bootstrap-accounts"
install -d "${account_seed_dir}"
for account_file in passwd group shadow gshadow; do
  cp -a "${airootfs_root}/etc/${account_file}" "${account_seed_dir}/${account_file}"
done
mkinitcpio_seed="${work_dir}/archiso-mkinitcpio.conf"
cp -a "${airootfs_root}/etc/mkinitcpio.conf.d/archiso.conf" "${mkinitcpio_seed}"
pacman_hook_source="${airootfs_root}/etc/pacman.d/hooks"
pacman_hook_staging="${work_dir}/pacman-bootstrap-hooks"
install -d "${pacman_hook_staging}"
if [ -d "${pacman_hook_source}" ]; then
  find "${pacman_hook_source}" -maxdepth 1 -type f -name '*.hook' \
    -exec install -m 644 {} "${pacman_hook_staging}/" \;
fi
tar --numeric-owner --exclude='./etc/pacman.d/hooks/*.hook' \
  --exclude='./etc/resolv.conf' \
  --exclude='./etc/passwd' --exclude='./etc/group' \
  --exclude='./etc/shadow' --exclude='./etc/gshadow' \
  --exclude='./etc/mkinitcpio.conf.d/archiso.conf' \
  -C "${airootfs_root}" -cpf "${airootfs_overlay_tar}" .
find "${airootfs_root}" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
install -d "${airootfs_root}/root" "${airootfs_root}/etc"
ln -s "${resolv_link}" "${airootfs_root}/etc/resolv.conf"
cp -a "${account_seed_dir}/." "${airootfs_root}/etc/"
install -d "${airootfs_root}/etc/mkinitcpio.conf.d"
cp -a "${mkinitcpio_seed}" "${airootfs_root}/etc/mkinitcpio.conf.d/archiso.conf"
install -m 600 "${airootfs_overlay_tar}" \
  "${airootfs_root}/root/meoarch-airootfs-overlay.tar"
# mkarchiso applies file_permissions before pacstrap and before our deferred
# overlay is extracted. Keep the source map for the chroot customization step
# and prevent mkarchiso from resolving paths that do not exist yet.
install -m 600 "${staged_profile}/profiledef.sh" \
  "${airootfs_root}/root/meoarch-profiledef.sh"
printf '\nfile_permissions=()\n' >>"${staged_profile}/profiledef.sh"
if find "${pacman_hook_staging}" -maxdepth 1 -type f -name '*.hook' -print -quit | grep -q .; then
  install -d "${airootfs_root}/etc/pacman.d/hooks"
  install -m 644 "${pacman_hook_staging}/"*.hook \
    "${airootfs_root}/etc/pacman.d/hooks/"
fi
cat >"${airootfs_root}/root/customize_airootfs.sh" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
tar -C / -xpf /root/meoarch-airootfs-overlay.tar --no-same-owner
rm -f /root/meoarch-airootfs-overlay.tar
source /root/meoarch-profiledef.sh
for filename in "${!file_permissions[@]}"; do
  [[ "${filename}" == /* && "${filename}" != *'/../'* ]] || {
    echo "Invalid file_permissions path: ${filename}" >&2
    exit 1
  }
  [[ -e "${filename}" || -L "${filename}" ]] || continue
  IFS=: read -r owner group mode <<<"${file_permissions[${filename}]}"
  if [[ "${filename}" == */ ]]; then
    chown -fhR -- "${owner}:${group}" "${filename}"
    chmod -fR -- "${mode}" "${filename}"
  else
    chown -fh -- "${owner}:${group}" "${filename}"
    chmod -f -- "${mode}" "${filename}"
  fi
done
if [[ -f /home/live/.ssh/authorized_keys ]]; then
  chown -hR 1000:1000 /home/live/.ssh
  chmod 700 /home/live/.ssh
  chmod 600 /home/live/.ssh/authorized_keys
fi
rm -f /root/meoarch-profiledef.sh
EOF
chmod 755 "${airootfs_root}/root/customize_airootfs.sh"

meo_ui_init "MeoArch ISO Builder" "ArchISO live image pipeline" 3
meo_ui_step "Prepare profile, pacman config, and SquashFS staging"
if ! grep -q '^DisableDownloadTimeout$' "${staged_profile}/pacman.conf"; then
  sed -i '/^\[options\]$/a DisableDownloadTimeout' "${staged_profile}/pacman.conf"
fi
meo_ui_step_done
mapfile -t before_isos < <(find "${out_dir}" -maxdepth 1 -type f -name '*.iso' -print)
meo_ui_run "Build Live ISO with mkarchiso" mkarchiso -v -w "${work_dir}" -o "${out_dir}" "${staged_profile}"
meo_ui_step "Verify ISO output and SHA-256 checksum"
mapfile -t after_isos < <(find "${out_dir}" -maxdepth 1 -type f -name '*.iso' -print)

iso_path=""
for candidate in "${after_isos[@]}"; do
  found=0
  for old in "${before_isos[@]}"; do
    if [ "${candidate}" = "${old}" ]; then
      found=1
      break
    fi
  done
  if [ "${found}" -eq 0 ]; then
    iso_path="${candidate}"
    break
  fi
done

if [ -z "${iso_path}" ]; then
  iso_path="$(find "${out_dir}" -maxdepth 1 -type f -name '*.iso' -printf '%T@ %p\n' | sort -n | tail -n 1 | cut -d' ' -f2-)"
fi

if [ -z "${iso_path}" ]; then
  echo "mkarchiso returned successfully but no ISO was found in ${out_dir}." >&2
  exit 5
fi

iso_size="$(stat -c '%s' "${iso_path}")"
iso_sha256="$(sha256sum "${iso_path}" | awk '{print $1}')"
printf '%s  %s\n' "${iso_sha256}" "$(basename "${iso_path}")" >"${log_dir}/sha256.txt"
meo_ui_step_done "${iso_size} bytes"
meo_ui_artifact "Live ISO" "${iso_path}"
meo_ui_artifact "SHA-256" "${log_dir}/sha256.txt"
meo_ui_summary

echo "SUCCESS"
echo "ISO: ${iso_path}"
echo "Size: ${iso_size} bytes"
echo "SHA-256: ${iso_sha256}"
echo "Checksum file: ${log_dir}/sha256.txt"
