#!/usr/bin/env bash
# ==============================================================================
# Stratum VM 25 — Isolated GCP 5-Tier Progressive-Load PaperMC Scaling Suite
#
# Provisions an ephemeral Google Cloud Compute Engine VM (default c3d-standard-8,
# AMD EPYC Genoa Zen 4 / AVX-512 Spot VM), builds Stratum VM 25 (--lto --pgo) or
# uses a provided Stratum 25 tarball/URL, and benchmarks Eclipse Temurin 25 LTS
# vs Stratum VM 25 across 5 progressive load tiers (L1 -> L5) and 6 JVM/GC
# configurations:
#   1. Temurin 25 G1GC
#   2. Temurin 25 GenZGC (-XX:+UseZGC)
#   3. Stratum 25 G1GC (-XX:StratumProfile=server -XX:+UseG1GC)
#   4. Stratum 25 G1GC + COH
#   5. Stratum 25 GenZGC + COH
#   6. Stratum 25 GenShen + COH
# Plus optional JEP 514/515 AOTCache cold/warm boot measurement (--aot-boot).
#
# Structured outputs (JSON, CSV, Markdown SUMMARY) are downloaded locally and
# the VM is ALWAYS deleted on exit via trap unless --keep-vm is specified.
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
GCP_PROJECT="${GCP_PROJECT:-$(gcloud config get-value project 2>/dev/null || true)}"
GCP_ZONE="${GCP_ZONE:-asia-east1-a}"
MACHINE_TYPE="${MACHINE_TYPE:-c3d-standard-8}"
PROVISIONING_MODEL="SPOT"
BOOT_DISK_TYPE=""
BOOT_DISK_SIZE_GB="150"
GIT_REF="${GIT_REF:-stratum-25}"
PAPER_VERSION="${PAPER_VERSION:-1.21.4}"
PAPER_HEAP="${PAPER_HEAP:-8G}"
TIERS="${TIERS:-L1 L2 L3 L4 L5}"
STRATUM_TAR="${STRATUM_TAR:-}"
STRATUM_URL="${STRATUM_URL:-}"
BUILD_LTO="${BUILD_LTO:-1}"
BUILD_PGO="${BUILD_PGO:-1}"
ENABLE_AOT_BOOT="${ENABLE_AOT_BOOT:-0}"
OUT_DIR=""
KEEP_VM="0"
DRY_RUN="0"
VM_NAME="stratum25-scale-$(date -u +%Y%m%d-%H%M%S)-$$"
VM_CREATED="0"

usage() {
  cat <<'EOF'
Usage: scripts/gcp-paper-scaling-bench.sh [options]

Options:
  --project <id>           GCP Project ID (default: active gcloud config project)
  --zone <zone>            GCP Zone (default: asia-east1-a)
  --machine-type <type>    Compute Engine machine type (default: c3d-standard-8)
  --spot                   Use Spot VM provisioning (default)
  --on-demand              Use Standard (on-demand) VM provisioning
  --boot-disk-type <type>  Override boot disk type (auto: hyperdisk-balanced for c3/c4/n4)
  --boot-disk-size <gb>    Boot disk size in GB (default: 150)
  --git-ref <ref>          Stratum VM git branch/tag to build (default: stratum-25)
  --paper-version <ver>    PaperMC version (default: 1.21.4, or PAPER_VERSION env)
  --heap <size>            PaperMC heap size (default: 8G)
  --tiers "<list>"         Space-separated tiers to run (default: "L1 L2 L3 L4 L5")
  --stratum-tar <path>     Upload pre-built Linux x64 Stratum 25 .tar.gz (skips remote build)
  --stratum-url <url>      Download pre-built Linux x64 Stratum 25 .tar.gz on VM
  --no-pgo                 Disable --pgo when building from source (keeps --lto)
  --no-lto                 Disable --lto when building from source
  --aot-boot               Also benchmark JEP 514/515 AOTCache PaperMC boot times
  --out-dir <dir>          Local output directory for results
  --keep-vm                Do NOT auto-delete VM on exit (for debugging)
  --dry-run                Validate configuration & print gcloud command without creating VM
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
    --git-ref) GIT_REF="$2"; shift 2 ;;
    --paper-version) PAPER_VERSION="$2"; shift 2 ;;
    --heap) PAPER_HEAP="$2"; shift 2 ;;
    --tiers) TIERS="$2"; shift 2 ;;
    --stratum-tar) STRATUM_TAR="$2"; shift 2 ;;
    --stratum-url) STRATUM_URL="$2"; shift 2 ;;
    --no-pgo) BUILD_PGO="0"; shift ;;
    --no-lto) BUILD_LTO="0"; shift ;;
    --aot-boot) ENABLE_AOT_BOOT="1"; shift ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --keep-vm) KEEP_VM="1"; shift ;;
    --dry-run) DRY_RUN="1"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown option: $1" >&2; usage; exit 2 ;;
  esac
done

for t in $TIERS; do
  case "$t" in
    L1|L2|L3|L4|L5) ;;
    *) echo "ERROR: Invalid tier '$t' in --tiers (expected subset of: L1 L2 L3 L4 L5)" >&2; exit 2 ;;
  esac
