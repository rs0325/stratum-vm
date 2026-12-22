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
if [[ -x "${JDK_DIR}/bin/java.exe" && -x "${JDK_DIR}/bin/javac.exe" && -x "${JDK_DIR}/bin/jar.exe" ]]; then
    IS_WIN_JDK=true
    LAUNCHER_KIND="Windows launcher"
    JAVA="${JDK_DIR}/bin/java.exe"
    JAVAC="${JDK_DIR}/bin/javac.exe"
    JAR="${JDK_DIR}/bin/jar.exe"
elif [[ -x "${JDK_DIR}/bin/java" && -x "${JDK_DIR}/bin/javac" && -x "${JDK_DIR}/bin/jar" ]]; then
    IS_WIN_JDK=false
    LAUNCHER_KIND="Linux launcher"
    JAVA="${JDK_DIR}/bin/java"
    JAVAC="${JDK_DIR}/bin/javac"
    JAR="${JDK_DIR}/bin/jar"
else
    echo "ERROR: Could not find executable java, javac, and jar launchers under '${JDK_DIR}/bin'." >&2
    exit 1
fi

STRATUM_BENCH_SRC="${BENCHMARKS_DIR}/StratumBench.java"
HIGHLOAD_BENCH_SRC="${BENCHMARKS_DIR}/HighLoadStressBench.java"
SMOKE_TEST_SRC="${BENCHMARKS_DIR}/StratumSmokeTest.java"
if [[ ! -f "${STRATUM_BENCH_SRC}" || ! -f "${HIGHLOAD_BENCH_SRC}" ]]; then
    echo "ERROR: Expected StratumBench.java and HighLoadStressBench.java in '${BENCHMARKS_DIR}'." >&2
    exit 1
fi
HAS_SMOKE_TEST=false
if [[ -f "${SMOKE_TEST_SRC}" ]]; then
    HAS_SMOKE_TEST=true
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
JVM_SMOKE_SRC=""
if [[ "${HAS_SMOKE_TEST}" == true ]]; then
    JVM_SMOKE_SRC="$(to_jvm_path "${SMOKE_TEST_SRC}")"
fi

TOTAL_STEPS=8
if [[ "${HAS_SMOKE_TEST}" == true ]]; then
    TOTAL_STEPS=9
fi
if [[ -n "${PAPER_JAR}" ]]; then
    TOTAL_STEPS=$((TOTAL_STEPS + 2))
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
if [[ "${HAS_SMOKE_TEST}" == true ]]; then
    echo "[pgo-train] Compiling StratumBench.java, HighLoadStressBench.java, and StratumSmokeTest.java..."
    "${JAVAC}" -encoding UTF-8 -d "${JVM_CLASSES_DIR}" "${JVM_STRATUM_SRC}" "${JVM_HIGHLOAD_SRC}" "${JVM_SMOKE_SRC}"
else
    echo "[pgo-train] Compiling StratumBench.java and HighLoadStressBench.java..."
    "${JAVAC}" -encoding UTF-8 -d "${JVM_CLASSES_DIR}" "${JVM_STRATUM_SRC}" "${JVM_HIGHLOAD_SRC}"
fi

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

echo ""
echo "[pgo-train] [6/${TOTAL_STEPS}] StratumBench (server profile + G1GC + JEP 519 Compact Object Headers)..."
"${JAVA}" -Xms512m -Xmx1G -XX:+UseG1GC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
    -cp "${JVM_CLASSES_DIR}" StratumBench

echo ""
echo "[pgo-train] [7/${TOTAL_STEPS}] HighLoadStressBench (-Xms1G -Xmx1G, server profile + JEP 521 GenShen + JEP 519 COH)..."
"${JAVA}" -Xms1G -Xmx1G -XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
    -cp "${JVM_CLASSES_DIR}" HighLoadStressBench ${STRESS_ARGS[@]+"${STRESS_ARGS[@]}"}

STEP_IDX=8
if [[ "${HAS_SMOKE_TEST}" == true ]]; then
    echo ""
    echo "[pgo-train] [${STEP_IDX}/${TOTAL_STEPS}] StratumSmokeTest (simdsort, AES/CFB8, UTF_8/DataIO, JEP 522 G1 cross-region)..."
    "${JAVA}" -Xms512m -Xmx1G -XX:+UseG1GC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
        -cp "${JVM_CLASSES_DIR}" StratumSmokeTest --mode=core
    "${JAVA}" -Xms512m -Xmx1G -XX:+UseG1GC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
        -cp "${JVM_CLASSES_DIR}" StratumSmokeTest --mode=g1-verify
    STEP_IDX=$((STEP_IDX + 1))
fi

echo ""
echo "[pgo-train] [${STEP_IDX}/${TOTAL_STEPS}] JEP 514/515 AOTCache training round-trip (standard + COH)..."
AOT_JAR_FILE="${WORK_DIR}/pgo-train-aot.jar"
AOT_STD_FILE="${WORK_DIR}/pgo-train-std.aot"
AOT_COH_FILE="${WORK_DIR}/pgo-train-coh.aot"
JVM_AOT_JAR="$(to_jvm_path "${AOT_JAR_FILE}")"
JVM_AOT_STD="$(to_jvm_path "${AOT_STD_FILE}")"
JVM_AOT_COH="$(to_jvm_path "${AOT_COH_FILE}")"
"${JAR}" cf "${JVM_AOT_JAR}" -C "${JVM_CLASSES_DIR}" .
AOT_MAIN_CLASS="StratumBench"
AOT_MAIN_ARGS=()
if [[ "${HAS_SMOKE_TEST}" == true ]]; then
    AOT_MAIN_CLASS="StratumSmokeTest"
    AOT_MAIN_ARGS=("--mode=aot")
