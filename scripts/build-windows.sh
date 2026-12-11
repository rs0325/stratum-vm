#!/usr/bin/env bash
# ==============================================================================
# Stratum VM - Reproducible Windows x64 Build Script
#
# Runs under WSL2, MSYS2, Cygwin, or Git Bash.
# Configures and builds `windows-x86_64-server-release` using Visual Studio 2022,
# vendored zlib-ng 2.3.3 + libdeflate v1.27 (`--with-zlib=bundled`), and creates
# a redistributable `.zip` release bundle with a SHA256 checksum.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CONF_NAME="${CONF_NAME:-windows-x86_64-server-release}"
VENDOR_NAME="${VENDOR_NAME:-Stratum VM}"
VENDOR_URL="${VENDOR_URL:-https://github.com/stratum-vm/stratum-vm}"
VENDOR_BUG_URL="${VENDOR_BUG_URL:-${VENDOR_URL}/issues}"
VERSION_OPT="${VERSION_OPT:-stratum}"
# Default to "none" (--without-version-pre) so java.version is GA-style (e.g. 21.0.14)
# rather than "21.0.14-internal", which PaperMC/Purpur/Folia reject by default.
VERSION_PRE="${VERSION_PRE:-none}"
TOOLCHAIN_VERSION="${TOOLCHAIN_VERSION:-2022}"
MSVC_TOOLSET_VERSION="${MSVC_TOOLSET_VERSION:-}"
BOOT_JDK="${BOOT_JDK:-}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 8)}"
MAKE_TARGET="${MAKE_TARGET:-jdk-image}"
OUTPUT_DIR="${OUTPUT_DIR:-${REPO_ROOT}/dist}"
RELEASE_TAG="${RELEASE_TAG:-}"
RECONFIGURE=false
CLEAN_BUILD=false
CREATE_BUNDLE=true
EXTRA_CONFIGURE_ARGS=()

usage() {
    cat <<'EOF'
Usage: scripts/build-windows.sh [options] [-- <extra configure args>]

Options:
  --boot-jdk PATH              Path to Boot JDK 20/21 (auto-detected if omitted)
  --conf-name NAME             Build configuration name (default: windows-x86_64-server-release)
  --vendor-name NAME           Vendor branding string (default: "Stratum VM")
  --vendor-url URL             Vendor URL (default: https://github.com/stratum-vm/stratum-vm)
  --vendor-bug-url URL         Vendor bug report URL (default: <vendor-url>/issues)
  --version-opt OPT            JDK version OPT field (default: stratum)
  --version-pre PRE            JDK version PRE field; pass "none" to clear pre-release tag
  --release                    Alias for --version-pre none (GA-style version string)
  --toolchain-version VER      Visual Studio year (default: 2022)
  --msvc-toolset-version VER   Specific MSVC toolset version (e.g. 14.44)
  --jobs N                     Parallel build jobs (default: nproc)
  --target TARGET              Make target (default: jdk-image)
  --output-dir DIR             Output directory for .zip bundle (default: dist/)
  --release-tag TAG            Override bundle filename version tag
  --reconfigure                Force running bash configure even if spec.gmk exists
  --clean                      Run make clean before building
  --no-bundle                  Skip creating the .zip release bundle
  -h, --help                   Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --boot-jdk)             BOOT_JDK="$2"; shift 2 ;;
        --conf-name)            CONF_NAME="$2"; shift 2 ;;
        --vendor-name)          VENDOR_NAME="$2"; shift 2 ;;
        --vendor-url)           VENDOR_URL="$2"; shift 2 ;;
        --vendor-bug-url)       VENDOR_BUG_URL="$2"; shift 2 ;;
        --version-opt)          VERSION_OPT="$2"; shift 2 ;;
        --version-pre)          VERSION_PRE="$2"; shift 2 ;;
        --release)              VERSION_PRE="none"; shift ;;
        --toolchain-version)    TOOLCHAIN_VERSION="$2"; shift 2 ;;
        --msvc-toolset-version) MSVC_TOOLSET_VERSION="$2"; shift 2 ;;
        --jobs|-j)              JOBS="$2"; shift 2 ;;
        --target)               MAKE_TARGET="$2"; shift 2 ;;
        --output-dir)           OUTPUT_DIR="$2"; shift 2 ;;
        --release-tag)          RELEASE_TAG="$2"; shift 2 ;;
        --reconfigure)          RECONFIGURE=true; shift ;;
        --clean)                CLEAN_BUILD=true; shift ;;
        --no-bundle)            CREATE_BUNDLE=false; shift ;;
        -h|--help)              usage; exit 0 ;;
        --)                     shift; EXTRA_CONFIGURE_ARGS+=("$@"); break ;;
        *)                      echo "ERROR: Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