done

if [ -n "$STRATUM_TAR" ] && [ ! -f "$STRATUM_TAR" ]; then
  echo "ERROR: --stratum-tar file not found: $STRATUM_TAR" >&2
  exit 1
fi

if ! command -v gcloud >/dev/null 2>&1; then
  echo "ERROR: 'gcloud' CLI not found on PATH." >&2
  exit 1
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
    c3-*|c3d-*|c4-*|n4-*|m3-*|h3-*) BOOT_DISK_TYPE="hyperdisk-balanced" ;;
    *) BOOT_DISK_TYPE="pd-ssd" ;;
  esac
fi

if [ -z "$OUT_DIR" ]; then
  OUT_DIR="$REPO_ROOT/build/gcp-paper-scaling/$(date -u +%Y%m%d-%H%M%S)-${MACHINE_TYPE}"
fi

TMP_STAGE="$(mktemp -d)"
cleanup() {
  local rc=$?
  rm -rf "$TMP_STAGE" || true
  if [ "$VM_CREATED" = "1" ] && [ "$KEEP_VM" = "0" ]; then
    echo ""
    echo "[gcp-scaling] Cleaning up ephemeral VM '$VM_NAME' in '$GCP_ZONE'..."
    if ! gcloud compute instances delete "$VM_NAME" \
        --project="$GCP_PROJECT" \
        --zone="$GCP_ZONE" \
        --quiet; then
      echo "WARNING: Failed to delete VM '$VM_NAME'. Delete manually:" >&2
      echo "  gcloud compute instances delete $VM_NAME --project=$GCP_PROJECT --zone=$GCP_ZONE --quiet" >&2
    else
      echo "[gcp-scaling] VM '$VM_NAME' deleted."
    fi
  elif [ "$VM_CREATED" = "1" ] && [ "$KEEP_VM" = "1" ]; then
    echo ""
    echo "[gcp-scaling] --keep-vm set. Remember to delete the VM when finished:"
    echo "  gcloud compute instances delete $VM_NAME --project=$GCP_PROJECT --zone=$GCP_ZONE --quiet"
  fi
  exit "$rc"
}
trap cleanup EXIT INT TERM

echo "========================================================================"
echo " Stratum VM 25 — GCP 5-Tier Progressive-Load PaperMC Scaling Benchmark"
echo "========================================================================"
echo " Project:        $GCP_PROJECT ($GCP_ZONE)"
echo " VM:             $VM_NAME ($MACHINE_TYPE / $PROVISIONING_MODEL / ${BOOT_DISK_SIZE_GB}GB $BOOT_DISK_TYPE)"
echo " PaperMC:        version=$PAPER_VERSION, heap=$PAPER_HEAP"
echo " Load Tiers:     $TIERS"
if [ -n "$STRATUM_URL" ]; then
  echo " Stratum Source: URL ($STRATUM_URL)"
elif [ -n "$STRATUM_TAR" ]; then
  echo " Stratum Source: Local tarball ($STRATUM_TAR)"
else
  echo " Stratum Source: Build from git ($GIT_REF, LTO=$BUILD_LTO, PGO=$BUILD_PGO)"
fi
echo " AOTCache Boot:  $ENABLE_AOT_BOOT"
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
  --labels="purpose=stratum-vm-25-paper-scaling"
)
if [ "$PROVISIONING_MODEL" = "SPOT" ]; then
  CREATE_ARGS+=(--provisioning-model=SPOT --instance-termination-action=DELETE)
fi

if [ "$DRY_RUN" = "1" ]; then
  printf '[dry-run] gcloud'; printf ' %q' "${CREATE_ARGS[@]}"; printf '\n'
  exit 0
fi

ACTIVE_ACCOUNT="$(gcloud auth list --filter=status:ACTIVE --format='value(account)' 2>/dev/null || true)"
if [ -z "$ACTIVE_ACCOUNT" ]; then
  echo "ERROR: Not authenticated with gcloud. Run: gcloud auth login" >&2
  exit 1
fi
echo "[gcp-scaling] Authenticated as: $ACTIVE_ACCOUNT"

REMOTE_SCRIPT="$TMP_STAGE/remote-paper-scaling.sh"
cat > "$REMOTE_SCRIPT" <<'REMOTE_EOF'
#!/usr/bin/env bash
set -euo pipefail

GIT_REF="${GIT_REF:-stratum-25}"
PAPER_VERSION="${PAPER_VERSION:-1.21.4}"
PAPER_HEAP="${PAPER_HEAP:-8G}"
TIERS="${TIERS:-L1 L2 L3 L4 L5}"
STRATUM_URL="${STRATUM_URL:-}"
BUILD_LTO="${BUILD_LTO:-1}"
BUILD_PGO="${BUILD_PGO:-1}"
ENABLE_AOT_BOOT="${ENABLE_AOT_BOOT:-0}"

WORK="/var/tmp/stratum-scaling"
RESULTS="$WORK/results"
mkdir -p "$WORK" "$RESULTS"
cd "$WORK"

