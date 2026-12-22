#!/usr/bin/env bash
# ==============================================================================
# Stratum VM 25 — Ephemeral Google Cloud LTO & 2-Stage Minecraft PGO A/B Benchmark
#
# Provisions an isolated Google Cloud Compute Engine VM (default c3d-standard-8,
# AMD EPYC Genoa Zen 4 / AVX-512), clones Stratum VM 25 from GitHub, builds:
#   1. Stratum VM 25 Standard (default GCC -O3)
#   2. Stratum VM 25 --lto    (HotSpot LTO via --enable-jvm-feature-link-time-opt)
#   3. Stratum VM 25 --lto --pgo (2-stage GCC PGO trained on PaperMC +
#                                 StratumBench + HighLoadStressBench + AOTCache)
# Benchmarks all 3 builds + Eclipse Temurin 25 LTS baseline head-to-head on
# StratumBench, HighLoadStressBench, and heavy 1,024-chunk PaperMC
# (capturing real multi-line /mspt avg/min/max and -Xlog:gc* pause percentiles),
# downloads all raw logs, and ALWAYS deletes the VM on exit.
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

GCP_PROJECT="${GCP_PROJECT:-$(gcloud config get-value project 2>/dev/null || true)}"
GCP_ZONE="${GCP_ZONE:-asia-east1-a}"
MACHINE_TYPE="${MACHINE_TYPE:-c3d-standard-8}"
PROVISIONING_MODEL="SPOT"
BOOT_DISK_TYPE=""
BOOT_DISK_SIZE_GB="150"
GIT_REF="stratum-25"
PAPER_VERSION="${PAPER_VERSION:-1.21.4}"
PAPER_HEAP="8G"
PAPER_TICKS="600"
OUT_DIR=""
KEEP_VM="0"
DRY_RUN="0"
VM_NAME="stratum25-pgo-$(date -u +%Y%m%d-%H%M%S)-$$"
VM_CREATED="0"

usage() {
  cat <<'EOF'
Usage: scripts/gcp-lto-pgo-bench.sh [options]

Options:
  --project <id>           GCP Project ID (default: active gcloud config project)
  --zone <zone>            GCP Zone (default: asia-east1-a)
  --machine-type <type>    Compute Engine machine type (default: c3d-standard-8)
  --spot                   Use Spot VM provisioning (default)
  --on-demand              Use Standard (on-demand) VM provisioning
  --git-ref <ref>          Branch/tag to build (default: stratum-25)
  --paper-version <ver>    PaperMC version (default: 1.21.4, or PAPER_VERSION env)
  --paper-heap <size>      PaperMC heap size (default: 8G)
  --paper-ticks <n>        Measurement ticks per PaperMC run (default: 600)
  --out-dir <dir>          Local output directory for logs & summary
  --keep-vm                Do NOT auto-delete the VM on exit
  --dry-run                Print gcloud creation command without creating a VM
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
    --git-ref) GIT_REF="$2"; shift 2 ;;
    --paper-version) PAPER_VERSION="$2"; shift 2 ;;
    --paper-heap) PAPER_HEAP="$2"; shift 2 ;;
    --paper-ticks) PAPER_TICKS="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --keep-vm) KEEP_VM="1"; shift ;;
    --dry-run) DRY_RUN="1"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown option: $1" >&2; usage; exit 2 ;;
  esac
done

if [ -z "$GCP_PROJECT" ] || [ "$GCP_PROJECT" = "(unset)" ]; then
  if [ "$DRY_RUN" = "1" ]; then
    GCP_PROJECT="<YOUR_GCP_PROJECT_ID>"
  else
    echo "ERROR: No GCP project configured. Pass --project <id>." >&2
    exit 1
  fi
fi

if [ -z "$BOOT_DISK_TYPE" ]; then
  case "$MACHINE_TYPE" in
    c3-*|c3d-*|c4-*|n4-*|m3-*|h3-*) BOOT_DISK_TYPE="hyperdisk-balanced" ;;
    *) BOOT_DISK_TYPE="pd-ssd" ;;
  esac
