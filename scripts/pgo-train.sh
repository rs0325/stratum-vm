#!/usr/bin/env bash
# ==============================================================================
# Stratum VM - Minecraft PGO Training Harness
#
# Portable across Linux x64, WSL2 (both Linux `java` and Windows `java.exe`),
# MSYS2, Cygwin, and Git Bash.
#
# Compiles and executes Stratum's Minecraft-focused microbenchmark & high-load
# stress suites across G1GC, Generational ZGC, server and client profiles, plus
# an optional Paper/Purpur/Folia server quick-sprint (`--paper-jar`).
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

JDK_DIR=""
PAPER_JAR=""
PAPER_SECONDS="${PAPER_SECONDS:-45}"
THREADS=""
BENCHMARKS_DIR="${REPO_ROOT}/benchmarks"

usage() {
    cat <<'EOF'
Usage: scripts/pgo-train.sh --jdk <jdk-image-dir> [options]

Options:
  --jdk PATH             Path to Stage 1 instrumented JDK image (or pass as arg 1)
  --paper-jar PATH       Optional Paper/Purpur/Folia server jar for quick-sprint training
  --paper-seconds N      Max seconds to wait for Paper startup before stopping (default: 45)
  --threads N            Override thread count for HighLoadStressBench (default: auto)
  --benchmarks-dir PATH  Directory containing StratumBench.java & HighLoadStressBench.java
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --jdk)            JDK_DIR="$2"; shift 2 ;;
        --paper-jar)      PAPER_JAR="$2"; shift 2 ;;
        --paper-seconds)  PAPER_SECONDS="$2"; shift 2 ;;
        --threads)        THREADS="$2"; shift 2 ;;
        --benchmarks-dir) BENCHMARKS_DIR="$2"; shift 2 ;;
        -h|--help)        usage; exit 0 ;;
        -*)               echo "ERROR: Unknown option: $1" >&2; usage; exit 1 ;;
        *)
            if [[ -z "${JDK_DIR}" ]]; then
                JDK_DIR="$1"
                shift
            else
                echo "ERROR: Unexpected positional argument: $1" >&2
                usage
                exit 1
            fi
            ;;
    esac
done

if [[ -z "${JDK_DIR}" ]]; then
    JDK_DIR="${JAVA_HOME:-}"
fi

if [[ -z "${JDK_DIR}" || ! -d "${JDK_DIR}" ]]; then
    echo "ERROR: Valid --jdk path is required (got: '${JDK_DIR}')." >&2
    usage
    exit 1
fi

JDK_DIR="$(cd "${JDK_DIR}" && pwd)"
BENCHMARKS_DIR="$(cd "${BENCHMARKS_DIR}" && pwd)"

IS_WIN_JDK=false
LAUNCHER_KIND="Linux launcher"
if [[ -x "${JDK_DIR}/bin/java.exe" && -x "${JDK_DIR}/bin/javac.exe" ]]; then
    IS_WIN_JDK=true
    LAUNCHER_KIND="Windows launcher"
    JAVA="${JDK_DIR}/bin/java.exe"
    JAVAC="${JDK_DIR}/bin/javac.exe"
elif [[ -x "${JDK_DIR}/bin/java" && -x "${JDK_DIR}/bin/javac" ]]; then
    IS_WIN_JDK=false
    LAUNCHER_KIND="Linux launcher"
    JAVA="${JDK_DIR}/bin/java"
    JAVAC="${JDK_DIR}/bin/javac"
else
    echo "ERROR: Could not find executable java & javac launchers under '${JDK_DIR}/bin'." >&2
    exit 1
fi

STRATUM_BENCH_SRC="${BENCHMARKS_DIR}/StratumBench.java"
HIGHLOAD_BENCH_SRC="${BENCHMARKS_DIR}/HighLoadStressBench.java"
if [[ ! -f "${STRATUM_BENCH_SRC}" || ! -f "${HIGHLOAD_BENCH_SRC}" ]]; then
    echo "ERROR: Expected StratumBench.java and HighLoadStressBench.java in '${BENCHMARKS_DIR}'." >&2
    exit 1
fi

if [[ -n "${PAPER_JAR}" ]]; then
    if [[ ! -f "${PAPER_JAR}" ]]; then
        echo "ERROR: --paper-jar file not found: ${PAPER_JAR}" >&2
        exit 1
    fi
    PAPER_JAR="$(cd "$(dirname "${PAPER_JAR}")" && pwd)/$(basename "${PAPER_JAR}")"