log() { echo "[remote $(date -u +%H:%M:%S)] $*"; }

log "Stopping background apt/unattended timers for isolated measurements..."
sudo systemctl stop unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true

{
  echo "=== Timestamp (UTC) ==="
  date -u
  echo "=== Kernel & OS ==="
  uname -a
  cat /etc/os-release
  echo "=== CPU ==="
  lscpu
  echo "=== Memory ==="
  free -h
  echo "=== Disk ==="
  df -h "$WORK"
} > "$RESULTS/hardware.txt"

log "Installing dependencies..."
sudo apt-get update -qq
sudo apt-get install -y -qq curl jq python3 tar gzip ca-certificates >/dev/null

# 1. Eclipse Temurin 25 LTS (Boot JDK + baseline)
TEMURIN_HOME="$WORK/temurin-25"
if [ ! -x "$TEMURIN_HOME/bin/java" ]; then
  log "Downloading Eclipse Temurin 25 LTS Linux x64..."
  curl -fSL "https://api.adoptium.net/v3/binary/latest/25/ga/linux/x64/jdk/hotspot/normal/eclipse" -o "$WORK/temurin25.tar.gz"
  mkdir -p "$TEMURIN_HOME"
  tar -xzf "$WORK/temurin25.tar.gz" --strip-components=1 -C "$TEMURIN_HOME"
  rm -f "$WORK/temurin25.tar.gz"
fi

# 2. Download PaperMC via Fill v3 API
PAPER_JAR="$WORK/paper-${PAPER_VERSION}.jar"
if [ ! -f "$PAPER_JAR" ]; then
  log "Downloading PaperMC ${PAPER_VERSION} latest build..."
  PAPER_META="$(curl -fsSL "https://fill.papermc.io/v3/projects/paper/versions/${PAPER_VERSION}/builds/latest")"
  echo "$PAPER_META" > "$RESULTS/paper-build-meta.json"
  PAPER_URL="$(jq -r '.downloads["server:default"].url' <<< "$PAPER_META")"
  curl -fSL "$PAPER_URL" -o "$PAPER_JAR"
fi

# 3. Prepare Stratum VM 25 Linux x64
STRATUM_HOME="$WORK/stratum-25"
if [ -n "$STRATUM_URL" ]; then
  log "Downloading pre-built Stratum VM 25 from $STRATUM_URL..."
  curl -fSL "$STRATUM_URL" -o "$WORK/stratum25.tar.gz"
  mkdir -p "$STRATUM_HOME"
  tar -xzf "$WORK/stratum25.tar.gz" --strip-components=1 -C "$STRATUM_HOME"
  rm -f "$WORK/stratum25.tar.gz"
elif [ -f "$HOME/stratum-jdk-linux-x64.tar.gz" ]; then
  log "Extracting uploaded Stratum VM 25 archive..."
  mkdir -p "$STRATUM_HOME"
  tar -xzf "$HOME/stratum-jdk-linux-x64.tar.gz" --strip-components=1 -C "$STRATUM_HOME"
else
  log "Installing OpenJDK build dependencies & building Stratum VM 25 from source ($GIT_REF)..."
  sudo apt-get install -y -qq \
    autoconf build-essential zip unzip file ccache git \
    libx11-dev libxext-dev libxrender-dev libxrandr-dev libxtst-dev libxt-dev \
    libcups2-dev libfontconfig1-dev libasound2-dev >/dev/null
  SRC="$WORK/stratum-src"
  rm -rf "$SRC"
  git clone --depth 1 --branch "$GIT_REF" https://github.com/rs0325/stratum-vm.git "$SRC"
  cd "$SRC"
  git log -n 3 --oneline | tee "$RESULTS/git-commit.txt"
  BUILD_ARGS=(--boot-jdk "$TEMURIN_HOME" --conf-name linux-x86_64-scale --no-bundle)
  [ "$BUILD_LTO" = "1" ] && BUILD_ARGS+=(--lto)
  if [ "$BUILD_PGO" = "1" ]; then
    BUILD_ARGS+=(--pgo --pgo-paper-jar "$PAPER_JAR")
  fi
  t0="$(date +%s)"
  bash scripts/build-linux.sh "${BUILD_ARGS[@]}" 2>&1 | tee "$RESULTS/build-stratum.log"
  t1="$(date +%s)"
  echo "build_seconds=$((t1 - t0))" | tee "$RESULTS/build-time.txt"
  ln -sfn "$SRC/build/linux-x86_64-scale/images/jdk" "$STRATUM_HOME"
  cd "$WORK"
fi

{
  echo "--- Temurin 25 ---"
  "$TEMURIN_HOME/bin/java" -version 2>&1
  echo ""
  echo "--- Stratum VM 25 ---"
  "$STRATUM_HOME/bin/java" -version 2>&1
} | tee "$RESULTS/versions.txt"

# 4. Run 5-tier progressive-load benchmark driver in Python
python3 - "$WORK" "$RESULTS" "$TEMURIN_HOME/bin/java" "$STRATUM_HOME/bin/java" "$PAPER_JAR" "$PAPER_HEAP" "$TIERS" "$ENABLE_AOT_BOOT" <<'PYDRIVER'
import collections
import csv
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import threading
import time

