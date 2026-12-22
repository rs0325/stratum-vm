#!/usr/bin/env bash
# ==============================================================================
# Stratum VM - Reproducible Windows x64 Build Script
#
# Runs under WSL2, MSYS2, Cygwin, or Git Bash.
# Configures and builds `windows-x86_64-server-release` using Visual Studio 2022,
# bundled zlib (`--with-zlib=bundled`), and creates
# a redistributable `.zip` release bundle with a SHA256 checksum.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CONF_NAME="${CONF_NAME:-windows-x86_64-server-release}"
VENDOR_NAME="${VENDOR_NAME:-Stratum VM}"
VENDOR_URL="${VENDOR_URL:-https://github.com/rs0325/stratum-vm}"
VENDOR_BUG_URL="${VENDOR_BUG_URL:-${VENDOR_URL}/issues}"
VERSION_OPT="${VERSION_OPT:-stratum}"
# Default to "none" (--without-version-pre) so java.version is GA-style (e.g. 25.0.6)
# rather than "25.0.6-internal", which PaperMC/Purpur/Folia reject by default.
VERSION_PRE="${VERSION_PRE:-none}"
TOOLCHAIN_VERSION="${TOOLCHAIN_VERSION:-2022}"
MSVC_TOOLSET_VERSION="${MSVC_TOOLSET_VERSION:-}"
BOOT_JDK="${BOOT_JDK:-}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 8)}"
MAKE_TARGET="${MAKE_TARGET:-jdk-image}"
OUTPUT_DIR="${OUTPUT_DIR:-${REPO_ROOT}/dist}"
RELEASE_TAG="${RELEASE_TAG:-}"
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
Usage: scripts/build-windows.sh [options] [-- <extra configure args>]

