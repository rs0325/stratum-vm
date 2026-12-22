#!/usr/bin/env bash
# ==============================================================================
# Stratum VM 25 — Ephemeral Google Cloud Clean Benchmark Harness
#
# Provisions a dedicated, isolated Google Cloud Compute Engine VM, runs Stratum
# VM 25 vs Eclipse Temurin 25 LTS benchmarks (micro, multi-threaded stress, and
# real PaperMC heavy 1,024-chunk server workloads) free from local desktop
# interference, downloads all raw logs & summary reports, and ALWAYS deletes the
# VM on exit (unless --keep-vm is explicitly specified).
#
# Quick start:
#   bash scripts/gcp-bench.sh \
#     --project <YOUR_GCP_PROJECT_ID> \
#     --zone asia-east1-a \
#     --machine-type c3d-standard-8 \
#     --spot \
#     --suite all
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ -d "$HOME/.local/google-cloud-sdk/bin" ]; then
  export PATH="$HOME/.local/google-cloud-sdk/bin:$PATH"
fi
if [ -d "$HOME/google-cloud-sdk/bin" ]; then
  export PATH="$HOME/google-cloud-sdk/bin:$PATH"
fi

# ---- Defaults ----
GCP_PROJECT="${GCP_PROJECT:-}"
GCP_ZONE="${GCP_ZONE:-asia-east1-a}"
MACHINE_TYPE="${MACHINE_TYPE:-c3d-standard-8}"
PROVISIONING_MODEL="SPOT"      # SPOT (default, ~60-75% cheaper) or STANDARD
BOOT_DISK_TYPE=""              # Auto-selected per machine family if empty
BOOT_DISK_SIZE_GB=""           # Auto-selected (60GB bench / 120GB source build)
SUITE="all"                    # all | micro | stress | paper
HEAPS="4G 8G"                  # Heaps tested in PaperMC heavy benchmark
PAPER_VERSION="${PAPER_VERSION:-1.21.4}"
PAPER_TICKS="600"              # Measurement ticks per PaperMC run (30s @ 20TPS)
STRATUM_DIR=""                 # Local JDK image dir (default: build/linux-x86_64-server-release/images/jdk)
STRATUM_TAR=""                 # Local .tar.gz of Stratum JDK image
STRATUM_URL=""                 # Remote URL to Stratum JDK .tar.gz (e.g. GitHub Release)
BUILD_FROM_SOURCE="0"          # 1 = clone & build Stratum VM on the GCP VM
BUILD_LTO="0"                  # 1 = enable LTO when --build-from-source
BUILD_PGO="0"                  # 1 = enable PGO when --build-from-source
GIT_REF="stratum-25"
OUT_DIR=""
KEEP_VM="0"
DRY_RUN="0"
VM_NAME="stratum25-bench-$(date -u +%Y%m%d-%H%M%S)-$$"
VM_CREATED="0"