work_dir, results_dir, temurin_java, stratum_java, paper_jar, heap, tiers_arg, aot_boot_flag = sys.argv[1:9]
tiers = tiers_arg.split()
enable_aot_boot = (aot_boot_flag == "1")

TIER_SPECS = {
    "L1": {
        "name": "Standard Heavy",
        "chunk_half": 16,      # 32x32 = 1,024 chunks
        "rts": 60,
        "armor_stands": 200,
        "villagers": 120,
        "zombies": 0,
        "cows": 0,
        "items": 0,
        "hopper_pairs": 0,
        "minecarts": 0,
        "sprint_ticks": 300,
    },
    "L2": {
        "name": "Busy SMP",
        "chunk_half": 24,      # 48x48 = 2,304 chunks
        "rts": 120,
        "armor_stands": 250,
        "villagers": 300,
        "zombies": 150,
        "cows": 100,
        "items": 0,
        "hopper_pairs": 128,   # 256 active hoppers
        "minecarts": 0,
        "sprint_ticks": 200,
    },
    "L3": {
        "name": "Peak SMP",
        "chunk_half": 32,      # 64x64 = 4,096 chunks
        "rts": 240,
        "armor_stands": 350,
        "villagers": 650,
        "zombies": 350,
        "cows": 250,
        "items": 0,
        "hopper_pairs": 256,   # 512 active hoppers
        "minecarts": 48,
        "sprint_ticks": 150,
    },
    "L4": {
        "name": "Overload / Raid Event",
        "chunk_half": 32,      # 64x64 = 4,096 chunks
        "rts": 400,
        "armor_stands": 500,
        "villagers": 1100,
        "zombies": 700,
        "cows": 500,
        "items": 0,
        "hopper_pairs": 512,   # 1,024 active hoppers
        "minecarts": 96,
        "sprint_ticks": 100,
    },
    "L5": {
        "name": "Extreme Breaking-Point",
        "chunk_half": 40,      # 80x80 = 6,400 chunks
        "rts": 600,
        "armor_stands": 800,
        "villagers": 1700,
        "zombies": 1100,
        "cows": 700,
        "items": 200,
        "hopper_pairs": 768,   # 1,536 active hoppers
        "minecarts": 128,
        "sprint_ticks": 80,
    },
}

CONFIGS = [
    ("temurin-g1",          temurin_java, ["-XX:+UseG1GC"]),
    ("temurin-genzgc",      temurin_java, ["-XX:+UseZGC"]),
    ("stratum-g1",          stratum_java, ["-XX:StratumProfile=server", "-XX:+UseG1GC"]),
    ("stratum-g1-coh",      stratum_java, ["-XX:StratumProfile=server", "-XX:+UseG1GC", "-XX:+UseCompactObjectHeaders"]),
    ("stratum-genzgc-coh",  stratum_java, ["-XX:StratumProfile=server", "-XX:+UseZGC", "-XX:+UseCompactObjectHeaders"]),
    ("stratum-genshen-coh", stratum_java, ["-XX:StratumProfile=server", "-XX:+UseShenandoahGC", "-XX:ShenandoahGCMode=generational", "-XX:+UseCompactObjectHeaders"]),
]

ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")