Options:
  --boot-jdk PATH              Path to Boot JDK 24/25 (auto-detected if omitted)
  --conf-name NAME             Build configuration name (default: windows-x86_64-server-release)
  --vendor-name NAME           Vendor branding string (default: "Stratum VM")
  --vendor-url URL             Vendor URL (default: https://github.com/rs0325/stratum-vm)
  --vendor-bug-url URL         Vendor bug report URL (default: <vendor-url>/issues)
  --version-opt OPT            JDK version OPT field (default: stratum)
  --version-pre PRE            JDK version PRE field; pass "none" to clear pre-release tag
  --release                    Alias for --version-pre none (GA-style version string)
  --lto                        Enable HotSpot MSVC WPO/LTCG (--enable-jvm-feature-link-time-opt)
  --pgo                        Enable 2-stage MSVC PGO (-GL + -LTCG:PGINSTRUMENT -> -LTCG:PGOPTIMIZE)
  --pgo-paper-jar PATH         Optional Paper/Purpur/Folia jar for PGO training sprint (requires --pgo)
  --pgo-dir DIR                Directory for MSVC .pgd/.pgc profile data (default: build/<conf>-pgo-data)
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
        --lto)                  ENABLE_LTO=true; shift ;;
        --pgo)                  ENABLE_PGO=true; shift ;;
        --pgo-paper-jar)        PGO_PAPER_JAR="$2"; shift 2 ;;
        --pgo-dir)              PGO_DATA_DIR="$2"; shift 2 ;;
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
    if [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/java.exe" ]] && "${JAVA_HOME}/bin/java.exe" -version 2>&1 | grep -qE 'version "(24|25)([.+"]|$)'; then
        echo "${JAVA_HOME}"
        return 0
    fi

    local candidates=(
        "${WIN_C_ROOT}/Program Files/Eclipse Adoptium"/jdk-25*
        "${WIN_C_ROOT}/Program Files/Eclipse Adoptium"/jdk-24*
        "${WIN_C_ROOT}/Program Files/Microsoft"/jdk-25*
        "${WIN_C_ROOT}/Program Files/Microsoft"/jdk-24*
        "${WIN_C_ROOT}/Program Files/Java"/jdk-25*
        "${WIN_C_ROOT}/Program Files/Java"/jdk-24*
        "${WIN_C_ROOT}/Program Files/Zulu"/zulu-25*
        "${WIN_C_ROOT}/Program Files/Zulu"/zulu-24*
        "${WIN_C_ROOT}/Program Files/BellSoft"/LibericaJDK-25*
        "${WIN_C_ROOT}/Program Files/BellSoft"/LibericaJDK-24*
    )
    local dir
    for dir in "${candidates[@]}"; do
        if [[ -d "${dir}" && -x "${dir}/bin/java.exe" ]]; then
            echo "${dir}"
            return 0
        fi
    done

    echo "ERROR: Could not auto-detect a Windows Boot JDK 24/25." >&2
    echo "       Pass --boot-jdk /path/to/jdk-25 or set BOOT_JDK." >&2
    return 1
}

BOOT_JDK="$(detect_boot_jdk)"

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

if [[ "${ENABLE_PGO}" == true && "${ENABLE_LTO}" == true ]]; then
    echo "[pgo] Note: MSVC PGO inherently uses Whole Program Optimization (-GL + -LTCG:PGOPTIMIZE); omitting -LTCG:INCREMENTAL."
fi

to_win_path() {
    local p="$1"
    if [[ "${HOST_ENV}" == "wsl" ]]; then
        wslpath -w "${p}"
    else
        cygpath -w "${p}"
    fi
}

# OpenJDK's make/scripts/fixpath.sh matches lowercase drive letters ([a-z])
# after /mnt/, /cygdrive/, or /; normalize if an uppercase drive prefix appears.
normalize_fixpath_posix() {
    local p="$1"
    if [[ "${p}" =~ ^(/mnt/|/cygdrive/|/)([A-Z])(/.*)$ ]]; then
        local prefix="${BASH_REMATCH[1]}"
        local drv="${BASH_REMATCH[2],,}"
        local rest="${BASH_REMATCH[3]}"
        echo "${prefix}${drv}${rest}"
    else
        echo "${p}"
    fi
}

STAGE_DIR=""
TEMP_PGORT_DLL=""
cleanup() {
    if [[ -n "${TEMP_PGORT_DLL}" && -f "${TEMP_PGORT_DLL}" ]]; then
        rm -f "${TEMP_PGORT_DLL}"
    fi
    if [[ -n "${STAGE_DIR}" && -d "${STAGE_DIR}" ]]; then
        rm -rf "${STAGE_DIR}"
    fi
}
trap cleanup EXIT

LTO_DESC="false"
if [[ "${ENABLE_PGO}" == true ]]; then
    LTO_DESC="true (MSVC WPO -GL + -LTCG:PGOPTIMIZE via --pgo)"
elif [[ "${ENABLE_LTO}" == true ]]; then
    LTO_DESC="true (--enable-jvm-feature-link-time-opt: -GL + -LTCG:INCREMENTAL)"
fi

echo "=============================================================================="
echo " Stratum VM - Windows x64 Build"
echo "=============================================================================="
echo " Environment   : ${HOST_ENV}"
echo " Repo root     : ${REPO_ROOT}"
echo " Configuration : ${CONF_NAME}"
echo " Boot JDK      : ${BOOT_JDK}"
echo " Toolchain     : Visual Studio ${TOOLCHAIN_VERSION}${MSVC_TOOLSET_VERSION:+ (toolset ${MSVC_TOOLSET_VERSION})}"
echo " HotSpot LTO   : ${LTO_DESC}"
echo " 2-Stage PGO   : ${ENABLE_PGO}${PGO_PAPER_JAR:+ (Paper jar: ${PGO_PAPER_JAR})}"
echo " Vendor        : ${VENDOR_NAME} (${VENDOR_URL})"
echo " Version opt   : ${VERSION_OPT}${VERSION_PRE:+ (pre: ${VERSION_PRE})}"
echo " Jobs          : ${JOBS}"
echo " Target        : ${MAKE_TARGET}"
echo "=============================================================================="

cd "${REPO_ROOT}"

SPEC_GMK="${REPO_ROOT}/build/${CONF_NAME}/spec.gmk"

# Detect configuration drift when switching into --lto or --pgo mode.
if [[ -f "${SPEC_GMK}" && "${RECONFIGURE}" != true ]]; then
    if [[ "${ENABLE_PGO}" == true ]]; then
        if ! grep -qE '^JVM_CFLAGS[[:space:]]*:=.*(^|[[:space:]])-GL([[:space:]]|$)' "${SPEC_GMK}" \
            || grep -qE '^JVM_FEATURES_server[[:space:]]*:?=.*\blink-time-opt\b' "${SPEC_GMK}"; then
            echo "[pgo] Existing ${SPEC_GMK} does not match MSVC PGO flags (-GL without -LTCG:INCREMENTAL); reconfiguring..."
            RECONFIGURE=true
        fi
    elif [[ "${ENABLE_LTO}" == true ]]; then
        if ! grep -qE '^JVM_FEATURES_server[[:space:]]*:?=.*\blink-time-opt\b' "${SPEC_GMK}"; then
            echo "[lto] Existing ${SPEC_GMK} does not have link-time-opt; reconfiguring..."
            RECONFIGURE=true
        fi
    fi
fi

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

    if [[ "${ENABLE_PGO}" == true ]]; then
        # Pass -GL via --with-extra-cxxflags (NOT --with-extra-cflags, which
        # OpenJDK appends to JVM_ASFLAGS/ml64.exe) and supply -LTCG:PGINSTRUMENT /
        # -LTCG:PGOPTIMIZE via make EXTRA_LDFLAGS so only HotSpot (CompileJvm.gmk)
        # links with PGO and configure conftest / unrelated DLLs never hit LNK1266.
        CONFIGURE_ARGS+=("--with-extra-cxxflags=-GL")
    elif [[ "${ENABLE_LTO}" == true ]]; then
        # OpenJDK's JvmFeatures.gmk enables -GL + -LTCG:INCREMENTAL strictly
        # on HotSpot (consistent with PCH -Yc/-Yu, ml64.exe, and -experimental:deterministic).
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

# Verify bundled zlib is active
if ! grep -qE '^USE_EXTERNAL_LIBZ[[:space:]]*:=[[:space:]]*false$' "${SPEC_GMK}"; then
    echo "ERROR: Expected USE_EXTERNAL_LIBZ:=false in ${SPEC_GMK} so Stratum uses bundled zlib." >&2
    echo "       Re-run with --reconfigure." >&2
    exit 1
fi

if [[ "${ENABLE_PGO}" == true ]]; then
    if ! grep -qE '^JVM_CFLAGS[[:space:]]*:=.*(^|[[:space:]])-GL([[:space:]]|$)' "${SPEC_GMK}"; then
        echo "ERROR: Expected -GL in JVM_CFLAGS inside ${SPEC_GMK} for MSVC PGO build." >&2
        echo "       Re-run with --reconfigure." >&2
        exit 1
    fi
elif [[ "${ENABLE_LTO}" == true ]]; then
    if ! grep -qE '^JVM_FEATURES_server[[:space:]]*:?=.*\blink-time-opt\b' "${SPEC_GMK}"; then
        echo "ERROR: Expected link-time-opt in JVM_FEATURES_server inside ${SPEC_GMK}." >&2
        echo "       Re-run with --reconfigure." >&2
        exit 1
    fi
fi

if [[ "${CLEAN_BUILD}" == true ]]; then
    echo "[clean] Cleaning ${CONF_NAME}..."
    make CONF_NAME="${CONF_NAME}" GIT= clean
fi

JDK_IMAGE="${REPO_ROOT}/build/${CONF_NAME}/images/jdk"

if [[ "${ENABLE_PGO}" == true ]]; then
    if [[ -z "${PGO_DATA_DIR}" ]]; then
        PGO_DATA_DIR="${REPO_ROOT}/build/${CONF_NAME}-pgo-data"
    fi
    rm -rf "${PGO_DATA_DIR}"
    mkdir -p "${PGO_DATA_DIR}"
    PGO_DATA_DIR="$(normalize_fixpath_posix "$(cd "${PGO_DATA_DIR}" && pwd)")"
    PGO_PGD_POSIX="${PGO_DATA_DIR}/jvm.pgd"
    WIN_PGO_DIR="$(to_win_path "${PGO_DATA_DIR}")"
    WIN_PGD_PATH="$(to_win_path "${PGO_PGD_POSIX}")"

    # Locate MSVC Hostx64/x64 toolchain directory from spec.gmk LD (contains pgort140.dll & pgomgr.exe)
    LINK_EXE_PATH="$(awk '/^LD[[:space:]]*:=/{print $NF; exit}' "${SPEC_GMK}")"
    MSVC_BIN_DIR="$(dirname "${LINK_EXE_PATH}")"
    PGORT_DLL="${MSVC_BIN_DIR}/pgort140.dll"
    PGOMGR_EXE="${MSVC_BIN_DIR}/pgomgr.exe"

    if [[ ! -f "${PGORT_DLL}" ]]; then
        echo "ERROR: Could not locate MSVC PGO runtime pgort140.dll at: ${PGORT_DLL}" >&2
        exit 1
    fi
    if [[ ! -x "${PGOMGR_EXE}" && ! -f "${PGOMGR_EXE}" ]]; then
        echo "ERROR: Could not locate MSVC PGO manager pgomgr.exe at: ${PGOMGR_EXE}" >&2
        exit 1
    fi

    # --------------------------------------------------------------------------
    # PGO Stage 1: Instrumented link of HotSpot jvm.dll (-GL + -LTCG:PGINSTRUMENT)
    # --------------------------------------------------------------------------
    echo "[PGO 1/3] Building Stage 1 instrumented jdk-image (-GL + -LTCG:PGINSTRUMENT) with JOBS=${JOBS}..."
    make CONF_NAME="${CONF_NAME}" JOBS="${JOBS}" GIT= HOTSPOT_VM_DISTRO="${VENDOR_NAME}" \
        EXTRA_LDFLAGS="-LTCG:PGINSTRUMENT -PGD:${PGO_PGD_POSIX}" \
        jdk-image

    if [[ ! -x "${JDK_IMAGE}/bin/java.exe" ]]; then
        echo "ERROR: Expected Stage 1 instrumented launcher at ${JDK_IMAGE}/bin/java.exe" >&2
        exit 1
    fi
    if [[ ! -f "${PGO_PGD_POSIX}" ]]; then
        echo "ERROR: Expected Stage 1 PGO database at ${PGO_PGD_POSIX}" >&2
        exit 1
    fi

    # --------------------------------------------------------------------------
    # PGO Training Phase: Run Minecraft training suite + merge .pgc -> jvm.pgd
    # --------------------------------------------------------------------------
    # Discard any build-time .pgc files (jlink/CDS) while keeping jvm.pgd so the
    # merged profile reflects Minecraft workloads cleanly.
    find "${PGO_DATA_DIR}" -maxdepth 1 -name '*.pgc' -delete

    # Temporarily place pgort140.dll next to Stage 1 jvm.dll (and expose MSVC bin dir
    # + VCPROFILE_PATH to Windows processes) so instrumented java.exe runs cleanly
    # on both WSL2 and MSYS2/Cygwin/Git Bash.
    TEMP_PGORT_DLL="${JDK_IMAGE}/bin/server/pgort140.dll"
    cp "${PGORT_DLL}" "${TEMP_PGORT_DLL}"

    echo "[PGO 2/3] Running Minecraft PGO training suite (scripts/pgo-train.sh)..."
    TRAIN_ARGS=("--jdk" "${JDK_IMAGE}")
    if [[ -n "${PGO_PAPER_JAR}" ]]; then
        TRAIN_ARGS+=("--paper-jar" "${PGO_PAPER_JAR}")
    fi
    (
        export PATH="${MSVC_BIN_DIR}:${PATH}"
        export VCPROFILE_PATH="${WIN_PGO_DIR}"
        if [[ "${HOST_ENV}" == "wsl" ]]; then
            export WSLENV="${WSLENV:+${WSLENV}:}VCPROFILE_PATH:PATH/l"
        fi
        bash "${SCRIPT_DIR}/pgo-train.sh" "${TRAIN_ARGS[@]}"
    )

    rm -f "${TEMP_PGORT_DLL}"
    TEMP_PGORT_DLL=""

    PGC_FILES=()
    while IFS= read -r pgc_file; do
        PGC_FILES+=("${pgc_file}")
    done < <(find "${PGO_DATA_DIR}" -maxdepth 1 -name '*.pgc' | sort)

    if [[ ${#PGC_FILES[@]} -eq 0 ]]; then
        echo "ERROR: No .pgc profile count files were generated in ${PGO_DATA_DIR}!" >&2
        exit 1
    fi
    echo "[pgo] Merging ${#PGC_FILES[@]} .pgc file(s) into ${PGO_PGD_POSIX}..."
    for pgc_file in "${PGC_FILES[@]}"; do
        MSYS2_ARG_CONV_EXCL="*" "${PGOMGR_EXE}" /merge "$(to_win_path "${pgc_file}")" "${WIN_PGD_PATH}"
    done
    MSYS2_ARG_CONV_EXCL="*" "${PGOMGR_EXE}" /summary "${WIN_PGD_PATH}" || true

    # --------------------------------------------------------------------------
    # PGO Stage 2: Optimized relink of HotSpot jvm.dll (-GL + -LTCG:PGOPTIMIZE)
    # Reuses the identical -GL .obj files compiled in Stage 1; CompileJvm.gmk
    # vardeps detects the EXTRA_LDFLAGS change and rebuilds jvm.dll + jdk-image.
    # --------------------------------------------------------------------------
    echo "[PGO 3/3] Relinking & building Stage 2 PGO-optimized '${MAKE_TARGET}' (-GL + -LTCG:PGOPTIMIZE)..."
    make CONF_NAME="${CONF_NAME}" JOBS="${JOBS}" GIT= HOTSPOT_VM_DISTRO="${VENDOR_NAME}" \
        EXTRA_LDFLAGS="-LTCG:PGOPTIMIZE -PGD:${PGO_PGD_POSIX}" \
        ${MAKE_TARGET}

    if [[ -f "${JDK_IMAGE}/bin/server/pgort140.dll" ]]; then
        rm -f "${JDK_IMAGE}/bin/server/pgort140.dll"
    fi
else
    # Pass GIT= to skip slow git-status scans (critical on WSL2 9p mounts).
    echo "[2/3] Building target '${MAKE_TARGET}' with JOBS=${JOBS} (GIT= disabled)..."
    make CONF_NAME="${CONF_NAME}" JOBS="${JOBS}" GIT= HOTSPOT_VM_DISTRO="${VENDOR_NAME}" ${MAKE_TARGET}
fi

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
    RELEASE_TAG="${RELEASE_TAG:-25-stratum}"
fi

mkdir -p "${OUTPUT_DIR}"
OUTPUT_DIR="$(cd "${OUTPUT_DIR}" && pwd)"
BUNDLE_BASE="stratum-vm-${RELEASE_TAG}-windows-x64"
ZIP_PATH="${OUTPUT_DIR}/${BUNDLE_BASE}.zip"
SHA_PATH="${ZIP_PATH}.sha256"

echo "[3/3] Creating Windows release bundle: ${ZIP_PATH}"
STAGE_DIR="$(mktemp -d)"

cp -a "${JDK_IMAGE}" "${STAGE_DIR}/${BUNDLE_BASE}"
rm -f "${ZIP_PATH}" "${SHA_PATH}"

if command -v zip >/dev/null 2>&1; then
    (
        cd "${STAGE_DIR}"
        zip -q -r -9 "${ZIP_PATH}" "${BUNDLE_BASE}"
    )
elif command -v powershell.exe >/dev/null 2>&1; then
    WIN_STAGE="$(to_win_path "${STAGE_DIR}/${BUNDLE_BASE}")"
    WIN_ZIP="$(to_win_path "${ZIP_PATH}")"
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