fi

if [ -z "$OUT_DIR" ]; then
  OUT_DIR="$REPO_ROOT/build/gcp-lto-pgo/$(date -u +%Y%m%d-%H%M%S)-${MACHINE_TYPE}"
fi

TMP_STAGE="$(mktemp -d)"
cleanup() {
  local rc=$?
  rm -rf "$TMP_STAGE" || true
  if [ "$VM_CREATED" = "1" ] && [ "$KEEP_VM" = "0" ]; then
    echo ""
    echo "[gcp-lto-pgo] Cleaning up ephemeral VM '$VM_NAME' in '$GCP_ZONE'..."
    if ! gcloud compute instances delete "$VM_NAME" \
        --project="$GCP_PROJECT" \
        --zone="$GCP_ZONE" \
        --quiet; then
      echo "WARNING: Manual delete needed: gcloud compute instances delete $VM_NAME --project=$GCP_PROJECT --zone=$GCP_ZONE --quiet" >&2
    else
      echo "[gcp-lto-pgo] VM '$VM_NAME' deleted."
    fi
  fi
  exit "$rc"
}
trap cleanup EXIT INT TERM

echo "========================================================================"
echo " Stratum VM 25 — GCP Zen 4 Standard vs LTO vs 2-Stage Minecraft PGO"
echo "========================================================================"
echo " Project:      $GCP_PROJECT ($GCP_ZONE)"
echo " VM:           $VM_NAME ($MACHINE_TYPE / $PROVISIONING_MODEL / ${BOOT_DISK_SIZE_GB}GB $BOOT_DISK_TYPE)"
echo " Git ref:      $GIT_REF"
echo " PaperMC:      version=$PAPER_VERSION, heap=$PAPER_HEAP, ticks=$PAPER_TICKS"
echo " Output Dir:   $OUT_DIR"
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
  --labels="purpose=stratum-vm-25-lto-pgo"
)
if [ "$PROVISIONING_MODEL" = "SPOT" ]; then
  CREATE_ARGS+=(--provisioning-model=SPOT --instance-termination-action=DELETE)
fi

if [ "$DRY_RUN" = "1" ]; then
  printf '[dry-run] gcloud'; printf ' %q' "${CREATE_ARGS[@]}"; printf '\n'
  exit 0
fi

REMOTE_SCRIPT="$TMP_STAGE/remote-lto-pgo.sh"
cat > "$REMOTE_SCRIPT" <<'REMOTE_EOF'
#!/usr/bin/env bash
set -euo pipefail

GIT_REF="${GIT_REF:-stratum-25}"
PAPER_VERSION="${PAPER_VERSION:-1.21.4}"
PAPER_HEAP="${PAPER_HEAP:-8G}"
PAPER_TICKS="${PAPER_TICKS:-600}"

WORK="/var/tmp/stratum-pgo"
RESULTS="$WORK/results"
mkdir -p "$WORK" "$RESULTS"
cd "$WORK"

log() { echo "[remote $(date -u +%H:%M:%S)] $*"; }

log "Stopping background apt/unattended timers..."
sudo systemctl stop unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true

{
  date -u
  uname -a
  lscpu
  free -h
  df -h "$WORK"
} > "$RESULTS/hardware.txt"

log "Installing OpenJDK build + benchmark dependencies..."
sudo apt-get update -qq
sudo apt-get install -y -qq \
  autoconf build-essential zip unzip file ccache git curl jq python3 ca-certificates \
  libx11-dev libxext-dev libxrender-dev libxrandr-dev libxtst-dev libxt-dev \
  libcups2-dev libfontconfig1-dev libasound2-dev >/dev/null