def write_tier_datapack(world_dir, tier_id, spec):
    dp_root = os.path.join(world_dir, "world", "datapacks", "stratum_scaling")
    fn_dir = os.path.join(dp_root, "data", "stratum", "function")
    tag_dir = os.path.join(dp_root, "data", "minecraft", "tags", "function")
    os.makedirs(fn_dir, exist_ok=True)
    os.makedirs(tag_dir, exist_ok=True)
    with open(os.path.join(dp_root, "pack.mcmeta"), "w", encoding="utf-8") as f:
        f.write('{"pack":{"pack_format":61,"description":"Stratum VM 5-Tier Scaling Stress Datapack"}}\n')
    with open(os.path.join(tag_dir, "tick.json"), "w", encoding="utf-8") as f:
        f.write('{"values":["stratum:tier_tick"]}\n')

    lines = [
        "execute as @e[type=armor_stand] at @s run tp @s ~ ~ ~ ~15 ~",
        "execute as @e[type=armor_stand] run data modify entity @s CustomName set value '{\"text\":\"StratumScale\"}'",
        "execute as @e[type=villager] at @s run particle crit ~ ~1 ~ 0.2 0.2 0.2 0.01 1",
    ]
    if tier_id in ("L2", "L3", "L4", "L5"):
        lines.append("scoreboard players add @e[type=villager] stratum_tick 1")
    if tier_id in ("L3", "L4", "L5"):
        lines.append("execute as @e[type=zombie] at @s if entity @e[type=villager,distance=..16] run scoreboard players add @s stratum_tick 1")
    if tier_id in ("L4", "L5"):
        lines.append("execute as @e[type=villager] run data modify entity @s CustomName set value '{\"text\":\"StratumVillager\"}'")
        lines.append("execute as @e[type=cow] at @s if entity @e[type=cow,distance=..8] run scoreboard players add @s stratum_tick 1")
    if tier_id == "L5":
        lines.append("execute as @e[type=zombie] run data modify entity @s CustomName set value '{\"text\":\"StratumZombie\"}'")

    with open(os.path.join(fn_dir, "tier_tick.mcfunction"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def pregenerate_tier_world(tier_id, spec):
    seed_dir = os.path.join(work_dir, f"world-seed-{tier_id}")
    if os.path.isdir(os.path.join(seed_dir, "world")):
        return seed_dir
    shutil.rmtree(seed_dir, ignore_errors=True)
    os.makedirs(seed_dir, exist_ok=True)
    with open(os.path.join(seed_dir, "eula.txt"), "w", encoding="utf-8") as f:
        f.write("eula=true\n")
    with open(os.path.join(seed_dir, "server.properties"), "w", encoding="utf-8") as f:
        f.write(
            "level-seed=424242\n"
            "online-mode=false\n"
            "view-distance=16\n"
            "simulation-distance=12\n"
            f"motd=Stratum VM 25 Scaling {tier_id}\n"
            "spawn-protection=0\n"
            "max-tick-time=-1\n"
            "allow-nether=false\n"
        )
    with open(os.path.join(seed_dir, "spigot.yml"), "w", encoding="utf-8") as f:
        f.write(
            "settings:\n"
            "  timeout-time: 600\n"
            "  restart-on-crash: false\n"
            "world-settings:\n"
            "  default:\n"
            "    max-entity-collisions: 16\n"
        )
    write_tier_datapack(seed_dir, tier_id, spec)

    print(f"[scaling] Pre-generating deterministic world for {tier_id} ({spec['name']})...", flush=True)
    p = subprocess.Popen(
        [temurin_java, f"-Xms{heap}", f"-Xmx{heap}", "-XX:+UseG1GC", "-jar", paper_jar, "--nogui"],
        cwd=seed_dir, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1
    )

    tail = collections.deque(maxlen=60)
    save_sent = threading.Event()
    save_done = threading.Event()

    def send(cmd):
        try:
            p.stdin.write(cmd + "\n")
            p.stdin.flush()
        except OSError:
            pass

    def feed_commands():
        cmds = [
            "gamerule doDaylightCycle false",
            "gamerule doWeatherCycle false",
            "gamerule doMobSpawning false",
            f"gamerule randomTickSpeed {spec['rts']}",
            "scoreboard objectives add stratum_tick dummy",
        ]
        # Forceload chunks in 16x16 chunk (256x256 block) quadrants
        half_blocks = spec["chunk_half"] * 16
        step = 256
        for bx in range(-half_blocks, half_blocks, step):
            for bz in range(-half_blocks, half_blocks, step):
                x2 = min(bx + step - 1, half_blocks - 1)
                z2 = min(bz + step - 1, half_blocks - 1)
                cmds.append(f"forceload add {bx} {bz} {x2} {z2}")

        # Summon deterministic entities across loaded area
        for i in range(spec["armor_stands"]):
            x = -160 + (i % 25) * 13
            z = -160 + (i // 25) * 13
            cmds.append(f"summon armor_stand {x} 105 {z} {{NoGravity:1b,Invulnerable:1b}}")
        for i in range(spec["villagers"]):
            x = -180 + (i % 30) * 12
            z = -180 + ((i // 30) % 30) * 12
            cmds.append(f"summon villager {x} 105 {z} {{Invulnerable:1b}}")
        for i in range(spec["zombies"]):
            x = -140 + (i % 28) * 10
            z = -140 + ((i // 28) % 28) * 10
            cmds.append(f"summon zombie {x} 105 {z} {{PersistenceRequired:1b,Invulnerable:1b}}")
        for i in range(spec["cows"]):
            x = -120 + (i % 24) * 10
            z = -120 + ((i // 24) % 24) * 10
            cmds.append(f"summon cow {x} 105 {z} {{PersistenceRequired:1b,Invulnerable:1b}}")
        for i in range(spec["items"]):
            x = -60 + (i % 20) * 6
            z = -60 + (i // 20) * 6
            cmds.append(f"summon item {x} 105 {z} {{Age:-32768,Item:{{id:\"minecraft:cobblestone\",count:1}}}}")

        # Active hopper pairs transferring items every cooldown cycle
        for i in range(spec["hopper_pairs"]):
            hx = -160 + (i % 32) * 10
            hz = -160 + (i // 32) * 10
            hy = 120
            cmds.append(f"setblock {hx} {hy} {hz} minecraft:hopper[facing=east]{{Items:[{{Slot:0b,id:\"minecraft:stone\",count:1}}]}} replace")
            cmds.append(f"setblock {hx + 1} {hy} {hz} minecraft:hopper[facing=west] replace")

        # Moving minecarts on closed powered-rail loops
        for i in range(spec["minecarts"]):
            mx = -128 + (i % 16) * 16
            mz = -128 + (i // 16) * 16
            my = 124
            cmds.append(f"fill {mx} {my - 1} {mz} {mx + 4} {my - 1} {mz} minecraft:redstone_block replace")
            cmds.append(f"fill {mx} {my} {mz} {mx + 4} {my} {mz} minecraft:powered_rail[powered=true] replace")
            cmds.append(f"summon minecart {mx + 2} {my + 1} {mz} {{Motion:[0.4d,0.0d,0.0d]}}")

        for c in cmds:
            if p.poll() is not None:
                return
            send(c)
            time.sleep(0.005)

        if p.poll() is not None:
            return
        save_sent.set()
        send("save-all flush")
        save_done.wait(timeout=180.0)
        send("stop")

    done = False
    for raw_line in p.stdout:
        tail.append(raw_line.rstrip("\r\n"))
        line = ANSI_RE.sub("", raw_line)
        if "Done (" in line and not done:
            done = True
            threading.Thread(target=feed_commands, daemon=True).start()
        if save_sent.is_set() and "Saved the game" in line and not save_done.is_set():
            save_done.set()

    save_done.set()
    rc = p.wait(timeout=900)
    if rc != 0:
        print(f"[scaling] Last {len(tail)} lines of pre-generation log for {tier_id}:", file=sys.stderr, flush=True)
        for tline in tail:
            print(tline, file=sys.stderr, flush=True)
        raise RuntimeError(f"World pre-generation failed for {tier_id} (rc={rc})")
    return seed_dir


def parse_gc_log(gc_log_path):
    pauses = []
    merge_roots = []
    safepoints = 0
    ic_buffer_full = 0
    stalls = 0
    stall_ms_total = 0.0
    final_heap_mb = 0.0

    with open(gc_log_path, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            m = re.search(r"Pause[^\n]*?([0-9]+\.[0-9]+)ms", line)
            if m:
                pauses.append(float(m.group(1)))
            mr = re.search(r"Merge Heap Roots:\s*([0-9]+\.[0-9]+)ms", line)
            if mr:
                merge_roots.append(float(mr.group(1)))
            if "Safepoint \"" in line:
                safepoints += 1
                if "ICBufferFull" in line:
                    ic_buffer_full += 1
            st = re.search(r"Allocation Stall[^\n]*?([0-9]+\.[0-9]+)ms", line)
            if st:
                stalls += 1
                stall_ms_total += float(st.group(1))
            hm = re.search(r"([0-9]+)M(?:\([0-9]+%\))?->([0-9]+)M(?:\([0-9]+%\)|\([0-9]+M\))", line)
            if hm:
                final_heap_mb = float(hm.group(2))

    return {
        "stw_gc_count": len(pauses),
        "stw_gc_max_ms": round(max(pauses), 3) if pauses else 0.0,
        "stw_gc_sum_ms": round(sum(pauses), 2) if pauses else 0.0,
        "g1_merge_roots_avg_ms": round(statistics.mean(merge_roots), 3) if merge_roots else None,
        "safepoints": safepoints,
        "ic_buffer_full_safepoints": ic_buffer_full,
        "allocation_stalls": stalls,
        "allocation_stall_ms": round(stall_ms_total, 2),
        "final_heap_mb": round(final_heap_mb, 1),
    }


def run_single_benchmark(tier_id, spec, cfg_label, java_bin, extra_flags, seed_dir):
    run_id = f"{tier_id}-{cfg_label}"
    run_dir = os.path.join(work_dir, f"run-{run_id}")
    shutil.rmtree(run_dir, ignore_errors=True)
    shutil.copytree(seed_dir, run_dir)

    out_log = os.path.join(results_dir, f"paper-{run_id}.log")
    gc_log = os.path.join(results_dir, f"paper-{run_id}-gc.log")
    cmd = [
        java_bin,
        f"-Xms{heap}", f"-Xmx{heap}",
        f"-Xlog:gc*,safepoint:file={gc_log}:time,uptime,level,tags",
        *extra_flags,
        "-jar", paper_jar, "--nogui",
    ]
    print(f"[scaling] Running {run_id} (heap={heap}, sprint={spec['sprint_ticks']}t)...", flush=True)

    t_start = time.monotonic()
    boot_sec = 0.0
    mspt_5s = []
    mspt_10s = []
    tps_1m = None
    sprint_mspt = None
    sprint_max_tps = None
    save_start = None
    save_sec = 0.0

    p = subprocess.Popen(
        cmd, cwd=run_dir, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1
    )

    sprint_done = threading.Event()
    save_done = threading.Event()

    def send(c):
        try:
            p.stdin.write(c + "\n")
            p.stdin.flush()
        except OSError:
            pass

    def driver():
        nonlocal save_start
        time.sleep(10.0)  # 10s warmup
        # 28s sustained real-time window
        for i in range(14):
            if p.poll() is not None:
                return
            send("mspt")
            if i == 13:
                send("tps")
            time.sleep(2.0)
        # Uncapped tick sprint
        send(f"tick sprint {spec['sprint_ticks']}t")
        sprint_done.wait(timeout=180.0)
        time.sleep(1.0)
        save_start = time.monotonic()
        send("save-all flush")
        save_done.wait(timeout=120.0)
        send("stop")

    with open(out_log, "w", encoding="utf-8") as lf:
        ready = False
        expect_mspt_next = False
        for raw_line in p.stdout:
            lf.write(raw_line)
            line = ANSI_RE.sub("", raw_line)
            if not ready and "Done (" in line:
                ready = True
                boot_sec = time.monotonic() - t_start
                threading.Thread(target=driver, daemon=True).start()
            if "Server tick times (avg/min/max) from last" in line:
                expect_mspt_next = True
            elif expect_mspt_next:
                parts = re.findall(r"([0-9.]+)/([0-9.]+)/([0-9.]+)", line)
                if parts:
                    mspt_5s.append(tuple(float(x) for x in parts[0]))
                    if len(parts) >= 2:
                        mspt_10s.append(tuple(float(x) for x in parts[1]))
                    expect_mspt_next = False
            if "TPS from last 1m" in line:
                mt = re.search(r"TPS from last 1m[^:]*:\s*\*?([0-9.]+)", line)
                if mt:
                    tps_1m = float(mt.group(1))
            if "Sprint completed" in line:
                ms = re.search(r"([0-9.]+)\s*ticks per second,\s*or\s*([0-9.]+)\s*ms per tick", line)
                if ms:
                    sprint_max_tps = float(ms.group(1))
                    sprint_mspt = float(ms.group(2))
                sprint_done.set()
            if "Saved the game" in line and save_start is not None and not save_done.is_set():
                save_sec = time.monotonic() - save_start
                save_done.set()

    rc = p.wait(timeout=300)
    shutil.rmtree(run_dir, ignore_errors=True)
    gc_stats = parse_gc_log(gc_log)

    last_10s = mspt_10s[-1] if mspt_10s else (0.0, 0.0, 0.0)
    row = {
        "tier": tier_id,
        "tier_name": spec["name"],
        "config": cfg_label,
        "rc": rc,
        "boot_s": round(boot_sec, 2),
        "rt_5s_avg_ms": round(statistics.mean([x[0] for x in mspt_5s]), 2) if mspt_5s else 0.0,
        "rt_10s_avg_ms": round(last_10s[0], 2),
        "rt_10s_min_ms": round(last_10s[1], 2),
        "rt_10s_max_ms": round(last_10s[2], 2),
        "tps_1m": round(tps_1m, 2) if tps_1m is not None else None,
        "sprint_mspt": round(sprint_mspt, 2) if sprint_mspt is not None else None,
        "sprint_max_tps": round(sprint_max_tps, 1) if sprint_max_tps is not None else None,
        "save_all_s": round(save_sec, 2),
        **gc_stats,
    }
    print(f"[RESULT] {run_id}: {json.dumps(row)}", flush=True)
    return row


def run_aot_boot_bench(seed_dir):
    aot_results = []
    for label, flags in [
        ("stratum-g1-aot",     ["-XX:StratumProfile=server", "-XX:+UseG1GC"]),
        ("stratum-g1-coh-aot", ["-XX:StratumProfile=server", "-XX:+UseG1GC", "-XX:+UseCompactObjectHeaders"]),
    ]:
        aot_file = os.path.join(work_dir, f"{label}.aot")
        if os.path.exists(aot_file):
            os.remove(aot_file)
        for phase, aot_flag in [("train", f"-XX:AOTCacheOutput={aot_file}"), ("cached", f"-XX:AOTCache={aot_file}")]:
            run_dir = os.path.join(work_dir, f"aot-{label}-{phase}")
            shutil.rmtree(run_dir, ignore_errors=True)
            shutil.copytree(seed_dir, run_dir)
            t0 = time.monotonic()
            boot_s = 0.0
            p = subprocess.Popen(
                [stratum_java, f"-Xms{heap}", f"-Xmx{heap}", *flags, aot_flag, "-jar", paper_jar, "--nogui"],
                cwd=run_dir, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1
            )
            for line in p.stdout:
                if "Done (" in line and boot_s == 0.0:
                    boot_s = time.monotonic() - t0
                    p.stdin.write("stop\n")
                    p.stdin.flush()
            rc = p.wait(timeout=300)
            shutil.rmtree(run_dir, ignore_errors=True)
            aot_results.append({"config": label, "phase": phase, "boot_s": round(boot_s, 2), "rc": rc})
        if os.path.exists(aot_file):
            os.remove(aot_file)
    return aot_results


def write_outputs(all_rows, aot_boot_rows):
    with open(os.path.join(results_dir, "results.json"), "w", encoding="utf-8") as jf:
        json.dump({"runs": all_rows, "aot_boot": aot_boot_rows}, jf, indent=2)

    if all_rows:
        fieldnames = list(all_rows[0].keys())
        with open(os.path.join(results_dir, "results.csv"), "w", newline="", encoding="utf-8") as cf:
            w = csv.DictWriter(cf, fieldnames=fieldnames)
            w.writeheader()
            w.writerows(all_rows)

    md_lines = [
        "# Stratum VM 25 — GCP 5-Tier PaperMC Scaling Results",
        "",
        f"- Heap: `{heap}` | Tiers: `{', '.join(tiers)}`",
        "",
        "| Tier | Config | rc | Boot (s) | RT 5s (ms) | RT 10s (avg/min/max) | 1m TPS | Sprint (ms/t) | save-all (s) | STW GC (n/max/sum) | G1 MergeRoots | Safepoints (IC) | Stalls | Final Heap |",
        "| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for r in all_rows:
        mr = f"{r['g1_merge_roots_avg_ms']} ms" if r["g1_merge_roots_avg_ms"] is not None else "—"
        sp = f"{r['sprint_mspt']} ms" if r["sprint_mspt"] is not None else "—"
        tps = f"{r['tps_1m']}" if r["tps_1m"] is not None else "—"
        md_lines.append(
            f"| {r['tier']} | {r['config']} | {r['rc']} | {r['boot_s']} | {r['rt_5s_avg_ms']} | "
            f"{r['rt_10s_avg_ms']}/{r['rt_10s_min_ms']}/{r['rt_10s_max_ms']} | {tps} | {sp} | "
            f"{r['save_all_s']} | {r['stw_gc_count']}/{r['stw_gc_max_ms']}/{r['stw_gc_sum_ms']} | "
            f"{mr} | {r['safepoints']} ({r['ic_buffer_full_safepoints']}) | {r['allocation_stalls']} | {r['final_heap_mb']} MB |"
        )

    if aot_boot_rows:
        md_lines.extend(["", "## JEP 514/515 AOTCache Boot Comparison", "", "| Config | Phase | Boot (s) | rc |", "| :--- | :--- | ---: | ---: |"])
        for a in aot_boot_rows:
            md_lines.append(f"| {a['config']} | {a['phase']} | {a['boot_s']} | {a['rc']} |")

    with open(os.path.join(results_dir, "SUMMARY.md"), "w", encoding="utf-8") as mf:
        mf.write("\n".join(md_lines) + "\n")


all_rows = []
first_seed = None
for tid in tiers:
    spec = TIER_SPECS[tid]
    seed_dir = pregenerate_tier_world(tid, spec)
    if first_seed is None:
        first_seed = seed_dir
    for cfg_label, java_bin, flags in CONFIGS:
        row = run_single_benchmark(tid, spec, cfg_label, java_bin, flags, seed_dir)
        all_rows.append(row)
    write_outputs(all_rows, [])

aot_boot_rows = run_aot_boot_bench(first_seed) if (enable_aot_boot and first_seed) else []
write_outputs(all_rows, aot_boot_rows)
PYDRIVER

tar -C "$WORK" -czf "$HOME/stratum-gcp-scaling-results.tar.gz" results
log "DONE! Packed ~/stratum-gcp-scaling-results.tar.gz"
REMOTE_EOF

echo "[gcp-scaling] Creating ephemeral VM '$VM_NAME'..."
gcloud "${CREATE_ARGS[@]}"
VM_CREATED="1"

echo "[gcp-scaling] Waiting for SSH on '$VM_NAME'..."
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

echo "[gcp-scaling] Uploading remote scaling runner script..."
gcloud compute scp --project="$GCP_PROJECT" --zone="$GCP_ZONE" --quiet "$REMOTE_SCRIPT" "${VM_NAME}:remote-paper-scaling.sh"

if [ -n "$STRATUM_TAR" ]; then
  echo "[gcp-scaling] Uploading Stratum VM 25 tarball ($(du -h "$STRATUM_TAR" | cut -f1))..."
  gcloud compute scp --project="$GCP_PROJECT" --zone="$GCP_ZONE" --quiet "$STRATUM_TAR" "${VM_NAME}:stratum-jdk-linux-x64.tar.gz"
fi

echo "[gcp-scaling] Running 5-tier progressive-load PaperMC scaling suite on '$VM_NAME'..."
gcloud compute ssh "$VM_NAME" \
  --project="$GCP_PROJECT" \
  --zone="$GCP_ZONE" \
  --quiet \
  --command="chmod +x ~/remote-paper-scaling.sh && GIT_REF='$GIT_REF' PAPER_VERSION='$PAPER_VERSION' PAPER_HEAP='$PAPER_HEAP' TIERS='$TIERS' STRATUM_URL='$STRATUM_URL' BUILD_LTO='$BUILD_LTO' BUILD_PGO='$BUILD_PGO' ENABLE_AOT_BOOT='$ENABLE_AOT_BOOT' ~/remote-paper-scaling.sh"

mkdir -p "$OUT_DIR"
echo "[gcp-scaling] Downloading results to $OUT_DIR..."
gcloud compute scp --project="$GCP_PROJECT" --zone="$GCP_ZONE" --quiet "${VM_NAME}:stratum-gcp-scaling-results.tar.gz" "$OUT_DIR/results.tar.gz"
tar -xzf "$OUT_DIR/results.tar.gz" -C "$OUT_DIR"
rm -f "$OUT_DIR/results.tar.gz"

echo ""
echo "========================================================================"
echo " 5-Tier PaperMC Scaling Results downloaded to: $OUT_DIR/results"
echo "========================================================================"
cat "$OUT_DIR/results/SUMMARY.md"