usage() {
  cat <<'EOF'
Usage: scripts/gcp-bench.sh [options]

Options:
  --project <id>           GCP Project ID (default: active gcloud config project)
  --zone <zone>            GCP Zone (default: asia-east1-a; C3D available in asia-east1/asia-southeast1/us-central1)
  --machine-type <type>    Compute Engine machine type (default: c3d-standard-8)
  --spot                   Use Spot VM provisioning (default)
  --on-demand              Use Standard (on-demand) VM provisioning
  --boot-disk-type <type>  Override boot disk type (auto: hyperdisk-balanced for c3/c4/n4, pd-ssd otherwise)
  --boot-disk-size <gb>    Boot disk size in GB (default: 60, or 120 with --build-from-source)
  --suite <name>           Benchmark suite: all | micro | stress | paper (default: all)
  --heaps "<list>"         Space-separated heap sizes for PaperMC (default: "4G 8G")
  --paper-version <ver>    PaperMC version (default: 1.21.4, or PAPER_VERSION env)
  --paper-ticks <n>        Measurement ticks per PaperMC run (default: 600)
  --stratum-dir <path>     Upload local Linux x64 JDK image directory
  --stratum-tar <path>     Upload pre-packaged Linux x64 Stratum JDK .tar.gz
  --stratum-url <url>      Download Stratum JDK .tar.gz directly on VM (e.g. GitHub Release asset)
  --build-from-source      Clone & compile Stratum VM directly on the GCP VM
  --git-ref <ref>          Branch/tag to build with --build-from-source (default: stratum-25)
  --lto                    Pass --lto to scripts/build-linux.sh (with --build-from-source)
  --pgo                    Pass --pgo to scripts/build-linux.sh (with --build-from-source)
  --out-dir <dir>          Local output directory for logs & summary
  --keep-vm                Do NOT auto-delete the VM on exit (for debugging)
  --dry-run                Validate configuration & print gcloud commands without creating a VM
  -h, --help               Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --project) GCP_PROJECT="$2"; shift 2 ;;
    --zone) GCP_ZONE="$2"; shift 2 ;;
    --machine-type) MACHINE_TYPE="$2"; shift 2 ;;
    --spot) PROVISIONING_MODEL="SPOT"; shift ;;
    --on-demand) PROVISIONING_MODEL="STANDARD"; shift ;;
    --boot-disk-type) BOOT_DISK_TYPE="$2"; shift 2 ;;
    --boot-disk-size) BOOT_DISK_SIZE_GB="$2"; shift 2 ;;
    --suite) SUITE="$2"; shift 2 ;;
    --heaps) HEAPS="$2"; shift 2 ;;
    --paper-version) PAPER_VERSION="$2"; shift 2 ;;
    --paper-ticks) PAPER_TICKS="$2"; shift 2 ;;
    --stratum-dir) STRATUM_DIR="$2"; shift 2 ;;
    --stratum-tar) STRATUM_TAR="$2"; shift 2 ;;
    --stratum-url) STRATUM_URL="$2"; shift 2 ;;
    --build-from-source) BUILD_FROM_SOURCE="1"; shift ;;
    --git-ref) GIT_REF="$2"; shift 2 ;;
    --lto) BUILD_LTO="1"; shift ;;
    --pgo) BUILD_PGO="1"; shift ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --keep-vm) KEEP_VM="1"; shift ;;
    --dry-run) DRY_RUN="1"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown option: $1" >&2; usage; exit 2 ;;
  esac
done

case "$SUITE" in
  all|micro|stress|paper) ;;
  *) echo "ERROR: Invalid --suite '$SUITE' (expected: all|micro|stress|paper)" >&2; exit 2 ;;
esac

if ! command -v gcloud >/dev/null 2>&1; then
  echo "ERROR: 'gcloud' CLI not found on PATH." >&2
  echo "Install Google Cloud CLI or add ~/.local/google-cloud-sdk/bin to PATH." >&2
  exit 1
fi

if [ -z "$GCP_PROJECT" ]; then
  GCP_PROJECT="$(gcloud config get-value project 2>/dev/null || true)"
fi
if [ -z "$GCP_PROJECT" ] || [ "$GCP_PROJECT" = "(unset)" ]; then
  if [ "$DRY_RUN" = "1" ]; then
    GCP_PROJECT="<YOUR_GCP_PROJECT_ID>"
  else
    echo "ERROR: No GCP project configured. Pass --project <id> or run: gcloud config set project <id>" >&2
    exit 1
  fi
fi

if [ -z "$BOOT_DISK_TYPE" ]; then
  case "$MACHINE_TYPE" in
    c3-*|c3d-*|c4-*|n4-*|m3-*|h3-*)
      BOOT_DISK_TYPE="hyperdisk-balanced"
      ;;
    *)
      BOOT_DISK_TYPE="pd-ssd"
      ;;
  esac
fi

if [ -z "$BOOT_DISK_SIZE_GB" ]; then
  if [ "$BUILD_FROM_SOURCE" = "1" ]; then
    BOOT_DISK_SIZE_GB="120"
  else
    BOOT_DISK_SIZE_GB="60"
  fi
fi

if [ "$BUILD_FROM_SOURCE" = "0" ] && [ -z "$STRATUM_TAR" ] && [ -z "$STRATUM_URL" ] && [ -z "$STRATUM_DIR" ]; then
  DEFAULT_JDK_DIR="$REPO_ROOT/build/linux-x86_64-server-release/images/jdk"
  if [ -x "$DEFAULT_JDK_DIR/bin/java" ]; then
    STRATUM_DIR="$DEFAULT_JDK_DIR"
  else
    echo "ERROR: No Stratum Linux x64 JDK found at $DEFAULT_JDK_DIR." >&2
    echo "Pass --stratum-dir, --stratum-tar, --stratum-url, or --build-from-source." >&2
    exit 1
  fi
fi

if [ -z "$OUT_DIR" ]; then
  OUT_DIR="$REPO_ROOT/build/gcp-bench/$(date -u +%Y%m%d-%H%M%S)-${MACHINE_TYPE}"
