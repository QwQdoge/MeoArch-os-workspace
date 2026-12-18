#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/meo-cli-ui.sh
source "${repo_root}/scripts/lib/meo-cli-ui.sh"
build_root="${MEOARCH_BUILD_ROOT:-${repo_root}/build}"
build_root="$(realpath -m -- "${build_root}")"
outputs_tmp_root="$(realpath -m -- "${MEO_OUTPUT_ROOT:-${repo_root}/../outputs}/meo-arch-os-workspace/tmp")"
meoarch_tmp_root=""
if [ -n "${MEOARCH_OUTPUT_ROOT:-}" ]; then
  meoarch_tmp_root="$(realpath -m -- "${MEOARCH_OUTPUT_ROOT}/tmp")"
fi
case "${build_root}" in
  "${repo_root}/build"|"${repo_root}/build/"*|"${outputs_tmp_root}/"*) ;;
  *)
    if [ -z "${meoarch_tmp_root}" ] || [[ "${build_root}" != "${meoarch_tmp_root}/"* && "${build_root}" != "${meoarch_tmp_root}" ]]; then
      echo "Refusing unsafe installer build root: ${build_root}" >&2
      exit 2
    fi
    ;;
esac
build_dir="${build_root}/installer-host"
runtime_root="${build_root}/installer-runtime-root"

if [ -L "${runtime_root}" ]; then
  echo "Refusing recursive replacement of symlink: ${runtime_root}" >&2
  exit 2
fi

if ! command -v cmake >/dev/null 2>&1 \
  || ! command -v ninja >/dev/null 2>&1 \
  || ! command -v pkg-config >/dev/null 2>&1 \
  || ! pkg-config --exists Qt6Core Qt6Gui Qt6Qml Qt6Quick Qt6Network; then
  echo "Qt 6 development libraries are required to build the installer runtime." >&2
  echo "The ISO staging contract requires the native installer host, MeoUI runtime, and repair payload; no qml6 fallback is supported." >&2
  exit 127
fi

qml_cachegen_args=()
build_type=Release
if [ "${MEO_QT_QML_NO_CACHEGEN:-0}" = "1" ]; then
  qml_cachegen_args+=("-DQT_QML_NO_CACHEGEN=ON")
  build_type=Debug
fi
ccache_args=()
if command -v ccache >/dev/null 2>&1; then
  ccache_args+=("-DCMAKE_CXX_COMPILER_LAUNCHER=ccache")
fi
meo_ui_init "MeoArch Installer Build" "Native installer host + MeoUI runtime (${build_type})" 3
meo_ui_run "Configure CMake (Ninja)" \
  cmake -S "${repo_root}/installer" -B "${build_dir}" -G Ninja \
    "-DCMAKE_BUILD_TYPE=${build_type}" \
    -DMEOUI_BUILD_SHOWCASE=OFF \
    -DBUILD_TESTING=OFF \
    "${ccache_args[@]}" \
    "${qml_cachegen_args[@]}"
meo_ui_run "Build native installer & MeoUI runtime" \
  cmake --build "${build_dir}" --parallel "${MEO_BUILD_PARALLEL_LEVEL:-$(nproc)}"
rm -rf "${runtime_root}"
meo_ui_run "Stage installer runtime root" \
  env DESTDIR="${runtime_root}" cmake --install "${build_dir}" --prefix /usr
meo_ui_artifact "Runtime Root" "${runtime_root}"
meo_ui_summary