fi
"${JAVA}" -Xms256m -Xmx512m -XX:+UseG1GC -XX:StratumProfile=server -XX:AOTCacheOutput="${JVM_AOT_STD}" \
    -cp "${JVM_AOT_JAR}" "${AOT_MAIN_CLASS}" ${AOT_MAIN_ARGS[@]+"${AOT_MAIN_ARGS[@]}"}
"${JAVA}" -Xms256m -Xmx512m -XX:+UseG1GC -XX:StratumProfile=server -XX:AOTCache="${JVM_AOT_STD}" \
    -cp "${JVM_AOT_JAR}" "${AOT_MAIN_CLASS}" ${AOT_MAIN_ARGS[@]+"${AOT_MAIN_ARGS[@]}"}
"${JAVA}" -Xms256m -Xmx512m -XX:+UseG1GC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server -XX:AOTCacheOutput="${JVM_AOT_COH}" \
    -cp "${JVM_AOT_JAR}" "${AOT_MAIN_CLASS}" ${AOT_MAIN_ARGS[@]+"${AOT_MAIN_ARGS[@]}"}
"${JAVA}" -Xms256m -Xmx512m -XX:+UseG1GC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server -XX:AOTCache="${JVM_AOT_COH}" \
    -cp "${JVM_AOT_JAR}" "${AOT_MAIN_CLASS}" ${AOT_MAIN_ARGS[@]+"${AOT_MAIN_ARGS[@]}"}
rm -f "${AOT_STD_FILE}" "${AOT_COH_FILE}" "${AOT_JAR_FILE}"
STEP_IDX=$((STEP_IDX + 1))

if [[ -n "${PAPER_JAR}" ]]; then
    run_paper_sprint() {
        local step_num="$1"
        local label="$2"
        shift 2
        local gc_flags=("$@")

        echo ""
        echo "[pgo-train] [${step_num}/${TOTAL_STEPS}] Paper server quick-sprint [${label}] (${PAPER_JAR}, max ${PAPER_SECONDS}s)..."
        local paper_dir="${WORK_DIR}/paper-run-${label}"
        local paper_log="${paper_dir}/paper-train.log"
        local paper_done="${paper_dir}/.paper-exited"
        local paper_pid="${paper_dir}/.paper.pid"
        mkdir -p "${paper_dir}"

        echo "eula=true" > "${paper_dir}/eula.txt"
        cat <<'EOF' > "${paper_dir}/server.properties"
online-mode=false
server-port=25599
enable-rcon=false
enable-query=false
view-distance=6
simulation-distance=6
spawn-protection=0
motd=Stratum VM PGO Training
EOF

        local jvm_paper_jar
        jvm_paper_jar="$(to_jvm_path "${PAPER_JAR}")"

        (
            waited=0
            seen_done=false
            while [[ ${waited} -lt ${PAPER_SECONDS} ]]; do
                if [[ -f "${paper_done}" ]]; then
                    exit 0
                fi
                if [[ -f "${paper_log}" ]] && grep -q 'Done (' "${paper_log}" 2>/dev/null; then
                    seen_done=true
                    sleep 10
                    break
                fi
                sleep 1
                waited=$((waited + 1))
            done
            if [[ -f "${paper_done}" ]]; then
                exit 0
            fi
            if [[ "${seen_done}" == true ]]; then
                echo "[pgo-train] Paper [${label}] boot complete; sending graceful 'stop'..." >&2
            else
                echo "[pgo-train] Paper [${label}] reached ${PAPER_SECONDS}s limit; sending 'stop'..." >&2
            fi
            printf 'stop\n'
            shutdown_waited=0
            while [[ ${shutdown_waited} -lt 30 && ! -f "${paper_done}" ]]; do
                sleep 1
                shutdown_waited=$((shutdown_waited + 1))
            done
            if [[ ! -f "${paper_done}" && -f "${paper_pid}" ]]; then
                echo "[pgo-train] Paper [${label}] did not stop within 30s; sending SIGTERM..." >&2
                kill -TERM "$(cat "${paper_pid}")" 2>/dev/null || true
            fi
        ) | (
            cd "${paper_dir}"
            rc=0
            "${JAVA}" -Xms1G -Xmx2G "${gc_flags[@]}" -XX:StratumProfile=server \
                -jar "${jvm_paper_jar}" --nogui > "${paper_log}" 2>&1 &
            java_pid=$!
            echo "${java_pid}" > "${paper_pid}"
            wait "${java_pid}" || rc=$?
            touch "${paper_done}"
            exit "${rc}"
        ) || {
            echo "WARNING: Paper [${label}] quick-sprint exited with non-zero status; last 30 log lines:" >&2
            tail -n 30 "${paper_log}" >&2 || true
        }

        if [[ -f "${paper_log}" ]]; then
            grep -E '(Done \(|Stopping server|Closing Server)' "${paper_log}" || true
        fi
    }

    run_paper_sprint "${STEP_IDX}" "g1" -XX:+UseG1GC
    run_paper_sprint "$((STEP_IDX + 1))" "genshen" -XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational
fi

echo ""
echo "=============================================================================="
echo " PGO training workload completed successfully."
echo "=============================================================================="