fi

# Cleanup trap guarantees zero leaked GCP instances
TMP_STAGE="$(mktemp -d)"
cleanup() {
  local rc=$?
  rm -rf "$TMP_STAGE" || true
  if [ "$VM_CREATED" = "1" ] && [ "$KEEP_VM" = "0" ]; then
    echo ""
    echo "[gcp-bench] Cleaning up ephemeral VM '$VM_NAME' in '$GCP_ZONE'..."
    if ! gcloud compute instances delete "$VM_NAME" \
        --project="$GCP_PROJECT" \
        --zone="$GCP_ZONE" \
        --quiet; then
      echo "WARNING: Failed to delete VM '$VM_NAME'. Delete manually:" >&2
      echo "  gcloud compute instances delete $VM_NAME --project=$GCP_PROJECT --zone=$GCP_ZONE --quiet" >&2
    else
      echo "[gcp-bench] VM '$VM_NAME' deleted."
    fi
  elif [ "$VM_CREATED" = "1" ] && [ "$KEEP_VM" = "1" ]; then
    echo ""
    echo "[gcp-bench] --keep-vm set. Remember to delete the VM when finished:"
    echo "  gcloud compute instances delete $VM_NAME --project=$GCP_PROJECT --zone=$GCP_ZONE --quiet"
  fi
  exit "$rc"
}
trap cleanup EXIT INT TERM

echo "========================================================================"
echo " Stratum VM 25 — Ephemeral Google Cloud Benchmark Runner"
echo "========================================================================"
echo " Project:        $GCP_PROJECT"
echo " Zone:           $GCP_ZONE"
echo " VM Name:        $VM_NAME"
echo " Machine Type:   $MACHINE_TYPE ($PROVISIONING_MODEL)"
echo " Boot Disk:      ${BOOT_DISK_SIZE_GB}GB ($BOOT_DISK_TYPE)"
echo " Suite:          $SUITE (PaperMC $PAPER_VERSION, heaps: $HEAPS, ticks: $PAPER_TICKS)"
if [ "$BUILD_FROM_SOURCE" = "1" ]; then
  echo " Stratum Source: Build from git ($GIT_REF, LTO=$BUILD_LTO, PGO=$BUILD_PGO)"
elif [ -n "$STRATUM_URL" ]; then
  echo " Stratum Source: URL ($STRATUM_URL)"
elif [ -n "$STRATUM_TAR" ]; then
  echo " Stratum Source: Local tarball ($STRATUM_TAR)"
else
  echo " Stratum Source: Local JDK dir ($STRATUM_DIR)"
fi
echo " Output Dir:     $OUT_DIR"
echo "========================================================================"

CREATE_ARGS=(
  compute instances create "$VM_NAME"
  --project="$GCP_PROJECT"
  --zone="$GCP_ZONE"
  --machine-type="$MACHINE_TYPE"
  --image-family="ubuntu-2404-lts-amd64"
  --image-project="ubuntu-os-cloud"
  --boot-disk-type="$BOOT_DISK_TYPE"
  --boot-disk-size="${BOOT_DISK_SIZE_GB}GB"
  --boot-disk-auto-delete
  --metadata="enable-oslogin=FALSE"
  --labels="purpose=stratum-vm-25-bench"
)
if [ "$PROVISIONING_MODEL" = "SPOT" ]; then
  CREATE_ARGS+=(--provisioning-model=SPOT --instance-termination-action=DELETE)
fi

if [ "$DRY_RUN" = "1" ]; then
  echo "[dry-run] Would execute:"
  printf '  gcloud'
  printf ' %q' "${CREATE_ARGS[@]}"
  printf '\n'
  exit 0
fi

ACTIVE_ACCOUNT="$(gcloud auth list --filter=status:ACTIVE --format='value(account)' 2>/dev/null || true)"
if [ -z "$ACTIVE_ACCOUNT" ]; then
  echo "ERROR: Not authenticated with gcloud. Run: gcloud auth login" >&2
  exit 1
fi
echo "[gcp-bench] Authenticated as: $ACTIVE_ACCOUNT"

UPLOAD_TAR=""
if [ -n "$STRATUM_TAR" ]; then
  UPLOAD_TAR="$STRATUM_TAR"
