#!/usr/bin/env bash
# ==============================================================================
# Stratum VM - Reproducible Linux x64 Build Script
#
# Runs on native Linux x64 or inside WSL2 (automatically selecting the Linux
# target triple when invoked under WSL2).
# ALWAYS configures with `--with-zlib=bundled` so Linux compiles and links
# Stratum's vendored zlib-ng 2.3.3 + libdeflate v1.27 rather than system zlib.
# Enables ccache automatically when available and produces a `.tar.gz` bundle
# with a SHA256 checksum.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CONF_NAME="${CONF_NAME:-linux-x86_64-server-release}"
VENDOR_NAME="${VENDOR_NAME:-Stratum VM}"
VENDOR_URL="${VENDOR_URL:-https://github.com/stratum-vm/stratum-vm}"
VENDOR_BUG_URL="${VENDOR_BUG_URL:-${VENDOR_URL}/issues}"
VERSION_OPT="${VERSION_OPT:-stratum}"
# Default to "none" (--without-version-pre) so java.version is GA-style (e.g. 21.0.14)
# rather than "21.0.14-internal", which PaperMC/Purpur/Folia reject by default.
VERSION_PRE="${VERSION_PRE:-none}"
BOOT_JDK="${BOOT_JDK:-}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 8)}"
MAKE_TARGET="${MAKE_TARGET:-jdk-image}"
OUTPUT_DIR="${OUTPUT_DIR:-${REPO_ROOT}/dist}"
RELEASE_TAG="${RELEASE_TAG:-}"
USE_CCACHE="${USE_CCACHE:-auto}"
RECONFIGURE=false
CLEAN_BUILD=false
CREATE_BUNDLE=true
EXTRA_CONFIGURE_ARGS=()

usage() {
    cat <<'EOF'
Usage: scripts/build-linux.sh [options] [-- <extra configure args>]

Options:
  --boot-jdk PATH        Path to Boot JDK 20/21 (auto-detected if omitted)
  --conf-name NAME       Build configuration name (default: linux-x86_64-server-release)
  --vendor-name NAME     Vendor branding string (default: "Stratum VM")
  --vendor-url URL       Vendor URL (default: https://github.com/stratum-vm/stratum-vm)
  --vendor-bug-url URL   Vendor bug report URL (default: <vendor-url>/issues)
  --version-opt OPT      JDK version OPT field (default: stratum)
  --version-pre PRE      JDK version PRE field; pass "none" to clear pre-release tag
  --release              Alias for --version-pre none (GA-style version string)
  --no-ccache            Disable ccache even if installed
  --jobs N               Parallel build jobs (default: nproc)
  --target TARGET        Make target (default: jdk-image)
  --output-dir DIR       Output directory for .tar.gz bundle (default: dist/)
  --release-tag TAG      Override bundle filename version tag
  --reconfigure          Force running bash configure even if spec.gmk exists
  --clean                Run make clean before building
  --no-bundle            Skip creating the .tar.gz release bundle
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --boot-jdk)       BOOT_JDK="$2"; shift 2 ;;
        --conf-name)      CONF_NAME="$2"; shift 2 ;;
        --vendor-name)    VENDOR_NAME="$2"; shift 2 ;;
        --vendor-url)     VENDOR_URL="$2"; shift 2 ;;
        --vendor-bug-url) VENDOR_BUG_URL="$2"; shift 2 ;;
        --version-opt)    VERSION_OPT="$2"; shift 2 ;;
        --version-pre)    VERSION_PRE="$2"; shift 2 ;;
        --release)        VERSION_PRE="none"; shift ;;
        --no-ccache)      USE_CCACHE="no"; shift ;;
        --jobs|-j)        JOBS="$2"; shift 2 ;;
        --target)         MAKE_TARGET="$2"; shift 2 ;;
        --output-dir)     OUTPUT_DIR="$2"; shift 2 ;;
        --release-tag)    RELEASE_TAG="$2"; shift 2 ;;
        --reconfigure)    RECONFIGURE=true; shift ;;
        --clean)          CLEAN_BUILD=true; shift ;;
        --no-bundle)      CREATE_BUNDLE=false; shift ;;
        -h|--help)        usage; exit 0 ;;
        --)               shift; EXTRA_CONFIGURE_ARGS+=("$@"); break ;;
        *)                echo "ERROR: Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

IS_WSL=false
if [[ -n "${WSL_DISTRO_NAME:-}" ]] || grep -qiE '(microsoft|wsl)' /proc/version 2>/dev/null; then
    IS_WSL=true
fi