# 1. Eclipse Temurin 25 LTS (Boot JDK + baseline)
TEMURIN_HOME="$WORK/temurin-25"
if [ ! -x "$TEMURIN_HOME/bin/java" ]; then
  log "Downloading Eclipse Temurin 25 LTS..."
  curl -fSL "https://api.adoptium.net/v3/binary/latest/25/ga/linux/x64/jdk/hotspot/normal/eclipse" -o "$WORK/temurin25.tar.gz"
  mkdir -p "$TEMURIN_HOME"
  tar -xzf "$WORK/temurin25.tar.gz" --strip-components=1 -C "$TEMURIN_HOME"
  rm -f "$WORK/temurin25.tar.gz"
fi

# 2. Download PaperMC latest (Fill v3 API)
PAPER_JAR="$WORK/paper-${PAPER_VERSION}.jar"
if [ ! -f "$PAPER_JAR" ]; then
  log "Downloading PaperMC ${PAPER_VERSION} via Fill v3 API..."
  PAPER_URL="$(curl -fsSL "https://fill.papermc.io/v3/projects/paper/versions/${PAPER_VERSION}/builds/latest" | jq -r '.downloads["server:default"].url')"
  curl -fSL "$PAPER_URL" -o "$PAPER_JAR"
fi

# 3. Clone Stratum VM 25
SRC="$WORK/stratum-src"
rm -rf "$SRC"
log "Cloning rs0325/stratum-vm ($GIT_REF)..."
git clone --depth 1 --branch "$GIT_REF" https://github.com/rs0325/stratum-vm.git "$SRC"
cd "$SRC"
git log -n 3 --oneline | tee "$RESULTS/git-commit.txt"

# 4. Build 3 configurations from identical commit: Standard, --lto, --lto --pgo
build_variant() {
  local name="$1"
  shift
  local t0 t1
  t0="$(date +%s)"
  log "Building Stratum 25 variant [$name] ($*)..."
  bash scripts/build-linux.sh --boot-jdk "$TEMURIN_HOME" --no-bundle "$@" 2>&1 | tee "$RESULTS/build-${name}.log"
  t1="$(date +%s)"
  echo "${name}: $((t1 - t0))s" | tee -a "$RESULTS/build-times.txt"
}

build_variant "std"     --conf-name linux-x86_64-std
build_variant "lto"     --conf-name linux-x86_64-lto --lto
build_variant "lto-pgo" --conf-name linux-x86_64-lto-pgo --lto --pgo --pgo-paper-jar "$PAPER_JAR"

JDK_STD="$SRC/build/linux-x86_64-std/images/jdk"
JDK_LTO="$SRC/build/linux-x86_64-lto/images/jdk"
JDK_PGO="$SRC/build/linux-x86_64-lto-pgo/images/jdk"

ls -lh \
  "$TEMURIN_HOME/lib/server/libjvm.so" \
  "$JDK_STD/lib/server/libjvm.so" \
  "$JDK_LTO/lib/server/libjvm.so" \
  "$JDK_PGO/lib/server/libjvm.so" | tee "$RESULTS/libjvm-sizes.txt"

# 5. Compile benchmark classes
NPROCS="$(nproc)"
mkdir -p "$WORK/classes"
"$TEMURIN_HOME/bin/javac" -d "$WORK/classes" "$SRC/benchmarks/StratumBench.java" "$SRC/benchmarks/HighLoadStressBench.java"

# 6. Run StratumBench + HighLoadStressBench across all 4 JVMs
run_synth() {
  local label="$1"
  local jhome="$2"
  local g1_flags="$3"
  local zgc_flags="$4"
  log "Running StratumBench + HighLoadStressBench [$label]..."
  # shellcheck disable=SC2086
  "$jhome/bin/java" -Xms2G -Xmx2G $zgc_flags -cp "$WORK/classes" StratumBench \
    | tee "$RESULTS/micro-${label}.txt"
  # shellcheck disable=SC2086
  "$jhome/bin/java" -Xms4G -Xmx4G $g1_flags -cp "$WORK/classes" HighLoadStressBench --threads="$NPROCS" \
    | tee "$RESULTS/stress-g1-${label}.txt"
  # shellcheck disable=SC2086
  "$jhome/bin/java" -Xms4G -Xmx4G $zgc_flags -cp "$WORK/classes" HighLoadStressBench --threads="$NPROCS" \
    | tee "$RESULTS/stress-zgc-${label}.txt"
}

