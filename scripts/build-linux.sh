#!/usr/bin/env bash
# ==============================================================================
# Stratum VM - Reproducible Linux x64 Build Script
#
# Runs on native Linux x64 or inside WSL2 (automatically selecting the Linux
# target triple when invoked under WSL2).
# ALWAYS configures with `--with-zlib=bundled` so Linux compiles and links
# Stratum's bundled zlib rather than system zlib.
# Enables ccache automatically when available and produces a `.tar.gz` bundle
# with a SHA256 checksum.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CONF_NAME="${CONF_NAME:-linux-x86_64-server-release}"
VENDOR_NAME="${VENDOR_NAME:-Stratum VM}"
VENDOR_URL="${VENDOR_URL:-https://github.com/rs0325/stratum-vm}"
VENDOR_BUG_URL="${VENDOR_BUG_URL:-${VENDOR_URL}/issues}"
VERSION_OPT="${VERSION_OPT:-stratum}"
# Default to "none" (--without-version-pre) so java.version is GA-style (e.g. 25.0.6)
# rather than "25.0.6-internal", which PaperMC/Purpur/Folia reject by default.
VERSION_PRE="${VERSION_PRE:-none}"
BOOT_JDK="${BOOT_JDK:-}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 8)}"
MAKE_TARGET="${MAKE_TARGET:-jdk-image}"
OUTPUT_DIR="${OUTPUT_DIR:-${REPO_ROOT}/dist}"
RELEASE_TAG="${RELEASE_TAG:-}"
USE_CCACHE="${USE_CCACHE:-auto}"
ENABLE_LTO=false
ENABLE_PGO=false
PGO_PAPER_JAR="${PGO_PAPER_JAR:-}"
PGO_DATA_DIR="${PGO_DATA_DIR:-}"
RECONFIGURE=false
CLEAN_BUILD=false
CREATE_BUNDLE=true
EXTRA_CONFIGURE_ARGS=()