detect_boot_jdk() {
    if [[ -n "${BOOT_JDK}" ]]; then
        echo "${BOOT_JDK}"
        return 0
    fi
    if [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/java" ]]; then
        echo "${JAVA_HOME}"
        return 0
    fi

    local candidates=(
        /usr/lib/jvm/java-21-openjdk-amd64
        /usr/lib/jvm/temurin-21-jdk-amd64
        /usr/lib/jvm/java-21-openjdk
        /usr/lib/jvm/java-20-openjdk-amd64
        /usr/lib/jvm/jdk-21*
    )
    local dir
    for dir in "${candidates[@]}"; do
        if [[ -d "${dir}" && -x "${dir}/bin/java" ]]; then
            echo "${dir}"
            return 0
        fi
    done

    if command -v javac >/dev/null 2>&1; then
        local resolved
        resolved="$(readlink -f "$(command -v javac)")"
        resolved="$(dirname "$(dirname "${resolved}")")"
        if [[ -x "${resolved}/bin/java" ]]; then
            echo "${resolved}"
            return 0
        fi
    fi

    echo "ERROR: Could not auto-detect a Linux Boot JDK 20/21." >&2
    echo "       Install openjdk-21-jdk or pass --boot-jdk /path/to/jdk-21." >&2
    return 1
}

BOOT_JDK="$(detect_boot_jdk)"

CCACHE_ENABLED=false
if [[ "${USE_CCACHE}" == "auto" ]]; then
    if command -v ccache >/dev/null 2>&1; then
        CCACHE_ENABLED=true
    fi
elif [[ "${USE_CCACHE}" == "yes" ]]; then
    CCACHE_ENABLED=true
fi

echo "=============================================================================="
echo " Stratum VM - Linux x64 Build"
echo "=============================================================================="
echo " Host          : $(uname -srm)${IS_WSL:+ (WSL2 -> targeting Linux x64)}"
echo " Repo root     : ${REPO_ROOT}"
echo " Configuration : ${CONF_NAME}"
echo " Boot JDK      : ${BOOT_JDK}"
echo " zlib mode     : bundled (vendored zlib-ng 2.3.3 + libdeflate v1.27)"
echo " ccache        : ${CCACHE_ENABLED}"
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
        "--with-zlib=bundled"
        "--with-vendor-name=${VENDOR_NAME}"
        "--with-vendor-url=${VENDOR_URL}"
        "--with-vendor-bug-url=${VENDOR_BUG_URL}"
        "--with-vendor-vm-bug-url=${VENDOR_BUG_URL}"
        "--with-version-opt=${VERSION_OPT}"
        "--disable-warnings-as-errors"
    )

    # Under WSL2, OpenJDK configure defaults to targeting Windows unless we
    # explicitly select the Linux x86_64 GNU build/target triples.
    if [[ "${IS_WSL}" == true ]]; then
        CONFIGURE_ARGS+=(
            "--build=x86_64-unknown-linux-gnu"
            "--openjdk-target=x86_64-unknown-linux-gnu"
        )
    fi

    if [[ "${CCACHE_ENABLED}" == true ]]; then
        CONFIGURE_ARGS+=("--enable-ccache")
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

# Critical safety check: Linux OpenJDK configure defaults to system zlib1g-dev
# unless --with-zlib=bundled is configured. Verify vendored zlib-ng + libdeflate!
if ! grep -q '^USE_EXTERNAL_LIBZ:=false$' "${SPEC_GMK}"; then
    echo "ERROR: ${SPEC_GMK} has USE_EXTERNAL_LIBZ!=false!" >&2
    echo "       Stratum VM on Linux MUST be configured with --with-zlib=bundled so" >&2
    echo "       vendored zlib-ng 2.3.3 + libdeflate v1.27 are built into libzip." >&2
    echo "       Re-run with --reconfigure." >&2
    exit 1
fi

if [[ "${CLEAN_BUILD}" == true ]]; then
    echo "[clean] Cleaning ${CONF_NAME}..."
    make CONF_NAME="${CONF_NAME}" GIT= clean
fi

# Pass GIT= to skip git-status overhead during make (especially helpful on WSL2 9p).
echo "[2/3] Building target '${MAKE_TARGET}' with JOBS=${JOBS} (GIT= disabled)..."
make CONF_NAME="${CONF_NAME}" JOBS="${JOBS}" GIT= ${MAKE_TARGET}

JDK_IMAGE="${REPO_ROOT}/build/${CONF_NAME}/images/jdk"
if [[ ! -x "${JDK_IMAGE}/bin/java" ]]; then
    echo "ERROR: Expected built launcher at ${JDK_IMAGE}/bin/java" >&2
    exit 1
fi

echo ""
echo "[verify] Built JDK version:"
"${JDK_IMAGE}/bin/java" -version 2>&1 || true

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
BUNDLE_BASE="stratum-vm-${RELEASE_TAG}-linux-x64"
TAR_PATH="${OUTPUT_DIR}/${BUNDLE_BASE}.tar.gz"
SHA_PATH="${TAR_PATH}.sha256"

echo "[3/3] Creating Linux release bundle: ${TAR_PATH}"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

cp -a "${JDK_IMAGE}" "${STAGE_DIR}/${BUNDLE_BASE}"
rm -f "${TAR_PATH}" "${SHA_PATH}"

tar -C "${STAGE_DIR}" -czf "${TAR_PATH}" "${BUNDLE_BASE}"

if command -v sha256sum >/dev/null 2>&1; then
    (cd "${OUTPUT_DIR}" && sha256sum "$(basename "${TAR_PATH}")" > "$(basename "${SHA_PATH}")")
fi

echo ""
echo "=============================================================================="
echo " Build complete!"
echo " JDK image : ${JDK_IMAGE}"
echo " Bundle    : ${TAR_PATH}"
if [[ -f "${SHA_PATH}" ]]; then
    echo " SHA256    : $(cat "${SHA_PATH}")"
fi
echo "=============================================================================="