run_synth "temurin"  "$TEMURIN_HOME" "-XX:+UseG1GC"                              "-XX:+UseZGC"
run_synth "std"      "$JDK_STD"      "-XX:StratumProfile=server -XX:+UseG1GC"    "-XX:StratumProfile=server -XX:+UseZGC"
run_synth "lto"      "$JDK_LTO"      "-XX:StratumProfile=server -XX:+UseG1GC"    "-XX:StratumProfile=server -XX:+UseZGC"
run_synth "lto-pgo"  "$JDK_PGO"      "-XX:StratumProfile=server -XX:+UseG1GC"    "-XX:StratumProfile=server -XX:+UseZGC"

# 7. Pre-generate deterministic PaperMC world (1,024 forceloaded chunks + 320 entities + heavy tick datapack)
BASE_WORLD="$WORK/paper-world-seed"
rm -rf "$BASE_WORLD"
mkdir -p "$BASE_WORLD/world/datapacks/stratum_stress/data/stratum/function"
mkdir -p "$BASE_WORLD/world/datapacks/stratum_stress/data/minecraft/tags/function"
echo "eula=true" > "$BASE_WORLD/eula.txt"
cat > "$BASE_WORLD/server.properties" <<'PROPS'
level-seed=424242
online-mode=false
view-distance=16
simulation-distance=12
motd=Stratum VM 25 GCP LTO+PGO Benchmark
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

log "Pre-generating deterministic PaperMC ${PAPER_VERSION} world..."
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