elif [ -n "$STRATUM_DIR" ]; then
  UPLOAD_TAR="$TMP_STAGE/stratum-jdk-linux-x64.tar.gz"
  echo "[gcp-bench] Packaging local Stratum JDK image from $STRATUM_DIR (excluding *.debuginfo)..."
  tar --exclude='*.debuginfo' --exclude='demo' -C "$(dirname "$STRATUM_DIR")" -czf "$UPLOAD_TAR" "$(basename "$STRATUM_DIR")"
  ls -lh "$UPLOAD_TAR"
fi

REMOTE_SCRIPT="$TMP_STAGE/remote-bench.sh"
cat > "$REMOTE_SCRIPT" <<'REMOTE_EOF'
#!/usr/bin/env bash
set -euo pipefail

SUITE="${SUITE:-all}"
HEAPS="${HEAPS:-4G 8G}"
PAPER_VERSION="${PAPER_VERSION:-1.21.4}"
PAPER_TICKS="${PAPER_TICKS:-600}"
STRATUM_URL="${STRATUM_URL:-}"
BUILD_FROM_SOURCE="${BUILD_FROM_SOURCE:-0}"
BUILD_LTO="${BUILD_LTO:-0}"
BUILD_PGO="${BUILD_PGO:-0}"
GIT_REF="${GIT_REF:-stratum-25}"

WORK="/var/tmp/stratum-bench"
RESULTS="$WORK/results"
mkdir -p "$WORK" "$RESULTS"
cd "$WORK"

log() { echo "[remote $(date -u +%H:%M:%S)] $*"; }

log "Stopping background apt/unattended timers for low-noise benchmarking..."
sudo systemctl stop unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true

log "Capturing host hardware metadata..."
{
  echo "=== Timestamp (UTC) ==="
  date -u
  echo ""
  echo "=== Kernel & OS ==="
  uname -a
  cat /etc/os-release
  echo ""
  echo "=== CPU ==="
  lscpu
  echo ""
  echo "=== Memory ==="
  free -h
  echo ""
  echo "=== Transparent Huge Pages ==="
  cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
  cat /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null || true
  echo ""
  echo "=== Clocksource ==="
  cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null || true
  echo ""
  echo "=== Disk ==="
  df -h "$WORK"
} > "$RESULTS/hardware.txt"

log "Installing baseline tools (curl, jq, python3, tar, gzip)..."
sudo apt-get update -qq
sudo apt-get install -y -qq curl jq python3 tar gzip ca-certificates >/dev/null

# 1. Install Eclipse Temurin 25 LTS baseline (Boot JDK + comparison baseline)
TEMURIN_HOME="$WORK/temurin-25"
if [ ! -x "$TEMURIN_HOME/bin/java" ]; then
  log "Downloading Eclipse Temurin 25 LTS Linux x64..."
  curl -fSL "https://api.adoptium.net/v3/binary/latest/25/ga/linux/x64/jdk/hotspot/normal/eclipse" -o "$WORK/temurin25.tar.gz"
  mkdir -p "$TEMURIN_HOME"
  tar -xzf "$WORK/temurin25.tar.gz" --strip-components=1 -C "$TEMURIN_HOME"
  rm -f "$WORK/temurin25.tar.gz"
fi

# 2. Prepare Stratum VM 25 Linux x64
STRATUM_HOME="$WORK/stratum-25"
if [ "$BUILD_FROM_SOURCE" = "1" ]; then
  log "Installing OpenJDK build dependencies..."
  sudo apt-get install -y -qq autoconf build-essential zip unzip file libx11-dev libxext-dev libxrender-dev libxrandr-dev libxtst-dev libxt-dev libcups2-dev libfontconfig1-dev libasound2-dev ccache git >/dev/null
  rm -rf "$WORK/stratum-src"
  git clone --depth 1 --branch "$GIT_REF" https://github.com/rs0325/stratum-vm.git "$WORK/stratum-src"
  cd "$WORK/stratum-src"
  BUILD_FLAGS=(--boot-jdk "$TEMURIN_HOME" --no-bundle)
  [ "$BUILD_LTO" = "1" ] && BUILD_FLAGS+=(--lto)
  [ "$BUILD_PGO" = "1" ] && BUILD_FLAGS+=(--pgo)
  bash scripts/build-linux.sh "${BUILD_FLAGS[@]}" 2>&1 | tee "$RESULTS/build-stratum.log"
  ln -sfn "$WORK/stratum-src/build/linux-x86_64-server-release/images/jdk" "$STRATUM_HOME"
  cd "$WORK"