fi

if ! [[ "${PAPER_SECONDS}" =~ ^[0-9]+$ ]] || [[ "${PAPER_SECONDS}" -lt 5 ]]; then
    echo "ERROR: --paper-seconds must be an integer >= 5 (got: '${PAPER_SECONDS}')." >&2
    exit 1
fi

if [[ -n "${THREADS}" ]]; then
    if ! [[ "${THREADS}" =~ ^[0-9]+$ ]] || [[ "${THREADS}" -lt 1 ]]; then
        echo "ERROR: --threads must be a positive integer (got: '${THREADS}')." >&2
        exit 1
    fi
fi

to_jvm_path() {
    local p="$1"
    if [[ "${IS_WIN_JDK}" != true ]]; then
        echo "${p}"
        return 0
    fi
    if command -v wslpath >/dev/null 2>&1; then
        wslpath -w "${p}"
    elif command -v cygpath >/dev/null 2>&1; then
        cygpath -w "${p}"
    else
        echo "${p}"
    fi
}

# For Windows JDKs invoked under WSL2, /tmp lives inside the Linux ext4 rootfs
# and is slower or awkward for native Windows binaries; keep the temp workspace
# inside the repository's build/ directory so it sits on a Windows drive.
if [[ "${IS_WIN_JDK}" == true ]]; then
    mkdir -p "${REPO_ROOT}/build"
    WORK_DIR="$(mktemp -d "${REPO_ROOT}/build/.stratum-pgo-train.XXXXXX")"
else
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stratum-pgo-train.XXXXXX")"
fi

cleanup() {
    if [[ -n "${WORK_DIR:-}" && -d "${WORK_DIR}" ]]; then
        rm -rf "${WORK_DIR}"
    fi
}
trap cleanup EXIT

CLASSES_DIR="${WORK_DIR}/classes"
mkdir -p "${CLASSES_DIR}"

JVM_CLASSES_DIR="$(to_jvm_path "${CLASSES_DIR}")"
JVM_STRATUM_SRC="$(to_jvm_path "${STRATUM_BENCH_SRC}")"
JVM_HIGHLOAD_SRC="$(to_jvm_path "${HIGHLOAD_BENCH_SRC}")"

TOTAL_STEPS=5
if [[ -n "${PAPER_JAR}" ]]; then
    TOTAL_STEPS=6
fi

echo "=============================================================================="
echo " Stratum VM - PGO Minecraft Training Suite"
echo "=============================================================================="
echo " JDK image     : ${JDK_DIR} (${LAUNCHER_KIND})"
echo " Benchmarks    : ${BENCHMARKS_DIR}"
echo " Work dir      : ${WORK_DIR}"
echo " Stress threads: ${THREADS:-auto}"
echo " Paper jar     : ${PAPER_JAR:-none}"
echo "=============================================================================="

echo "[pgo-train] Instrumented JDK version:"
"${JAVA}" -version 2>&1

echo ""
echo "[pgo-train] Compiling StratumBench.java and HighLoadStressBench.java..."
"${JAVAC}" -d "${JVM_CLASSES_DIR}" "${JVM_STRATUM_SRC}" "${JVM_HIGHLOAD_SRC}"

echo ""
echo "[pgo-train] [1/${TOTAL_STEPS}] StratumBench (server profile + G1GC)..."
"${JAVA}" -Xms512m -Xmx1G -XX:+UseG1GC -XX:StratumProfile=server \
    -cp "${JVM_CLASSES_DIR}" StratumBench

echo ""
echo "[pgo-train] [2/${TOTAL_STEPS}] StratumBench (server profile + Generational ZGC)..."
"${JAVA}" -Xms512m -Xmx1G -XX:+UseZGC -XX:StratumProfile=server \
    -cp "${JVM_CLASSES_DIR}" StratumBench

echo ""
echo "[pgo-train] [3/${TOTAL_STEPS}] StratumBench (client profile + G1GC)..."
"${JAVA}" -Xms512m -Xmx1G -XX:+UseG1GC -XX:StratumProfile=client \
    -cp "${JVM_CLASSES_DIR}" StratumBench

STRESS_ARGS=()
if [[ -n "${THREADS}" ]]; then
    STRESS_ARGS+=("--threads=${THREADS}")
fi

echo ""
echo "[pgo-train] [4/${TOTAL_STEPS}] HighLoadStressBench (-Xms1G -Xmx1G, server profile + G1GC)..."
"${JAVA}" -Xms1G -Xmx1G -XX:+UseG1GC -XX:StratumProfile=server \
    -cp "${JVM_CLASSES_DIR}" HighLoadStressBench ${STRESS_ARGS[@]+"${STRESS_ARGS[@]}"}