# 8. PaperMC Benchmark with multi-line /mspt parser + threaded console driver
run_paper() {
  local label="$1"
  local java_bin="$2"
  shift 2
  local extra_flags=("$@")
  local run_dir="$WORK/run-${label}"
  rm -rf "$run_dir"
  cp -a "$BASE_WORLD" "$run_dir"
  log "Running PaperMC ${PAPER_VERSION} [$label] heap=$PAPER_HEAP flags=(${extra_flags[*]})..."
  python3 - "$java_bin" "$PAPER_JAR" "$run_dir" "$PAPER_HEAP" "$PAPER_TICKS" "$RESULTS/paper-${label}.log" "$RESULTS/paper-${label}-gc.log" "${extra_flags[@]}" <<'PYBENCH'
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
    time.sleep(12.0)
    polls = max(12, measure_ticks // 20)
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
    return arr[min(len(arr)-1, int(len(arr)*q))]

avg_mspt = statistics.mean([x[0] for x in mspt_samples]) if mspt_samples else 0.0
min_mspt = min([x[1] for x in mspt_samples]) if mspt_samples else 0.0
max_mspt = max([x[2] for x in mspt_samples]) if mspt_samples else 0.0

summary = (
    f"boot_s={boot_sec:.2f} | samples={len(mspt_samples)} | "
    f"mspt_5s_avg={avg_mspt:.2f}ms | mspt_min={min_mspt:.2f}ms | mspt_peak_max={max_mspt:.2f}ms | "
    f"gc_pauses={len(pauses)} | gc_avg={statistics.mean(pauses) if pauses else 0.0:.3f}ms | "
    f"gc_p99={pct(pauses_sorted, 0.99):.3f}ms | gc_max={max(pauses) if pauses else 0.0:.3f}ms"
)
print(f"[RESULT] {out_log}: {summary}")
with open(out_log + ".summary", "w", encoding="utf-8") as sf:
    sf.write(summary + "\n")
PYBENCH
  rm -rf "$run_dir"
}

run_paper "temurin-g1"      "$TEMURIN_HOME/bin/java" -XX:+UseG1GC
run_paper "std-g1"          "$JDK_STD/bin/java"      -XX:StratumProfile=server -XX:+UseG1GC
run_paper "lto-g1"          "$JDK_LTO/bin/java"      -XX:StratumProfile=server -XX:+UseG1GC
run_paper "lto-pgo-g1"      "$JDK_PGO/bin/java"      -XX:StratumProfile=server -XX:+UseG1GC
run_paper "temurin-zgc"     "$TEMURIN_HOME/bin/java" -XX:+UseZGC
run_paper "std-zgc"         "$JDK_STD/bin/java"      -XX:StratumProfile=server -XX:+UseZGC
run_paper "lto-zgc"         "$JDK_LTO/bin/java"      -XX:StratumProfile=server -XX:+UseZGC
run_paper "lto-pgo-zgc"     "$JDK_PGO/bin/java"      -XX:StratumProfile=server -XX:+UseZGC

log "Generating SUMMARY.txt..."
{
  echo "# Stratum VM 25 GCP Zen 4 — Standard vs LTO vs 2-Stage Minecraft PGO"
  echo "Date (UTC): $(date -u)"
  echo "CPU: $(lscpu | awk -F: '/Model name/{gsub(/^ +/,"",$2); print $2; exit}')"
  echo "vCPUs: $(nproc) | RAM: $(free -h | awk '/Mem:/{print $2}')"
  echo ""
  echo "## Build Times"
  cat "$RESULTS/build-times.txt"
  echo ""
  echo "## libjvm.so Sizes"
  cat "$RESULTS/libjvm-sizes.txt"
  echo ""
  echo "## PaperMC ${PAPER_VERSION} Results (Heap: $PAPER_HEAP, randomTickSpeed=60, 1,024 chunks, 320 entities)"
  for f in "$RESULTS"/paper-*.summary; do
    [ -f "$f" ] && echo "- $(basename "$f" .log.summary): $(cat "$f")"
  done
} | tee "$RESULTS/SUMMARY.txt"

tar -C "$WORK" -czf "$HOME/stratum-gcp-lto-pgo-results.tar.gz" results
log "DONE! Packed ~/stratum-gcp-lto-pgo-results.tar.gz"
REMOTE_EOF

echo "[gcp-lto-pgo] Creating ephemeral VM '$VM_NAME'..."
gcloud "${CREATE_ARGS[@]}"
VM_CREATED="1"

echo "[gcp-lto-pgo] Waiting for SSH on '$VM_NAME'..."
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

echo "[gcp-lto-pgo] Uploading remote LTO/PGO runner script..."
gcloud compute scp --project="$GCP_PROJECT" --zone="$GCP_ZONE" --quiet "$REMOTE_SCRIPT" "${VM_NAME}:~/remote-lto-pgo.sh"

echo "[gcp-lto-pgo] Running isolated LTO + 2-Stage Minecraft PGO build & A/B benchmark..."
gcloud compute ssh "$VM_NAME" \
  --project="$GCP_PROJECT" \
  --zone="$GCP_ZONE" \
  --quiet \
  --command="chmod +x ~/remote-lto-pgo.sh && GIT_REF='$GIT_REF' PAPER_VERSION='$PAPER_VERSION' PAPER_HEAP='$PAPER_HEAP' PAPER_TICKS='$PAPER_TICKS' ~/remote-lto-pgo.sh"

mkdir -p "$OUT_DIR"
echo "[gcp-lto-pgo] Downloading results to $OUT_DIR..."
gcloud compute scp --project="$GCP_PROJECT" --zone="$GCP_ZONE" --quiet "${VM_NAME}:~/stratum-gcp-lto-pgo-results.tar.gz" "$OUT_DIR/results.tar.gz"
tar -xzf "$OUT_DIR/results.tar.gz" -C "$OUT_DIR"
rm -f "$OUT_DIR/results.tar.gz"

echo ""
echo "========================================================================"
echo " LTO + PGO Results downloaded to: $OUT_DIR/results"
echo "========================================================================"
cat "$OUT_DIR/results/SUMMARY.txt"