elif [ -n "$STRATUM_URL" ]; then
  log "Downloading Stratum VM 25 from $STRATUM_URL..."
  curl -fSL "$STRATUM_URL" -o "$WORK/stratum.tar.gz"
  mkdir -p "$STRATUM_HOME"
  tar -xzf "$WORK/stratum.tar.gz" --strip-components=1 -C "$STRATUM_HOME"
  rm -f "$WORK/stratum.tar.gz"
elif [ -f "$HOME/stratum-jdk-linux-x64.tar.gz" ]; then
  log "Extracting uploaded Stratum VM 25 tarball..."
  mkdir -p "$STRATUM_HOME"
  tar -xzf "$HOME/stratum-jdk-linux-x64.tar.gz" --strip-components=1 -C "$STRATUM_HOME"
else
  echo "ERROR: No Stratum VM 25 archive or build mode found!" >&2
  exit 1
fi

log "Verifying JVM versions..."
{
  echo "--- Temurin 25 ---"
  "$TEMURIN_HOME/bin/java" -version 2>&1
  echo ""
  echo "--- Stratum VM 25 ---"
  "$STRATUM_HOME/bin/java" -version 2>&1
} | tee "$RESULTS/versions.txt"

NPROCS="$(nproc)"
mkdir -p "$WORK/classes"

if [ -f "$HOME/benchmarks/StratumBench.java" ]; then
  "$TEMURIN_HOME/bin/javac" -d "$WORK/classes" "$HOME/benchmarks/StratumBench.java"
fi
if [ -f "$HOME/benchmarks/HighLoadStressBench.java" ]; then
  "$TEMURIN_HOME/bin/javac" -d "$WORK/classes" "$HOME/benchmarks/HighLoadStressBench.java"
fi

# ---- Suite 1: Microbenchmarks ----
if [ "$SUITE" = "all" ] || [ "$SUITE" = "micro" ]; then
  log "Running StratumBench (Temurin 25 vs Stratum VM 25)..."
  "$TEMURIN_HOME/bin/java" -Xms2G -Xmx2G -XX:+UseZGC -cp "$WORK/classes" StratumBench \
    | tee "$RESULTS/micro-temurin-zgc.txt"
  "$STRATUM_HOME/bin/java" -Xms2G -Xmx2G -XX:StratumProfile=server -XX:+UseZGC -cp "$WORK/classes" StratumBench \
    | tee "$RESULTS/micro-stratum-zgc.txt"
fi

# ---- Suite 2: Multi-threaded High-Load Stress ----
if [ "$SUITE" = "all" ] || [ "$SUITE" = "stress" ]; then
  log "Running HighLoadStressBench (${NPROCS} threads)..."
  "$TEMURIN_HOME/bin/java" -Xms4G -Xmx4G -XX:+UseG1GC -cp "$WORK/classes" HighLoadStressBench --threads="$NPROCS" \
    | tee "$RESULTS/stress-temurin-g1.txt"
  "$TEMURIN_HOME/bin/java" -Xms4G -Xmx4G -XX:+UseZGC -cp "$WORK/classes" HighLoadStressBench --threads="$NPROCS" \
    | tee "$RESULTS/stress-temurin-zgc.txt"
  "$STRATUM_HOME/bin/java" -Xms4G -Xmx4G -XX:StratumProfile=server -XX:+UseG1GC -cp "$WORK/classes" HighLoadStressBench --threads="$NPROCS" \
    | tee "$RESULTS/stress-stratum-g1.txt"
  "$STRATUM_HOME/bin/java" -Xms4G -Xmx4G -XX:StratumProfile=server -XX:+UseG1GC -XX:+UseCompactObjectHeaders -cp "$WORK/classes" HighLoadStressBench --threads="$NPROCS" \
    | tee "$RESULTS/stress-stratum-g1-coh.txt"
  "$STRATUM_HOME/bin/java" -Xms4G -Xmx4G -XX:StratumProfile=server -XX:+UseZGC -XX:+UseCompactObjectHeaders -cp "$WORK/classes" HighLoadStressBench --threads="$NPROCS" \
    | tee "$RESULTS/stress-stratum-zgc-coh.txt"
  "$STRATUM_HOME/bin/java" -Xms4G -Xmx4G -XX:StratumProfile=server -XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:+UseCompactObjectHeaders -cp "$WORK/classes" HighLoadStressBench --threads="$NPROCS" \
    | tee "$RESULTS/stress-stratum-genshen-coh.txt"
fi