usage() {
    cat <<'EOF'
Usage: scripts/build-linux.sh [options] [-- <extra configure args>]

Options:
  --boot-jdk PATH        Path to Boot JDK 24/25 (auto-detected if omitted)
  --conf-name NAME       Build configuration name (default: linux-x86_64-server-release)
  --vendor-name NAME     Vendor branding string (default: "Stratum VM")
  --vendor-url URL       Vendor URL (default: https://github.com/rs0325/stratum-vm)
  --vendor-bug-url URL   Vendor bug report URL (default: <vendor-url>/issues)
  --version-opt OPT      JDK version OPT field (default: stratum)
  --version-pre PRE      JDK version PRE field; pass "none" to clear pre-release tag
  --release              Alias for --version-pre none (GA-style version string)
  --lto                  Enable HotSpot Link-Time Optimization (--enable-jvm-feature-link-time-opt)
  --pgo                  Enable 2-stage GCC Profile-Guided Optimization (can combine with --lto)
  --pgo-paper-jar PATH   Optional Paper/Purpur/Folia jar for PGO training sprint (requires --pgo)
  --pgo-dir DIR          Directory for PGO .gcda profile data (default: build/<conf>-pgo-data)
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
        --lto)            ENABLE_LTO=true; shift ;;
        --pgo)            ENABLE_PGO=true; shift ;;
        --pgo-paper-jar)  PGO_PAPER_JAR="$2"; shift 2 ;;
        --pgo-dir)        PGO_DATA_DIR="$2"; shift 2 ;;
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
    if [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/java" ]] && "${JAVA_HOME}/bin/java" -version 2>&1 | grep -qE 'version "(24|25)([.+"]|$)'; then
        echo "${JAVA_HOME}"
        return 0
    fi

    local candidates=(
        /usr/lib/jvm/*25*
        /usr/lib/jvm/*24*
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
        if [[ -x "${resolved}/bin/java" ]] && "${resolved}/bin/java" -version 2>&1 | grep -qE 'version "(24|25)([.+"]|$)'; then
            echo "${resolved}"
            return 0
        fi
    fi

    echo "ERROR: Could not auto-detect a Linux Boot JDK 24/25." >&2
    echo "       Install openjdk-25-jdk or pass --boot-jdk /path/to/jdk-25." >&2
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

if [[ -n "${PGO_PAPER_JAR}" ]]; then
    if [[ "${ENABLE_PGO}" != true ]]; then
        echo "WARNING: --pgo-paper-jar was specified without --pgo; ignoring." >&2
    else
        if [[ ! -f "${PGO_PAPER_JAR}" ]]; then
            echo "ERROR: --pgo-paper-jar file not found: ${PGO_PAPER_JAR}" >&2
            exit 1
        fi
        PGO_PAPER_JAR="$(cd "$(dirname "${PGO_PAPER_JAR}")" && pwd)/$(basename "${PGO_PAPER_JAR}")"
    fi
fi

# ccache + GCC -fprofile-generate/-fprofile-use breaks profile collection/use
# (unsupported flags or stale non-profiled cache hits); always disable ccache for PGO.
if [[ "${ENABLE_PGO}" == true && "${CCACHE_ENABLED}" == true ]]; then
    echo "[pgo] Disabling ccache for PGO build (GCC -fprofile-generate/-fprofile-use must not use ccache)."
    CCACHE_ENABLED=false
elif [[ "${ENABLE_LTO}" == true && "${CCACHE_ENABLED}" == true ]]; then
    echo "[lto] Note: ccache is active with --lto; LTO objects use separate cache keys and link-time codegen is uncached (pass --no-ccache if needed)."
fi

HOST_SUFFIX=""
if [[ "${IS_WSL}" == true ]]; then
    HOST_SUFFIX=" (WSL2 -> targeting Linux x64)"
fi

echo "=============================================================================="
echo " Stratum VM - Linux x64 Build"
echo "=============================================================================="
echo " Host          : $(uname -srm)${HOST_SUFFIX}"
echo " Repo root     : ${REPO_ROOT}"
echo " Configuration : ${CONF_NAME}"
echo " Boot JDK      : ${BOOT_JDK}"
echo " zlib mode     : bundled (bundled zlib)"
echo " ccache        : ${CCACHE_ENABLED}"
echo " HotSpot LTO   : ${ENABLE_LTO}"
echo " 2-Stage PGO   : ${ENABLE_PGO}${PGO_PAPER_JAR:+ (Paper jar: ${PGO_PAPER_JAR})}"
echo " Vendor        : ${VENDOR_NAME} (${VENDOR_URL})"
echo " Version opt   : ${VERSION_OPT}${VERSION_PRE:+ (pre: ${VERSION_PRE})}"
echo " Jobs          : ${JOBS}"
echo " Target        : ${MAKE_TARGET}"
echo "=============================================================================="

cd "${REPO_ROOT}"

build_common_configure_args() {
    local conf_name="$1"
    CONFIGURE_ARGS=(
        "--with-conf-name=${conf_name}"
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
}

verify_bundled_zlib() {
    local spec_file="$1"
    # Critical safety check: Linux OpenJDK configure defaults to system zlib1g-dev
    # unless --with-zlib=bundled is configured. Verify bundled zlib!
    if ! grep -qE '^USE_EXTERNAL_LIBZ[[:space:]]*:=[[:space:]]*false$' "${spec_file}"; then
        echo "ERROR: ${spec_file} has USE_EXTERNAL_LIBZ!=false!" >&2
        echo "       Stratum VM on Linux MUST be configured with --with-zlib=bundled so" >&2
        echo "       bundled zlib are built into libzip." >&2
        echo "       Re-run with --reconfigure." >&2
        exit 1
    fi
}

verify_lto_feature() {
    local spec_file="$1"
    if ! grep -qE '^JVM_FEATURES_server[[:space:]]*:?=.*\blink-time-opt\b' "${spec_file}"; then
        echo "ERROR: ${spec_file} does not have 'link-time-opt' enabled in JVM_FEATURES_server!" >&2
        echo "       Re-run with --reconfigure." >&2
        exit 1
    fi
}

SPEC_GMK="${REPO_ROOT}/build/${CONF_NAME}/spec.gmk"

if [[ "${ENABLE_PGO}" == true ]]; then
    PGO_GEN_CONF="${CONF_NAME}-pgo-gen"
    PGO_GEN_SPEC="${REPO_ROOT}/build/${PGO_GEN_CONF}/spec.gmk"
    PGO_GEN_JDK="${REPO_ROOT}/build/${PGO_GEN_CONF}/images/jdk"

    if [[ -z "${PGO_DATA_DIR}" ]]; then
        PGO_DATA_DIR="${REPO_ROOT}/build/${CONF_NAME}-pgo-data"
    fi
    rm -rf "${PGO_DATA_DIR}"
    mkdir -p "${PGO_DATA_DIR}"
    PGO_DATA_DIR="$(cd "${PGO_DATA_DIR}" && pwd)"

    # --------------------------------------------------------------------------
    # PGO Stage 1: Instrumented build into build/${CONF_NAME}-pgo-gen
    # --------------------------------------------------------------------------
    echo "[PGO 1/4] Configuring Stage 1 instrumented build (${PGO_GEN_CONF})..."
    PGO_GEN_CFLAGS="-fprofile-generate=${PGO_DATA_DIR} -fprofile-update=atomic"
    PGO_GEN_LDFLAGS="-fprofile-generate=${PGO_DATA_DIR} -lgcov"

    build_common_configure_args "${PGO_GEN_CONF}"
    CONFIGURE_ARGS+=(
        "--with-extra-cflags=${PGO_GEN_CFLAGS}"
        "--with-extra-cxxflags=${PGO_GEN_CFLAGS}"
        "--with-extra-ldflags=${PGO_GEN_LDFLAGS}"
    )
    if [[ ${#EXTRA_CONFIGURE_ARGS[@]} -gt 0 ]]; then
        CONFIGURE_ARGS+=("${EXTRA_CONFIGURE_ARGS[@]}")
    fi
    bash "${REPO_ROOT}/configure" "${CONFIGURE_ARGS[@]}"
    verify_bundled_zlib "${PGO_GEN_SPEC}"

    if [[ "${CLEAN_BUILD}" == true ]]; then
        echo "[clean] Cleaning ${PGO_GEN_CONF}..."
        make CONF_NAME="${PGO_GEN_CONF}" GIT= clean
    fi

    echo "[PGO 2/4] Building Stage 1 instrumented jdk-image with JOBS=${JOBS} (GIT= disabled)..."
    make CONF_NAME="${PGO_GEN_CONF}" JOBS="${JOBS}" GIT= HOTSPOT_VM_DISTRO="${VENDOR_NAME}" jdk-image

    if [[ ! -x "${PGO_GEN_JDK}/bin/java" ]]; then
        echo "ERROR: Expected Stage 1 instrumented launcher at ${PGO_GEN_JDK}/bin/java" >&2
        exit 1
    fi

    # --------------------------------------------------------------------------
    # PGO Training Phase: Run Minecraft training suite against Stage 1 JDK
    # --------------------------------------------------------------------------
    # Clear build-time .gcda files (from jlink/jmod/CDS during Stage 1 make) so
    # profile counts come cleanly from Stratum's Minecraft training workloads.
    find "${PGO_DATA_DIR}" -name '*.gcda' -delete

    echo "[PGO 3/4] Running Minecraft PGO training suite (scripts/pgo-train.sh)..."
    TRAIN_ARGS=("--jdk" "${PGO_GEN_JDK}")
    if [[ -n "${PGO_PAPER_JAR}" ]]; then
        TRAIN_ARGS+=("--paper-jar" "${PGO_PAPER_JAR}")
    fi
    bash "${SCRIPT_DIR}/pgo-train.sh" "${TRAIN_ARGS[@]}"

    GCDA_COUNT="$(find "${PGO_DATA_DIR}" -name '*.gcda' | wc -l | tr -d '[:space:]')"
    if [[ "${GCDA_COUNT}" -eq 0 ]]; then
        echo "ERROR: No .gcda profile files were generated in ${PGO_DATA_DIR}!" >&2
        exit 1
    fi
    echo "[pgo] Collected ${GCDA_COUNT} .gcda profile files in ${PGO_DATA_DIR}."

    # --------------------------------------------------------------------------
    # PGO Stage 2: Final optimized build (with optional --lto) into build/${CONF_NAME}
    # --------------------------------------------------------------------------
    echo "[PGO 4/4] Configuring & building Stage 2 PGO-optimized JDK (${CONF_NAME})..."
    PGO_USE_FLAGS="-fprofile-use=${PGO_DATA_DIR} -fprofile-correction -Wno-error=missing-profile -Wno-missing-profile"

    build_common_configure_args "${CONF_NAME}"
    if [[ "${ENABLE_LTO}" == true ]]; then
        CONFIGURE_ARGS+=("--enable-jvm-feature-link-time-opt")
    fi
    CONFIGURE_ARGS+=(
        "--with-extra-cflags=${PGO_USE_FLAGS}"
        "--with-extra-cxxflags=${PGO_USE_FLAGS}"
    )
    if [[ "${ENABLE_LTO}" == true ]]; then
        CONFIGURE_ARGS+=("--with-extra-ldflags=${PGO_USE_FLAGS}")
    fi
    if [[ ${#EXTRA_CONFIGURE_ARGS[@]} -gt 0 ]]; then
        CONFIGURE_ARGS+=("${EXTRA_CONFIGURE_ARGS[@]}")
    fi
    bash "${REPO_ROOT}/configure" "${CONFIGURE_ARGS[@]}"
    verify_bundled_zlib "${SPEC_GMK}"
    if [[ "${ENABLE_LTO}" == true ]]; then
        verify_lto_feature "${SPEC_GMK}"
    fi

    if [[ "${CLEAN_BUILD}" == true ]]; then
        echo "[clean] Cleaning ${CONF_NAME}..."
        make CONF_NAME="${CONF_NAME}" GIT= clean
    fi

    echo "[PGO 4/4] Building target '${MAKE_TARGET}' with JOBS=${JOBS} (GIT= disabled)..."
    make CONF_NAME="${CONF_NAME}" JOBS="${JOBS}" GIT= HOTSPOT_VM_DISTRO="${VENDOR_NAME}" ${MAKE_TARGET}
else
    if [[ "${ENABLE_LTO}" == true && -f "${SPEC_GMK}" && "${RECONFIGURE}" != true ]]; then
        if ! grep -qE '^JVM_FEATURES_server[[:space:]]*:?=.*\blink-time-opt\b' "${SPEC_GMK}"; then
            echo "[lto] Existing ${SPEC_GMK} does not have link-time-opt; reconfiguring..."
            RECONFIGURE=true
        fi
    fi

    if [[ "${RECONFIGURE}" == true || ! -f "${SPEC_GMK}" ]]; then
        build_common_configure_args "${CONF_NAME}"
        if [[ "${ENABLE_LTO}" == true ]]; then
            CONFIGURE_ARGS+=("--enable-jvm-feature-link-time-opt")
        fi
        if [[ ${#EXTRA_CONFIGURE_ARGS[@]} -gt 0 ]]; then
            CONFIGURE_ARGS+=("${EXTRA_CONFIGURE_ARGS[@]}")
        fi

        echo "[1/3] Running OpenJDK configure..."
        bash "${REPO_ROOT}/configure" "${CONFIGURE_ARGS[@]}"
    else
        echo "[1/3] Reusing existing configuration: ${SPEC_GMK} (use --reconfigure to regenerate)"
    fi

    verify_bundled_zlib "${SPEC_GMK}"
    if [[ "${ENABLE_LTO}" == true ]]; then
        verify_lto_feature "${SPEC_GMK}"
    fi

    if [[ "${CLEAN_BUILD}" == true ]]; then
        echo "[clean] Cleaning ${CONF_NAME}..."
        make CONF_NAME="${CONF_NAME}" GIT= clean
    fi

    # Pass GIT= to skip git-status overhead during make (especially helpful on WSL2 9p).
    echo "[2/3] Building target '${MAKE_TARGET}' with JOBS=${JOBS} (GIT= disabled)..."
    make CONF_NAME="${CONF_NAME}" JOBS="${JOBS}" GIT= HOTSPOT_VM_DISTRO="${VENDOR_NAME}" ${MAKE_TARGET}
fi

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
    RELEASE_TAG="${RELEASE_TAG:-25-stratum}"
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