echo ""
echo "[pgo-train] [5/${TOTAL_STEPS}] HighLoadStressBench (-Xms1G -Xmx1G, server profile + Generational ZGC)..."
"${JAVA}" -Xms1G -Xmx1G -XX:+UseZGC -XX:StratumProfile=server \
    -cp "${JVM_CLASSES_DIR}" HighLoadStressBench ${STRESS_ARGS[@]+"${STRESS_ARGS[@]}"}

if [[ -n "${PAPER_JAR}" ]]; then
    echo ""
    echo "[pgo-train] [6/${TOTAL_STEPS}] Paper server quick-sprint (${PAPER_JAR}, max ${PAPER_SECONDS}s)..."
    PAPER_DIR="${WORK_DIR}/paper-run"
    PAPER_LOG="${PAPER_DIR}/paper-train.log"
    PAPER_DONE_FLAG="${PAPER_DIR}/.paper-exited"
    PAPER_PID_FILE="${PAPER_DIR}/.paper.pid"
    mkdir -p "${PAPER_DIR}"

    cat <<'EOF' > "${PAPER_DIR}/eula.txt"
eula=true
EOF

    cat <<'EOF' > "${PAPER_DIR}/server.properties"
online-mode=false
server-port=25599
enable-rcon=false
enable-query=false
view-distance=6
simulation-distance=6
spawn-protection=0
motd=Stratum VM PGO Training
EOF

    JVM_PAPER_JAR="$(to_jvm_path "${PAPER_JAR}")"

    # Pipe graceful 'stop' once Paper finishes booting ("Done (") + 10s of
    # steady-state ticking (or when PAPER_SECONDS expires) so PGO runtimes
    # (libgcov / pgort140.dll) flush profile counters cleanly on process exit.
    (
        waited=0
        seen_done=false
        while [[ ${waited} -lt ${PAPER_SECONDS} ]]; do
            if [[ -f "${PAPER_DONE_FLAG}" ]]; then
                exit 0
            fi
            if [[ -f "${PAPER_LOG}" ]] && grep -q 'Done (' "${PAPER_LOG}" 2>/dev/null; then
                seen_done=true
                sleep 10
                break
            fi
            sleep 1
            waited=$((waited + 1))
        done
        if [[ -f "${PAPER_DONE_FLAG}" ]]; then
            exit 0
        fi
        if [[ "${seen_done}" == true ]]; then
            echo "[pgo-train] Paper boot complete; sending graceful 'stop'..." >&2
        else
            echo "[pgo-train] Paper sprint reached ${PAPER_SECONDS}s limit; sending 'stop'..." >&2
        fi
        printf 'stop\n'
        # Bound shutdown wait to 30s so a wedged server cannot hang PGO training.
        shutdown_waited=0
        while [[ ${shutdown_waited} -lt 30 && ! -f "${PAPER_DONE_FLAG}" ]]; do
            sleep 1
            shutdown_waited=$((shutdown_waited + 1))
        done
        if [[ ! -f "${PAPER_DONE_FLAG}" && -f "${PAPER_PID_FILE}" ]]; then
            echo "[pgo-train] Paper did not stop within 30s; sending SIGTERM..." >&2
            kill -TERM "$(cat "${PAPER_PID_FILE}")" 2>/dev/null || true
        fi
    ) | (
        cd "${PAPER_DIR}"
        rc=0
        "${JAVA}" -Xms1G -Xmx2G -XX:+UseG1GC -XX:StratumProfile=server \
            -jar "${JVM_PAPER_JAR}" --nogui > "${PAPER_LOG}" 2>&1 &
        java_pid=$!
        echo "${java_pid}" > "${PAPER_PID_FILE}"
        wait "${java_pid}" || rc=$?
        touch "${PAPER_DONE_FLAG}"
        exit "${rc}"
    ) || {
        echo "WARNING: Paper quick-sprint exited with non-zero status; last 30 log lines:" >&2
        tail -n 30 "${PAPER_LOG}" >&2 || true
    }

    if [[ -f "${PAPER_LOG}" ]]; then
        grep -E '(Done \(|Stopping server|Closing Server)' "${PAPER_LOG}" || true
    fi
fi

echo ""
echo "=============================================================================="
echo " PGO training workload completed successfully."
echo "=============================================================================="