detect_env() {
    if [[ -n "${WSL_DISTRO_NAME:-}" ]] || grep -qiE '(microsoft|wsl)' /proc/version 2>/dev/null; then
        echo "wsl"
    elif [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == mingw* || -n "${MSYSTEM:-}" ]]; then
        echo "msys"
    elif [[ "${OSTYPE:-}" == cygwin* ]]; then
        echo "cygwin"
    else
        echo "unknown"
    fi
}

HOST_ENV="$(detect_env)"
if [[ "${HOST_ENV}" == "unknown" ]]; then
    echo "ERROR: build-windows.sh must run under WSL2, MSYS2, Cygwin, or Git Bash." >&2
    exit 1
fi

case "${HOST_ENV}" in
    wsl)    WIN_C_ROOT="/mnt/c" ;;
    msys)   WIN_C_ROOT="/c" ;;
    cygwin) WIN_C_ROOT="/cygdrive/c" ;;
esac

detect_boot_jdk() {
    if [[ -n "${BOOT_JDK}" ]]; then
        echo "${BOOT_JDK}"
        return 0
    fi
    if [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/java.exe" ]]; then
        echo "${JAVA_HOME}"
        return 0
    fi

    local candidates=(
        "${WIN_C_ROOT}/Program Files/Eclipse Adoptium"/jdk-21*
        "${WIN_C_ROOT}/Program Files/Eclipse Adoptium"/jdk-20*
        "${WIN_C_ROOT}/Program Files/Microsoft"/jdk-21*
        "${WIN_C_ROOT}/Program Files/Java"/jdk-21*
        "${WIN_C_ROOT}/Program Files/Zulu"/zulu-21*
        "${WIN_C_ROOT}/Program Files/BellSoft"/LibericaJDK-21*
    )
    local dir
    for dir in "${candidates[@]}"; do
        if [[ -d "${dir}" && -x "${dir}/bin/java.exe" ]]; then
            echo "${dir}"
            return 0
        fi
    done

    echo "ERROR: Could not auto-detect a Windows Boot JDK 20/21." >&2
    echo "       Pass --boot-jdk /path/to/jdk-21 or set BOOT_JDK." >&2
    return 1
}

BOOT_JDK="$(detect_boot_jdk)"

echo "=============================================================================="
echo " Stratum VM - Windows x64 Build"
echo "=============================================================================="
echo " Environment   : ${HOST_ENV}"
echo " Repo root     : ${REPO_ROOT}"
echo " Configuration : ${CONF_NAME}"
echo " Boot JDK      : ${BOOT_JDK}"
echo " Toolchain     : Visual Studio ${TOOLCHAIN_VERSION}${MSVC_TOOLSET_VERSION:+ (toolset ${MSVC_TOOLSET_VERSION})}"
echo " Vendor        : ${VENDOR_NAME} (${VENDOR_URL})"
echo " Version opt   : ${VERSION_OPT}${VERSION_PRE:+ (pre: ${VERSION_PRE})}"
echo " Jobs          : ${JOBS}"
echo " Target        : ${MAKE_TARGET}"
echo "=============================================================================="

cd "${REPO_ROOT}"

SPEC_GMK="${REPO_ROOT}/build/${CONF_NAME}/spec.gmk"

if [[ "${RECONFIGURE}" == true || ! -f "${SPEC_GMK}" ]]; then
    CONFIGURE_ARGS=(
        "--with-conf-name=${CONF_NAME}"
        "--with-boot-jdk=${BOOT_JDK}"
        "--with-toolchain-version=${TOOLCHAIN_VERSION}"
        "--with-zlib=bundled"
        "--with-vendor-name=${VENDOR_NAME}"
        "--with-vendor-url=${VENDOR_URL}"
        "--with-vendor-bug-url=${VENDOR_BUG_URL}"
        "--with-vendor-vm-bug-url=${VENDOR_BUG_URL}"
        "--with-version-opt=${VERSION_OPT}"
        "--disable-warnings-as-errors"
    )

    if [[ -n "${MSVC_TOOLSET_VERSION}" ]]; then
        CONFIGURE_ARGS+=("--with-msvc-toolset-version=${MSVC_TOOLSET_VERSION}")
    fi

    if [[ "${VERSION_PRE}" == "none" ]]; then
        CONFIGURE_ARGS+=("--without-version-pre")
    elif [[ -n "${VERSION_PRE}" ]]; then
        CONFIGURE_ARGS+=("--with-version-pre=${VERSION_PRE}")
    fi

    if [[ ${#EXTRA_CONFIGURE_ARGS[@]} -gt 0 ]]; then
        CONFIGURE_ARGS+=("${EXTRA_CONFIGURE_ARGS[@]}")
    fi

    echo "[1/3] Running OpenJDK configure..."
    bash "${REPO_ROOT}/configure" "${CONFIGURE_ARGS[@]}"
else
    echo "[1/3] Reusing existing configuration: ${SPEC_GMK} (use --reconfigure to regenerate)"
fi

# Verify vendored zlib-ng + libdeflate is active
if ! grep -q '^USE_EXTERNAL_LIBZ:=false$' "${SPEC_GMK}"; then
    echo "ERROR: Expected USE_EXTERNAL_LIBZ:=false in ${SPEC_GMK} so Stratum uses vendored zlib-ng + libdeflate." >&2
    echo "       Re-run with --reconfigure." >&2
    exit 1
fi

if [[ "${CLEAN_BUILD}" == true ]]; then
    echo "[clean] Cleaning ${CONF_NAME}..."
    make CONF_NAME="${CONF_NAME}" GIT= clean
fi

# Pass GIT= to skip slow git-status scans (critical on WSL2 9p mounts).
echo "[2/3] Building target '${MAKE_TARGET}' with JOBS=${JOBS} (GIT= disabled)..."
make CONF_NAME="${CONF_NAME}" JOBS="${JOBS}" GIT= ${MAKE_TARGET}

JDK_IMAGE="${REPO_ROOT}/build/${CONF_NAME}/images/jdk"
if [[ ! -x "${JDK_IMAGE}/bin/java.exe" ]]; then
    echo "ERROR: Expected built launcher at ${JDK_IMAGE}/bin/java.exe" >&2
    exit 1
fi

echo ""
echo "[verify] Built JDK version:"
"${JDK_IMAGE}/bin/java.exe" -version 2>&1 || true

if [[ "${CREATE_BUNDLE}" != true ]]; then
    echo "[3/3] Skipping release bundle (--no-bundle)."
    exit 0
fi

if [[ -z "${RELEASE_TAG}" ]]; then
    if [[ -f "${JDK_IMAGE}/release" ]]; then
        RELEASE_TAG="$(awk -F'"' '/^JAVA_RUNTIME_VERSION=/{print $2; exit}' "${JDK_IMAGE}/release")"
    fi
    RELEASE_TAG="${RELEASE_TAG:-21-stratum}"
fi

mkdir -p "${OUTPUT_DIR}"
OUTPUT_DIR="$(cd "${OUTPUT_DIR}" && pwd)"
BUNDLE_BASE="stratum-vm-${RELEASE_TAG}-windows-x64"
ZIP_PATH="${OUTPUT_DIR}/${BUNDLE_BASE}.zip"
SHA_PATH="${ZIP_PATH}.sha256"

echo "[3/3] Creating Windows release bundle: ${ZIP_PATH}"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

cp -a "${JDK_IMAGE}" "${STAGE_DIR}/${BUNDLE_BASE}"
rm -f "${ZIP_PATH}" "${SHA_PATH}"

if command -v zip >/dev/null 2>&1; then
    (
        cd "${STAGE_DIR}"
        zip -q -r -9 "${ZIP_PATH}" "${BUNDLE_BASE}"
    )
elif command -v powershell.exe >/dev/null 2>&1; then
    if [[ "${HOST_ENV}" == "wsl" ]]; then
        WIN_STAGE="$(wslpath -w "${STAGE_DIR}/${BUNDLE_BASE}")"
        WIN_ZIP="$(wslpath -w "${ZIP_PATH}")"
    else
        WIN_STAGE="$(cygpath -w "${STAGE_DIR}/${BUNDLE_BASE}")"
        WIN_ZIP="$(cygpath -w "${ZIP_PATH}")"
    fi
    powershell.exe -NoProfile -NonInteractive -Command \
        "Compress-Archive -Path '${WIN_STAGE}' -DestinationPath '${WIN_ZIP}' -CompressionLevel Optimal -Force"
else
    echo "ERROR: Neither 'zip' nor 'powershell.exe' found to create .zip bundle." >&2
    exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
    (cd "${OUTPUT_DIR}" && sha256sum "$(basename "${ZIP_PATH}")" > "$(basename "${SHA_PATH}")")
fi

echo ""
echo "=============================================================================="
echo " Build complete!"
echo " JDK image : ${JDK_IMAGE}"
echo " Bundle    : ${ZIP_PATH}"
if [[ -f "${SHA_PATH}" ]]; then
    echo " SHA256    : $(cat "${SHA_PATH}")"
fi
echo "=============================================================================="