# ---- Suite 3: Real PaperMC Heavy 1,024-Chunk Server Benchmark ----
if [ "$SUITE" = "all" ] || [ "$SUITE" = "paper" ]; then
  PAPER_JAR="$WORK/paper-${PAPER_VERSION}.jar"
  if [ ! -f "$PAPER_JAR" ]; then
    log "Downloading latest PaperMC ${PAPER_VERSION} via Fill v3 API..."
    PAPER_URL="$(curl -fsSL "https://fill.papermc.io/v3/projects/paper/versions/${PAPER_VERSION}/builds/latest" | jq -r '.downloads["server:default"].url')"
    curl -fSL "$PAPER_URL" -o "$PAPER_JAR"
  fi

  BASE_WORLD="$WORK/paper-world-seed"
  if [ ! -d "$BASE_WORLD/world" ]; then
    log "Initializing deterministic PaperMC ${PAPER_VERSION} world (seed=424242, 1,024 forceloaded chunks)..."
    mkdir -p "$BASE_WORLD/world/datapacks/stratum_stress/data/stratum/function"
    mkdir -p "$BASE_WORLD/world/datapacks/stratum_stress/data/minecraft/tags/function"
    echo "eula=true" > "$BASE_WORLD/eula.txt"
    cat > "$BASE_WORLD/server.properties" <<'PROPS'
level-seed=424242
online-mode=false
view-distance=16
simulation-distance=12
motd=Stratum VM 25 GCP Benchmark
spawn-protection=0
max-tick-time=-1
allow-nether=false
PROPS
    cat > "$BASE_WORLD/world/datapacks/stratum_stress/pack.mcmeta" <<'PACK'
{"pack":{"pack_format":61,"description":"Stratum VM Heavy Tick Stress Datapack"}}
PACK
    cat > "$BASE_WORLD/world/datapacks/stratum_stress/data/minecraft/tags/function/tick.json" <<'TAG'
{"values":["stratum:heavy_tick"]}
TAG
    cat > "$BASE_WORLD/world/datapacks/stratum_stress/data/stratum/function/heavy_tick.mcfunction" <<'MCFN'
execute as @e[type=armor_stand] at @s run tp @s ~ ~ ~ ~15 ~
execute as @e[type=armor_stand] run data modify entity @s CustomName set value '{"text":"StratumStressTick"}'
execute as @e[type=villager] at @s run particle crit ~ ~1 ~ 0.2 0.2 0.2 0.01 1
MCFN
    python3 - "$TEMURIN_HOME/bin/java" "$PAPER_JAR" "$BASE_WORLD" <<'PYINIT'
import subprocess, sys, time
java_bin, jar, cwd = sys.argv[1], sys.argv[2], sys.argv[3]
p = subprocess.Popen(
    [java_bin, "-Xms4G", "-Xmx4G", "-jar", jar, "--nogui"],
    cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1
)
done = False
for line in p.stdout:
    if "Done (" in line and not done:
        done = True
        cmds = [
            "gamerule doDaylightCycle false",
            "gamerule doWeatherCycle false",
            "gamerule randomTickSpeed 60",
            "forceload add -256 -256 -1 -1",
            "forceload add 0 -256 255 -1",
            "forceload add -256 0 -1 255",
            "forceload add 0 0 255 255",
        ]
        for i in range(200):
            x = -120 + (i % 20) * 12
            z = -120 + (i // 20) * 12
            cmds.append(f"summon armor_stand {x} 100 {z} {{NoGravity:1b,Invulnerable:1b}}")
        for i in range(120):
            x = -100 + (i % 15) * 14
            z = -100 + (i // 15) * 14
            cmds.append(f"summon villager {x} 100 {z} {{NoAI:0b,Invulnerable:1b}}")
        cmds.append("save-all")
        cmds.append("stop")
        for c in cmds:
            p.stdin.write(c + "\n")
            p.stdin.flush()
            time.sleep(0.02)
p.wait(timeout=300)
if p.returncode != 0:
    sys.exit(p.returncode)
PYINIT
  fi

  run_paper_case() {
    local label="$1"
    local java_bin="$2"
    local heap="$3"
    shift 3
    local extra_flags=("$@")
    local run_dir="$WORK/run-${label}"
    rm -rf "$run_dir"
    cp -a "$BASE_WORLD" "$run_dir"
    log "Running PaperMC ${PAPER_VERSION} [$label] heap=$heap flags=(${extra_flags[*]})..."
    python3 - "$java_bin" "$PAPER_JAR" "$run_dir" "$heap" "$PAPER_TICKS" "$RESULTS/paper-${label}.log" "$RESULTS/paper-${label}-gc.log" "${extra_flags[@]}" <<'PYBENCH'
import subprocess, sys, time, re, statistics, threading

java_bin, jar, cwd, heap = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
measure_ticks = int(sys.argv[5])
out_log, gc_log = sys.argv[6], sys.argv[7]
extra_flags = sys.argv[8:]

cmd = [
    java_bin,
    f"-Xms{heap}", f"-Xmx{heap}",
    f"-Xlog:gc*:file={gc_log}:time,uptime,level,tags",
    *extra_flags,
    "-jar", jar, "--nogui",
]

t_start = time.monotonic()
boot_sec = 0.0
mspt_samples = []
ansi_re = re.compile(r"\x1b\[[0-9;]*m")

p = subprocess.Popen(
    cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1
)

def drive_console():
    time.sleep(10.0)
    polls = max(10, measure_ticks // 20)
    for _ in range(polls):
        if p.poll() is not None:
            return
        try:
            p.stdin.write("mspt\n")
            p.stdin.flush()
        except OSError:
            return
        time.sleep(1.0)
    try:
        p.stdin.write("stop\n")
        p.stdin.flush()
    except OSError:
        pass

with open(out_log, "w", encoding="utf-8") as lf:
    ready = False
    expect_mspt_next = False
    for raw_line in p.stdout:
        lf.write(raw_line)
        line = ansi_re.sub("", raw_line)
        if not ready and "Done (" in line:
            ready = True
            boot_sec = time.monotonic() - t_start
            threading.Thread(target=drive_console, daemon=True).start()
        if "Server tick times (avg/min/max) from last" in line:
            m = re.search(r"from last [^:]+:\s*([0-9.]+)/([0-9.]+)/([0-9.]+)", line)
            if m:
                mspt_samples.append((float(m.group(1)), float(m.group(2)), float(m.group(3))))
            else:
                expect_mspt_next = True
        elif expect_mspt_next:
            m = re.search(r"([0-9.]+)/([0-9.]+)/([0-9.]+)", line)
            if m:
                mspt_samples.append((float(m.group(1)), float(m.group(2)), float(m.group(3))))
                expect_mspt_next = False

p.wait(timeout=300)

pauses = []
with open(gc_log, "r", encoding="utf-8", errors="ignore") as gf:
    for line in gf:
        m = re.search(r"Pause[^\n]*?([0-9]+\.[0-9]+)ms", line)
        if m:
            pauses.append(float(m.group(1)))

pauses_sorted = sorted(pauses)
def pct(arr, q):
    if not arr: return 0.0
    idx = min(len(arr)-1, int(len(arr)*q))
    return arr[idx]

avg_mspt = statistics.mean([x[0] for x in mspt_samples]) if mspt_samples else 0.0
max_mspt = max([x[2] for x in mspt_samples]) if mspt_samples else 0.0

summary = (
    f"boot_s={boot_sec:.2f} | samples={len(mspt_samples)} | "
    f"mspt_5s_avg={avg_mspt:.2f}ms | mspt_peak_max={max_mspt:.2f}ms | "
    f"gc_pauses={len(pauses)} | gc_avg={statistics.mean(pauses) if pauses else 0.0:.3f}ms | "
    f"gc_p99={pct(pauses_sorted, 0.99):.3f}ms | gc_max={max(pauses) if pauses else 0.0:.3f}ms"
)
print(f"[RESULT] {out_log}: {summary}")
with open(out_log + ".summary", "w", encoding="utf-8") as sf:
    sf.write(summary + "\n")
PYBENCH
    rm -rf "$run_dir"
  }

  for H in $HEAPS; do
    run_paper_case "temurin-g1-${H}"          "$TEMURIN_HOME/bin/java" "$H" -XX:+UseG1GC
    run_paper_case "temurin-zgc-${H}"         "$TEMURIN_HOME/bin/java" "$H" -XX:+UseZGC
    run_paper_case "stratum-g1-${H}"          "$STRATUM_HOME/bin/java" "$H" -XX:StratumProfile=server -XX:+UseG1GC
    run_paper_case "stratum-g1-coh-${H}"      "$STRATUM_HOME/bin/java" "$H" -XX:StratumProfile=server -XX:+UseG1GC -XX:+UseCompactObjectHeaders
    run_paper_case "stratum-zgc-coh-${H}"     "$STRATUM_HOME/bin/java" "$H" -XX:StratumProfile=server -XX:+UseZGC -XX:+UseCompactObjectHeaders
    run_paper_case "stratum-genshen-coh-${H}" "$STRATUM_HOME/bin/java" "$H" -XX:StratumProfile=server -XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:+UseCompactObjectHeaders
  done
fi

log "Generating consolidated SUMMARY.txt..."
{
  echo "# Stratum VM 25 GCP Clean Benchmark Summary"
  echo "Date (UTC): $(date -u)"
  echo "CPU: $(lscpu | awk -F: '/Model name/{gsub(/^ +/,"",$2); print $2; exit}')"
  echo "vCPUs: $(nproc)"
  echo "RAM: $(free -h | awk '/Mem:/{print $2}')"
  echo ""
  echo "## PaperMC ${PAPER_VERSION} Results"
  for f in "$RESULTS"/paper-*.summary; do
    [ -f "$f" ] && echo "- $(basename "$f" .log.summary): $(cat "$f")"
  done
} | tee "$RESULTS/SUMMARY.txt"

tar -C "$WORK" -czf "$HOME/stratum-gcp-results.tar.gz" results
log "All benchmarks completed! Packed results into ~/stratum-gcp-results.tar.gz"
REMOTE_EOF

echo "[gcp-bench] Creating ephemeral VM '$VM_NAME'..."
gcloud "${CREATE_ARGS[@]}"
VM_CREATED="1"

echo "[gcp-bench] Waiting for SSH on '$VM_NAME'..."
for attempt in $(seq 1 30); do
  if gcloud compute ssh "$VM_NAME" --project="$GCP_PROJECT" --zone="$GCP_ZONE" --command="true" --quiet 2>/dev/null; then
    break
  fi
  if [ "$attempt" -eq 30 ]; then
    echo "ERROR: Timed out waiting for SSH on $VM_NAME." >&2
    exit 1
  fi
  sleep 5
done

echo "[gcp-bench] Uploading benchmark sources & runner script..."
gcloud compute ssh "$VM_NAME" --project="$GCP_PROJECT" --zone="$GCP_ZONE" --command="mkdir -p ~/benchmarks" --quiet
gcloud compute scp \
  --project="$GCP_PROJECT" \
  --zone="$GCP_ZONE" \
  --quiet \
  "$REPO_ROOT/benchmarks/StratumBench.java" \
  "$REPO_ROOT/benchmarks/HighLoadStressBench.java" \
  "${VM_NAME}:~/benchmarks/"

gcloud compute scp \
  --project="$GCP_PROJECT" \
  --zone="$GCP_ZONE" \
  --quiet \
  "$REMOTE_SCRIPT" \
  "${VM_NAME}:~/remote-bench.sh"

if [ -n "$UPLOAD_TAR" ]; then
  echo "[gcp-bench] Uploading Stratum VM 25 archive ($(du -h "$UPLOAD_TAR" | cut -f1))..."
  gcloud compute scp \
    --project="$GCP_PROJECT" \
    --zone="$GCP_ZONE" \
    --quiet \
    "$UPLOAD_TAR" \
    "${VM_NAME}:~/stratum-jdk-linux-x64.tar.gz"
fi

echo "[gcp-bench] Running isolated benchmark suite '$SUITE' on '$VM_NAME'..."
gcloud compute ssh "$VM_NAME" \
  --project="$GCP_PROJECT" \
  --zone="$GCP_ZONE" \
  --quiet \
  --command="chmod +x ~/remote-bench.sh && SUITE='$SUITE' HEAPS='$HEAPS' PAPER_VERSION='$PAPER_VERSION' PAPER_TICKS='$PAPER_TICKS' STRATUM_URL='$STRATUM_URL' BUILD_FROM_SOURCE='$BUILD_FROM_SOURCE' BUILD_LTO='$BUILD_LTO' BUILD_PGO='$BUILD_PGO' GIT_REF='$GIT_REF' ~/remote-bench.sh"

mkdir -p "$OUT_DIR"
echo "[gcp-bench] Downloading benchmark results to $OUT_DIR..."
gcloud compute scp \
  --project="$GCP_PROJECT" \
  --zone="$GCP_ZONE" \
  --quiet \
  "${VM_NAME}:~/stratum-gcp-results.tar.gz" \
  "$OUT_DIR/results.tar.gz"

tar -xzf "$OUT_DIR/results.tar.gz" -C "$OUT_DIR"
rm -f "$OUT_DIR/results.tar.gz"

echo ""
echo "========================================================================"
echo " Benchmark results downloaded to: $OUT_DIR/results"
echo "========================================================================"
cat "$OUT_DIR/results/SUMMARY.txt"
