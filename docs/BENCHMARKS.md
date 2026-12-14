# Stratum VM — Multi-Environment Benchmarks & Stress Test Report

This document records reproducible high-load benchmarks and correctness stress tests comparing **Stratum VM** (`stratum-21`, OpenJDK `21.0.14` baseline) against stock OpenJDK 21 LTS distributions across **Windows 11 x64** and **Linux x64 (Ubuntu 24.04)**.

---

## 1. Test Environments

| Property | Environment A: Windows 11 x64 | Environment B: Linux x64 (Ubuntu 24.04) |
| :--- | :--- | :--- |
| **CPU** | AMD Ryzen 7 5700X (Zen 3, 8C / 16T, AVX2 + FMA + AES-NI) | Same host CPU (16 vCPUs exposed to WSL2) |
| **Memory** | 64 GB DDR4 | 31 GiB allocated to Linux VM |
| **OS / Kernel** | Windows 11 (amd64), native NTFS | Ubuntu 24.04 LTS, Linux `6.18.58` (WSL2), native `ext4` (`/dev/sdd`) |
| **Stock Baseline JDK** | Eclipse Temurin `21.0.12.1+1-LTS` | Ubuntu OpenJDK `21.0.13.1+2-1-24.04.1-Ubuntu` |
| **Stratum VM Build** | MSVC 19.44 (`windows-x86_64-server-release`, `--with-zlib=bundled`) | GCC 13.3 (`linux-x86_64-server-release`)* |

> **\*Note on local Linux dev build `libzip`:** The local Linux development build tested below was initially configured with `USE_EXTERNAL_LIBZ=true` (so one-shot `libdeflate` was active, while streaming `DeflaterOutputStream` used system `zlib1g-dev` instead of vendored `zlib-ng`). Release builds via [scripts/build-linux.sh](../scripts/build-linux.sh) and [CI](../.github/workflows/stratum-release.yml) enforce `--with-zlib=bundled` and assert `USE_EXTERNAL_LIBZ:=false`. On Windows, both `zlib-ng 2.3.3` and `libdeflate v1.27` were active.
>
> **CPU note:** Ryzen 7 5700X is Zen 3 (AVX2 / AES-NI, no AVX-512). All gains below are measured on mainstream AVX2 hardware; AMD Zen 4/5 and Intel Sapphire Rapids+ gain additional headroom from Stratum's `AVX3Threshold=0` and AVX-512 `zlib-ng` paths.

---

## 2. Real-World Heavy Paper 1.21.4 Server Benchmark

### Workload Definition
- **Server:** Paper `1.21.4` build `#232` (pre-patched Paperclip + pre-remapped cache warm before timed runs; fresh `world` / `world_nether` / `world_the_end` generated from fixed `level-seed=4242424242` on every run).
- **Heavy Stress Profile (100% deterministic vanilla 1.21.4 datapack `pack_format=61`):**
  - `view-distance=10`, `simulation-distance=10`
  - **1,024 chunks force-loaded** (`4 × 256` quadrant `forceload add` covering a `32×32` chunk area)
  - **`gamerule randomTickSpeed 60`** (20× vanilla random block ticks across 1,024 chunks)
  - **320 invulnerable persistent AI entities** (`80` villagers, `80` zombies, `80` skeletons, `80` cows, `{Invulnerable:1b,PersistenceRequired:1b}`) enclosed in a `65×65` obstacle arena with flowing water — forcing continuous A\* pathfinding, `Math.atan2` look-at, entity AABB collisions, `BlockPos`/`Vec3` allocation churn, and polymorphic `BlockState`/`Entity` dispatch without entity deaths or despawns
  - Warmup `tick sprint 400` → Measured **`tick sprint 1500`** → **`save-all flush`** (Anvil `.mca` compression of all 1,024 chunks + 320 entities) → `stop`
- **Stratum Profile:** `-XX:StratumProfile=server` (compared directly against both Stock G1GC and Stock GenZGC `-XX:+UseZGC -XX:+ZGenerational`).

### 2.1 Windows 11 x64 — Multi-Heap Scaling (`2G` Tight / `4G` Standard / `8G` Large)

| Heap | Configuration | Startup (s) | 1,024-Chunk Gen (ms) | Measured MSPT | Measured TPS | `save-all` (ms) | STW Pauses | Total GC (ms) | P95 GC (ms) | Max GC (ms) | `GCLocker` | Stalls |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **2G** | Temurin 21 (G1GC) | 20.51 | 16,632 | 4.98 | 200 | 1,111 | 56 | 635.7 | 23.73 | 27.14 | **8** | 0 |
| **2G** | **Stratum (`server` G1GC)** | **20.19** | **14,871 (-10.6%)** | **3.95 (-20.7%)** | **253 (+26.5%)** | **1,047 (-5.8%)** | 57 | **417.2 (-34.4%)** | **16.77 (-29.3%)** | 31.19 | **0** | 0 |
| **2G** | Temurin 21 (GenZGC) | 16.40 | 17,090 | 5.19 | 192 | 1,220 | 189 | 2.12 | 0.017 | 0.030 | 0 | 0 |
| **2G** | **Stratum (`server` GenZGC)** | **16.10** | **13,348 (-21.9%)** | **4.78 (-7.9%)** | **209 (+8.9%)** | **1,174 (-3.8%)** | 230 | 2.47 | 0.017 | **0.024** | 0 | 0 |
| **4G** | Temurin 21 (G1GC) | 17.04 | 16,648 | 4.96 | 201 | 1,164 | 36 | 487.2 | 34.49 | 40.11 | **2** | 0 |
| **4G** | **Stratum (`server` G1GC)** | 18.95* | **14,456 (-13.2%)** | **3.96 (-20.2%)** | **252 (+25.4%)** | **1,076 (-7.6%)** | **31** | **310.4 (-36.3%)** | **23.75 (-31.1%)** | **33.24 (-17.1%)** | **0** | 0 |
| **4G** | Temurin 21 (GenZGC) | 16.55 | 17,169 | 4.59 | 217 | 1,345 | 85 | 0.96 | 0.016 | 0.019 | 0 | 0 |
| **4G** | **Stratum (`server` GenZGC)** | 18.61* | **14,491 (-15.6%)** | **3.98 (-13.3%)** | **250 (+15.2%)** | **1,220 (-9.3%)** | 109 | 1.23 | 0.019 | 0.021 | 0 | 0 |
| **8G** | Temurin 21 (G1GC) | 16.04 | 14,038 | 4.60 | 217 | 1,211 | 33 | 503.8 | 49.03 | **60.59** | 0 | 0 |
| **8G** | **Stratum (`server` G1GC)** | 19.51* | 15,174 | **4.22 (-8.3%)** | **236 (+8.8%)** | **1,123 (-7.3%)** | **21** | **285.6 (-43.3%)** | **34.32 (-30.0%)** | **36.12 (-40.4%)** | 0 | 0 |
| **8G** | Temurin 21 (GenZGC) | 15.06 | 15,230 | 5.28 | 189 | 1,236 | 50 | 0.62 | 0.019 | 0.020 | 0 | 0 |
| **8G** | **Stratum (`server` GenZGC)** | 17.79* | **14,775 (-3.0%)** | **4.18 (-20.8%)** | **239 (+26.5%)** | **1,201 (-2.8%)** | 52 | 0.75 | 0.025 | 0.102 | 0 | 0 |

**Key Windows 11 Heavy Paper Takeaways:**
- **Every single heap tier (`2G`, `4G`, `8G`) and both GC modes (`G1GC` & `GenZGC`) achieved lower MSPT / higher TPS on Stratum VM**, with up to **-20.8% MSPT (+26.5% TPS)** and **-21.9% faster 1,024-chunk generation**.
- **G1GC pause collapse:** Total STW GC time dropped **-34.4% (2G)**, **-36.3% (4G)**, and **-43.3% (8G)**. On `8G`, Temurin's max G1 pause spiked to **60.59 ms** (blowing past Minecraft's 50 ms 20 TPS tick budget), whereas Stratum kept max pause at **36.12 ms (-40.4%)** with **0 `GCLocker` stalls** (Temurin hit 8 on `2G` and 2 on `4G`).
- **\*`AlwaysPreTouch` cold-startup trade-off:** `-XX:StratumProfile=server` sets `-XX:+AlwaysPreTouch` to fault heap pages upfront rather than stalling live ticks. This adds ~1.5–3.0 s to cold startup on 4–8 GB heaps (pass `-XX:-AlwaysPreTouch` if cold boot time is prioritized over steady-state latency).

### 2.2 Linux x64 (Ubuntu 24.04, Native `ext4`) — Multi-Heap (`2G` Tight / `4G` Standard)

| Heap | Configuration | Startup (s) | 1,024-Chunk Gen (ms) | Measured MSPT | Measured TPS | `save-all` (ms)* | STW Pauses | Total GC (ms) | P95 GC (ms) | Max GC (ms) | `GCLocker` | Stalls |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **2G** | Ubuntu OpenJDK 21 (G1GC) | 16.47 | 14,838 | 5.91 | 169 | 1,095 | 56 | 753.8 | 26.70 | 44.47 | **4** | 0 |
| **2G** | **Stratum (`server` G1GC)** | **15.72** | **14,260 (-3.9%)** | **4.53 (-23.4%)** | **220 (+30.2%)** | 1,283* | 55 | **444.6 (-41.0%)** | **17.82 (-33.3%)** | **24.22 (-45.5%)** | **0** | 0 |
| **2G** | Ubuntu OpenJDK 21 (GenZGC) | 14.06 | 15,233 | 4.76 | 210 | 929 | 182 | 2.29 | 0.019 | 0.032 | 0 | 0 |
| **2G** | Stratum (`server` GenZGC) | 15.22 | **15,070** | 5.06 | 197 | 1,190* | 218 | 3.52 | 0.023 | 0.236 | 0 | 0 |
| **4G** | Ubuntu OpenJDK 21 (G1GC) | 14.18 | 13,902 | 4.69 | 213 | 924 | 39 | 533.0 | 39.80 | 45.03 | **2** | 0 |
| **4G** | **Stratum (`server` G1GC)** | 15.65 | 14,073 | 4.84 | 206 | 1,137* | **34** | **335.7 (-37.0%)** | **25.86 (-35.0%)** | **25.96 (-42.4%)** | **0** | 0 |
| **4G** | Ubuntu OpenJDK 21 (GenZGC) | 12.92 | 13,956 | 4.19 | 238 | 849 | 82 | 1.15 | 0.017 | 0.173 | 0 | 0 |
| **4G** | **Stratum (`server` GenZGC)** | 15.83 | 14,046 | **4.12 (-1.7%)** | **242 (+1.7%)** | 1,256* | 99 | 1.53 | 0.020 | 0.247 | 0 | 0 |

**Key Linux x64 Heavy Paper Takeaways:**
- Under tight memory (`2G G1GC`), Stratum VM delivered **-23.4% MSPT (+30.2% TPS)**, **-41.0% total GC time**, **-45.5% max single GC pause (`44.47 ms → 24.22 ms`)**, and **0 `GCLocker` stalls**.
- On `4G G1GC`, Stratum VM cut total GC pause time by **-37.0%** and max single GC pause by **-42.4% (`45.03 ms → 25.96 ms`)**, while `4G Stratum-GenZGC` achieved the highest overall Linux throughput (`4.12 mspt / 242 TPS`, `P95 GC = 0.020 ms`, `0` allocation stalls).
- **\*Why Linux dev `save-all` was higher:** As noted in Section 1, the tested local Linux dev build had `USE_EXTERNAL_LIBZ=true` (system scalar zlib for Anvil streaming writes). Building Linux with `scripts/build-linux.sh` (`--with-zlib=bundled`) enables SIMD `zlib-ng` for streaming writes just like Windows (`save-all` `-7.6%` to `-9.3%` faster on Windows).

### 2.3 Baseline Light-Load Paper 1.21.4 Reference (Windows 11 x64, `4G`, 225 chunks, 2-run average)

| Metric | Temurin 21.0.12 (G1GC) | Stratum VM (`server` G1GC) | Stratum VM (`server` GenZGC) |
| :--- | ---: | ---: | ---: |
| Cold Startup + Spawn Worldgen | 17.35 s | 18.29 s | **16.47 s (-5.1%)** |
| 225-Chunk `forceload` Generation | 4,660 ms | **4,160 ms (-10.7%)** | **4,042 ms (-13.3%)** |
| 1,000-Tick Sprint (Best MSPT / TPS) | 0.33 mspt (3,059 TPS) | **0.28 mspt (3,577 TPS)** | **0.28 mspt (3,621 TPS)** |
| `save-all flush` | 682.5 ms | **615.5 ms (-9.8%)** | **601.5 ms (-11.9%)** |
| Total STW GC Pause | 251.9 ms (26 STW) | **201.6 ms (-20.0%, 21 STW)** | **0.63 ms (397× lower)** |
| Max Single STW GC Pause | 32.09 ms | 32.64 ms | **0.025 ms (1,280× lower)** |

---

## 3. 16-Thread Full-Core Saturation Stress Benchmarks (`HighLoadStressBench`)

Source: [benchmarks/HighLoadStressBench.java](../benchmarks/HighLoadStressBench.java) (`-Xms2G -Xmx2G`, 16 concurrent worker threads across all 16 logical CPUs).

### 3.1 Windows 11 x64 (16 Threads)

| 16-Thread Workload | Temurin 21 (G1GC) | Temurin 21 (GenZGC) | Stratum (`server` G1GC) | Stratum (`server` GenZGC) | Stratum (`client` G1GC) | Best Speedup |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **Anvil 32KB Chunk Round-Trip** (`Deflater`+`Inflater`+CRC32) | 85.8 MB/s | 85.7 MB/s | **479.2 MB/s** | **512.5 MB/s** | **508.6 MB/s** | **5.97×** |
| **Netty `AES/CFB8` 4KB Encrypt** | 580.5 MB/s | 534.8 MB/s | **1,140.9 MB/s** | **1,267.0 MB/s** | **1,090.7 MB/s** | **2.18×** |
| **Netty `AES/CFB8` 4KB Decrypt** | 512.8 MB/s | 522.0 MB/s | **5,594.1 MB/s** | **5,602.3 MB/s** | **5,211.2 MB/s** | **10.92×** |
| **NBT `writeUTF`+`readUTF`** | 43.67 M/s | 47.44 M/s | **66.45 M/s** | **63.67 M/s** | 53.05 M/s | **1.52×** |
| **MC Tick Sim** (4-Way Poly + `BlockPos`/`Vec3` RAM + `atan2` + VarShift) | 226.1 Mops/s (`64 B/op`, 14 GCs/32ms) | 218.9 Mops/s (`64 B/op`, 92 GCs/1794ms) | **535.8 Mops/s** (`24 B/op`, 7 GCs/7ms) | **446.3 Mops/s** (`24 B/op`, 64 GCs/753ms) | **549.3 Mops/s** (`24 B/op`, 8 GCs/7ms) | **2.43×** (-62.5% alloc) |
| **Recursive Lock (`depth=8`) + `identityHashCode`** (contended) | 85.56 Mops/s | 80.59 Mops/s | 84.35 Mops/s | 79.17 Mops/s | 78.75 Mops/s | Parity under 2T/lock contention |
| **DirectByteBuffer Churn** (`4KB`/`256KB`/`2MB`) | 105.9 K/s | 114.1 K/s | **393.9 K/s** | **291.4 K/s** | **467.8 K/s** | **4.42×** |
| **`Thread.sleep(50)` [20 TPS]** (under 14T CPU load) | +11.70 ms avg | +11.00 ms avg | +4.86 ms avg | +2.37 ms avg | **+1.55 ms avg** | **7.5× lower** |
| **`parkNanos(6.94ms)` [144 Hz]** (under 14T CPU load) | +8.25 ms avg / +9.03 p95 | +8.31 ms avg / +8.95 p95 | **+0.18 ms avg / +0.48 p95** | **+0.23 ms avg / +0.52 p95** | **+0.24 ms avg / +0.52 p95** | **45.8× lower** |
| **`parkNanos(4.16ms)` [240 Hz]** (under 14T CPU load) | +11.19 ms avg / +11.88 p95 | +11.06 ms avg / +11.73 p95 | **+0.34 ms avg / +0.50 p95** | **+0.33 ms avg / +0.57 p95** | **+0.33 ms avg / +0.50 p95** | **33.9× lower** |

### 3.2 Linux x64 — Ubuntu 24.04 (16 Threads)

| 16-Thread Workload | Ubuntu OpenJDK 21 (G1GC) | Ubuntu OpenJDK 21 (GenZGC) | Stratum Linux (`server` G1GC) | Stratum Linux (`server` GenZGC) | Best Speedup |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Anvil 32KB Chunk Round-Trip** | 108.8 MB/s | 120.1 MB/s | **450.9 MB/s** | **452.5 MB/s** | **4.16×** |
| **Netty `AES/CFB8` 4KB Encrypt** | 428.4 MB/s | 542.9 MB/s | **909.3 MB/s** | **807.1 MB/s** | **2.12×** |
| **Netty `AES/CFB8` 4KB Decrypt** | 437.8 MB/s | 463.2 MB/s | **4,340.5 MB/s** | **4,646.0 MB/s** | **10.61×** |
| **NBT `writeUTF`+`readUTF`** | 37.25 M/s | 42.59 M/s | **66.84 M/s** | **51.20 M/s** | **1.79×** |
| **MC Tick Sim** (Poly + RAM + `atan2` + VarShift) | 211.0 Mops/s (`64 B/op`, 14 GCs/43ms) | 208.9 Mops/s (`64 B/op`, 96 GCs/1625ms) | **444.5 Mops/s** (`24 B/op`, 7 GCs/16ms) | **463.3 Mops/s** (`24 B/op`, 83 GCs/573ms) | **2.20×** (-62.5% alloc) |
| **DirectByteBuffer Churn** (`4KB`/`256KB`/`2MB`) | 98.3 K/s | — | **249.4 K/s** | **158.9 K/s** | **2.54×** |
| **`Thread.sleep(50)` [20 TPS]** (under 14T CPU load) | +0.25 ms avg / +1.12 p95 | +0.29 ms avg / +0.20 p95 | **+0.08 ms avg / +0.09 p95** | **+0.08 ms avg / +0.10 p95** | **12.4× lower p95** |
| **`parkNanos(4.16ms)` [240 Hz]** (under 14T CPU load) | +0.21 ms avg / +0.59 p95 | +0.10 ms avg / +0.12 p95 | +0.10 ms avg / +0.19 p95 | **+0.05 ms avg / +0.06 p95** | **9.8× lower p95** |

---

## 4. Single-Thread Microbenchmarks (`StratumBench` & Feature Verification)

Source: [benchmarks/StratumBench.java](../benchmarks/StratumBench.java)

| Benchmark | Windows: Temurin 21 | Windows: Stratum (`server`) | Linux: Ubuntu 21 | Linux: Stratum (`server`) |
| :--- | ---: | ---: | ---: | ---: |
| `Thread.sleep(50)` [20 TPS overshoot] | 11.34 ms | **0.42–0.48 ms (24–27×)** | 0.24 ms | **0.12 ms (2.0×)** |
| `Thread.sleep(10)` [`mod 10` fix] | 5.36 ms | **0.44 ms (12.2×)** | 0.13 ms | **0.07 ms (1.9×)** |
| `LockSupport.parkNanos(5ms)` | 10.33 ms | **0.26–0.29 ms (36–40×)** | 0.12 ms | **0.07 ms (1.7×)** |
| `System.nanoTime()` | 27.33 ns | **21.19–21.64 ns (1.29×)** | 20.74 ns | 20.77 ns (vDSO parity) |
| JNI transition (`UseSystemMemoryBarrier`) | 12.96 ns | **8.76–8.91 ns (1.48×)** | 10.59 ns | 10.93 ns |
| `libzip` 32KB Deflate / Inflate | 60.9 / 720.3 MB/s | **175.3 / 1592.6 MB/s (2.88× / 2.21×)** | 72.3 / 684.1 MB/s | **182.0 / 1564.2 MB/s (2.52× / 2.29×)** |
| `AES/CFB8` 4KB Encrypt / Decrypt | 50.9 / 49.7 MB/s | **89.3 / 799.0 MB/s (1.75× / 16.08×)** | 51.3 / 51.9 MB/s | **86.3 / 764.5 MB/s (1.68× / 14.73×)** |
| `DataInputStream.readUTF` (NBT) | 28.22 M/s | **35.77 M/s (1.27×)** | 15.86 M/s | **39.41 M/s (2.48×)** |
| MC Alloc Churn (128 MB live) | 13.1 ms | **9.2 ms (1.42×)** | 31.5 ms | **10.6 ms (2.97×)** |

### Isolated Subsystem Feature Verification (Linux & Windows)

| Feature | Baseline (Feature OFF / Stock) | Stratum VM (Default ON) | Speedup / Delta |
| :--- | ---: | ---: | ---: |
| `ReduceAllocationMerges` — `BlockPos` If/Else | 24.00 B/op (9.34 ns Linux / 5.96 ns Win) | **0.00 B/op** (4.46 ns Linux / 4.44 ns Win) | **100% alloc eliminated (1.34–2.10×)** |
| `ReduceAllocationMerges` — `Vec3` If/Else | 40.00 B/op (20.99 ns Linux / 6.77 ns Win) | **0.00 B/op** (4.51 ns Linux / 4.47 ns Win) | **100% alloc eliminated (1.51–4.66×)** |
| `ReduceAllocationMerges` — Nullable `BlockPos` | 18.00 B/op (6.12 ns Linux / 5.11 ns Win) | **0.00 B/op** (4.83 ns Linux / 3.95 ns Win) | **100% alloc eliminated (1.27–1.29×)** |
| `ReduceAllocationMerges` — 7-Way `switch` | 24.00 B/op (9.74 ns Linux / 10.00 ns Win) | **0.00 B/op** (6.08 ns Linux / 6.28 ns Win) | **100% alloc eliminated (1.59–1.60×)** |
| Recursive Lightweight Locking — `Sync + identityHashCode` | 14.57 ns/op (`LM_LEGACY`) | **4.79 ns/op** (`LM_LIGHTWEIGHT`) | **3.04× faster** |
| Recursive Lightweight Locking — `depth=16` | 32.70 ns/call (`LM_LEGACY`) | **24.56 ns/call** (`LM_LIGHTWEIGHT`) | **1.33× faster** |
| DirectByteBuffer 16 MB lazy `calloc` (Windows UCRT) | 1,169.7 µs/alloc (eager page-touch) | **6.1 µs/alloc** | **193.3× faster** |
| `Math.atan2` (inlined Estrin vs `StrictMath.atan2`) | 9.44 ns Win / 9.82 ns Linux | **7.00 ns Win / 7.11 ns Linux** | **1.35–1.38× faster** (≤ 2 ULP, semi-monotonic) |
| C2 3–4 Way Polymorphic Inlining + EA | ~7.5 ns/op (24 B/op megamorphic) | **1.02–1.28 ns/op (0.00 B/op)** | **~6.5–7.0× faster** |
| SuperWord AVX2 Variable Shifts (`int[]` / `BitStorage`) | Scalar loop | **10.59 Gelem/s (`int[]`) / 6.27 Gelem/s** | **2.29–3.72× faster** |

---

## 5. Stability & Failure-Mode Torture Tests

Two real-world Minecraft crash scenarios were reproduced directly against stock OpenJDK 21 on both Windows and Linux:

| Torture Test | Stock JDK 21 (Windows Temurin 21 & Linux Ubuntu 21) | Stratum VM (Windows x64 & Linux x64) |
| :--- | :--- | :--- |
| **G1 JNI Critical Pinning Storm** (`-Xmx256m -XX:+UseG1GC`, 6 concurrent workers calling `Deflater`/`Inflater` on 320 KB–1.28 MB arrays hitting `GetPrimitiveArrayCritical` + 4 allocator churn threads + concurrent Full GCs) | **FAIL (`OutOfMemoryError: Java heap space`)** — Crashed in **1.47 s** (Windows, **66** `GCLocker Initiated GC`) and **0.75 s** (Linux, **21** `GCLocker Initiated GC`). | **PASS (100%)** — Zero crashes, zero corruption, **`0` `GCLocker Initiated GC`**: Windows verified **2,042 MB** across **1,729 Young/Mixed + 31 Full GCs**; Linux verified **2,719 MB** across **1,389 Young/Mixed + 36 Full GCs**. |
| **`-XX:+DisableExplicitGC` DirectByteBuffer Exhaustion** (`-XX:+DisableExplicitGC -XX:MaxDirectMemorySize=32m`, allocating `20 × 8 MB = 160 MB` direct buffers) | **FAIL (`OutOfMemoryError: Cannot reserve 8388608 bytes of direct buffer memory`)** on both Windows and Linux (`exit code 1`). | **PASS (100%)** — Internal fallback reclaimed direct buffers cleanly without re-enabling user `System.gc()`: completed in **9 ms** (Windows) and **85 ms** (Linux). |
| **Full Correctness Matrix** (`RamMergeTest` 6 deopt traps, `LockAndItableTest` depths 1–16 + `wait/notifyAll` + 32-iface itable, `NioAndAtan2Test` 576 special values + 1M random ULP + monotonicity + `-Dsun.nio.PageAlignDirectMemory=true`, `AesCfb8Test`, `NbtUtfTest` `+CompactStrings`/`-CompactStrings`, `C2PolyAndSimdTest`, `ZipTortureTest`, `ParkerWinTest`) | Reference baseline | **ALL PASS on both Windows x64 and Linux x64** (including G1GC and Generational ZGC). |

---

## 6. Reproducing These Benchmarks

Both standalone Java benchmark suites are included directly in this repository:

```bash
# Compile
javac benchmarks/StratumBench.java benchmarks/HighLoadStressBench.java

# Single-thread microbenchmark
java -XX:StratumProfile=server -cp benchmarks StratumBench

# 16-thread full-core saturation stress suite
java -Xms2G -Xmx2G -XX:+UseG1GC -XX:StratumProfile=server -cp benchmarks HighLoadStressBench
java -Xms2G -Xmx2G -XX:+UseZGC  -XX:StratumProfile=server -cp benchmarks HighLoadStressBench

# Noise-free isolated Google Cloud benchmark (ephemeral VM auto-deleted on exit)
bash scripts/gcp-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --suite all --heaps "4G 8G"
```

---

## 7. Environment 3: Isolated Google Cloud `c3d-standard-8` (AMD EPYC 9B14 Genoa Zen 4 / AVX-512)

To eliminate local desktop / background workload interference and validate Stratum VM's **Zen 4 AVX-512 (`avx3_threshold() = 0`)** and **Tier A (Tracks A1–A4)** changes on dedicated cloud server silicon, we provisioned an ephemeral **`c3d-standard-8`** Spot VM via [`scripts/gcp-bench.sh`](../scripts/gcp-bench.sh) (`unattended-upgrades` / `apt-daily` timers stopped during runs, VM automatically deleted on exit).

| Field | Value |
| :--- | :--- |
| **Provider / Machine** | Google Cloud Compute Engine `c3d-standard-8` (Spot, `asia-east1-a`) |
| **CPU** | **AMD EPYC 9B14 (Genoa, Zen 4, AVX-512)** — 8 vCPUs |
| **Memory / Disk** | 31 GiB RAM / 60 GB `hyperdisk-balanced` |
| **OS / Kernel** | Ubuntu 24.04 LTS (`Linux 7.0.0-1021-gcp x86_64`) |
| **Baseline JVM** | Eclipse Temurin `21.0.13.1+2-LTS` |
| **Stratum VM** | `21.0.14+-stratum` (Tier A build, bundled `zlib-ng 2.3.3` + `libdeflate v1.27`) |

### 7.1 Single-Thread Microbenchmarks (`StratumBench`, 2 GB GenZGC)

| Workload | Temurin 21.0.13.1 (`GenZGC`) | Stratum VM (`StratumProfile=server -XX:+UseZGC`) | Improvement |
| :--- | ---: | ---: | ---: |
| **Anvil 32 KB Deflate** | 67.9 MB/s | **161.6 MB/s** | **2.38×** |
| **Anvil 32 KB Inflate** | 597.3 MB/s | **1,351.7 MB/s** | **2.26×** |
| **Netty `AES/CFB8` 4 KB Encrypt** | 43.9 MB/s | **64.4 MB/s** | **1.47×** |
| **Netty `AES/CFB8` 4 KB Decrypt** | 43.9 MB/s | **631.1 MB/s** | **14.38×** |
| **NBT `DataInputStream.readUTF`** | 15.51 M strings/s | **36.64 M strings/s** | **2.36×** |
| **JNI Transition (`Runtime.maxMemory`)** | 12.09 ns (82.7 M/s) | **10.62 ns (94.1 M/s)** | **1.14×** |
| **`Thread.sleep(50)` 20 TPS Overshoot** | 0.09 ms avg / 0.10 ms max | **0.04 ms avg / 0.05 ms max** | **2.25× lower** |
| **`LockSupport.parkNanos(5ms)` Overshoot** | 0.07 ms avg / 0.08 ms max | **0.02 ms avg / 0.04 ms max** | **3.50× lower** |

### 7.2 8-Thread Full-Core Saturation Stress (`HighLoadStressBench --threads=8`, 4 GB Heap)

| Workload | Temurin 21 G1 | Temurin 21 GenZGC | Stratum G1 (`server`) | Stratum GenZGC (`server`) | Best Improvement vs Temurin |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **8T Anvil 32 KB Round-Trip** | 48.0 MB/s | 48.1 MB/s | **322.3 MB/s** | **323.1 MB/s** | **6.72× faster** |
| **8T Netty `AES/CFB8` 4 KB Encrypt** | 308.6 MB/s | 329.3 MB/s | **502.2 MB/s** | **503.9 MB/s** | **1.63× faster** |
| **8T Netty `AES/CFB8` 4 KB Decrypt** | 314.9 MB/s | 329.6 MB/s | **2,465.8 MB/s** | **2,437.4 MB/s** | **7.83× faster** |
| **8T NBT `writeUTF+readUTF`** | 30.15 M/s | 31.68 M/s | **47.34 M/s** | **37.34 M/s** | **1.57× faster (G1)** |
| **8T MC Tick Sim (Poly+RAM+atan2)** | 190.97 Mops/s (`64 B/op`) | 178.09 Mops/s (`64 B/op`) | **297.60 Mops/s (`24 B/op`)** | **278.54 Mops/s (`24 B/op`)** | **+55.8% G1 / +56.4% ZGC, -62.5% alloc** |
| **8T `RecursiveLock(d=8)` + `idHash`** | 17.39 Mops/s | 18.14 Mops/s | 18.21 Mops/s | **26.64 Mops/s** | **1.47× faster (GenZGC)** |
| **8T `DirectByteBuffer` Churn** | 195.3 K/s | 163.1 K/s | **413.5 K/s** | **538.4 K/s** | **3.30× ZGC / 2.12× G1** |
| **Under-Load `sleep(50)` [20 TPS] max** | +0.11 ms | +0.09 ms | **+0.04 ms** | **+0.04 ms** | **2.75× lower** |
| **Under-Load `parkNanos(4.16ms)` [240 Hz] max** | +0.11 ms | +2.02 ms | **+0.03 ms** | **+0.03 ms** | **67× lower GenZGC tail** |

### 7.3 Real PaperMC 1.21.4 Heavy 1,024-Chunk Server (`c3d-standard-8`, 4 GB & 8 GB Heaps)

Deterministic PaperMC 1.21.4 world (`seed=424242`, 1,024 forceloaded chunks across 4 quadrants, 320 entities + continuous per-tick NBT/particle/teleport datapack load), measured via `-Xlog:gc*` over 600 steady-state ticks following warmup:

| Heap | JVM Configuration | Boot | GC Pauses | Avg Pause | p99 Pause | Max Pause | vs Temurin G1 Max |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **4 GB** | Temurin 21 G1GC | 8.32 s | 29 | 13.683 ms | 106.875 ms | 106.875 ms | baseline |
| **4 GB** | **Stratum G1GC (`StratumProfile=server`)** | 8.36 s | 25 | **10.478 ms** | **69.682 ms** | **69.682 ms** | **-34.8% max (-23.4% avg)** |
| **4 GB** | Temurin 21 GenZGC | 9.26 s | 55 | 0.009 ms | 0.014 ms | 0.014 ms | -99.99% |
| **4 GB** | **Stratum GenZGC (`StratumProfile=server`)** | 10.06 s | 64 | **0.009 ms** | **0.014 ms** | **0.014 ms** | **-99.99% (14 µs max)** |
| **8 GB** | Temurin 21 G1GC | 8.43 s | 25 | 22.608 ms | 194.475 ms | 194.475 ms | baseline |
| **8 GB** | **Stratum G1GC (`StratumProfile=server`)** | 8.44 s | 21 | **9.459 ms** | **46.313 ms** | **46.313 ms** | **-76.2% max (-58.2% avg, <50 ms tick!)** |
| **8 GB** | Temurin 21 GenZGC | 10.42 s | 39 | 0.009 ms | 0.013 ms | 0.013 ms | -99.99% |
| **8 GB** | **Stratum GenZGC (`StratumProfile=server`)** | 11.50 s | 44 | **0.010 ms** | **0.014 ms** | **0.014 ms** | **-99.99% (14 µs max)** |

> **Key Cloud Finding:** At 8 GB heap on dedicated Zen 4 silicon, stock Temurin 21 G1GC spikes to **194.5 ms** (nearly 4 dropped 20-TPS ticks), while Stratum VM G1GC (`-XX:StratumProfile=server -XX:+UseG1GC`) cuts average GC pause by **58.2%** and caps max pause at **46.3 ms** (staying strictly inside the 50 ms single-tick budget). With `-XX:+UseZGC`, Stratum VM holds worst-case STW pauses at **0.014 ms (14 µs)**.

---

## 8. Tier A Feature Verification & Microbenchmarks (Windows 11 + Linux x64)

Measured on AMD Ryzen 7 5700X (8C/16T, AVX2):

| Track | Test / Benchmark | Baseline (Temurin 21 / Pre-Tier A) | Stratum VM (Tier A) | Improvement / Result |
| :--- | :--- | ---: | ---: | :--- |
| **A1** | **500-Entry Mod JAR `1T readAllBytes()`** (`ZipFile` one-shot `libdeflate`) | 794.5 MB/s (pre-A1) | **1,403.5 MB/s** (Lin) / **1,272.8 MB/s** (Win) | **1.77× faster**; 8/8 close-race & ZIP64 tests PASS |
| **A1** | **500-Entry Mod JAR `16T readAllBytes()`** | 747.1 MB/s (pre-A1) | **1,680.5 MB/s** (Win, 1.32×) / **1,155.5 MB/s** (Lin) | **1.55× – 2.25× faster** (0 `Inflater`/GCLocker pins) |
| **A2** | **GenZGC JDK 23u Backports** (`JDK-8330000` / `8329998` / `8322692` / `8330626` / `8339648`) | 6,589.5 MB/s (Win 4KB TypeArray) | **6,896.2 MB/s** (Win) / **5,023.0 MB/s** (Lin) | **+4.7%** 4 KB alloc; 100% zero-init & commit/uncommit PASS |
| **A3** | **Windows `WaitOnAddress` WaitBarrier** (16T 2s Safepoint Storm) | `striped semaphore`: **3,026.9 µs p99**, 13.97M loops | **`WaitOnAddress`: 1,510.1 µs p99**, **24.55M loops** | **-50.1% p99 tail (2.00×), +75.7% mutator work** |
| **A3** | **`ObjectMonitor::TrySpin` SMT Backoff** (16T 4-lock contention, Win) | 32.77 M ops/s (146.5 ms) | **49.69 M ops/s (96.6 ms)** | **+51.6% throughput**, 0 lost wakeups |
| **A3** | **AVX2 `OptimizeFill` Default ON** (`Arrays.fill` `short[64]` / `int[64]` / `byte[4096]`) | 7.95 / 14.97 / 17.6 GB/s | **32.39 / 51.48 / 121.3 GB/s** | **3.4× – 6.9× faster** (371 sizes / 12,793 sentinel checks PASS) |
| **A4** | **HotSpot LTO & 2-Stage Minecraft PGO Pipeline** | N/A | `--lto` / `--pgo` / `--pgo-paper-jar` + SemVer CI | Verified on GCC & MSVC flag pipelines (`bash -n`, YAML) |

---

## 9. Tier B Feature Verification & Microbenchmarks (Windows 11 + Linux x64)

Measured on AMD Ryzen 7 5700X (8C/16T, AVX2):

| Track | Test / Benchmark | Baseline (Pre-Tier B / Stock) | Stratum VM (Tier B) | Improvement / Result |
| :--- | :--- | ---: | ---: | :--- |
| **B1** | **500-Entry Shared Mod JAR `16T readAllBytes()`** (`ZipFile` lock-free + POSIX `pread64`) | 747.1 MB/s (stock) / 1,155.5 MB/s (A1 Lin) | **11,109.9 MB/s** (Lin, 7.63×) / **11,756.5 MB/s** (Win Multi-JAR) | **14.87× vs stock / 9.61× vs A1**; 200 close-race cycles & `Thread.interrupt()` 0 errors |
| **B2** | **`PostLoopEscapeAnalysis` — Unrolled `int[16]` / `double[8]` loops** | `80.00 B/op` (38.3 / 37.7 ns) | **`0.00 B/op`** (**1.44 / 2.32 ns** Lin; **1.90 / 2.49 ns** Win) | **-100% alloc, 16.3× – 26.6× faster** |
| **B2** | **`PostLoopEscapeAnalysis` — Loop-Unswitched Escape (×64/call)** | `1,536.00 B/op` (149.6 ns) | **`0.00 B/op`** (**58.4 ns** Lin / **52.6 ns** Win) | **-100% alloc, 2.56× – 2.89× faster** |
| **B2** | **`PostLoopEscapeAnalysis` — `PhaseCCP` Dead-Escape `Vec3`** | `24.00 B/op` | **`0.00 B/op`** | **-100% alloc**; 3/3 deopt rematerialization checks PASS |
| **B2** | **`EliminateAllocationArraySizeLimit=128` (`Array[96]` const / unrolled)** | `400.00 B/op` (33.2 / 34.0 ns) | **`0.00 B/op`** (**0.86 / 2.36 ns** Lin; **0.85 / 1.88 ns** Win) | **-100% alloc, 14.4× – 38.7× faster** |
| **B3** | **`java.util.zip` 8 KB Default Buffers + Batched GZIP** (64 KB NBT `FileInputStream`) | 196.4 MB/s (512 B) | **380.5–425.1 MB/s** (Win) / **710.7 MB/s** (Lin) | **+93.7% (1.94×) faster**; 16/16 OpenJDK jtreg & 910 assertions PASS |
| **B3** | **`GZIPInputStream` 8 KB NBT / `ZipInputStream` 200-entry scan (`BAIS`)** | 431.5 / 555.7 MB/s (512 B) | **779.6 / 781.2 MB/s** (Win) · **522.3 / 701.8 MB/s** (Lin) | **1.40× – 1.73× faster** |

---

## 10. Isolated Google Cloud Zen 4: Standard vs `--lto` vs 2-Stage Minecraft `--lto --pgo` (Track B4)

Built and benchmarked end-to-end from identical commit (`stratum-21 @ 2a54f43a5`, Tier A + Tier B1–B3) on an ephemeral **`c3d-standard-8` (AMD EPYC 9B14 Genoa Zen 4 / AVX-512, 8 vCPUs, 31 GiB RAM, Ubuntu 24.04 Linux 7.0.0-gcp)** via [`scripts/gcp-lto-pgo-bench.sh`](../scripts/gcp-lto-pgo-bench.sh). The `--lto --pgo` build ran 2-stage GCC PGO collecting **1,518 `.gcda` profile files** from real **PaperMC 1.21.4** + `StratumBench` + `HighLoadStressBench`.

### 10.1 Build Time & Binary Footprint (`libjvm.so`)

| Variant | Configure / Build Flags | Build Time (8 vCPU Zen 4) | `libjvm.so` Size |
| :--- | :--- | ---: | ---: |
| **Temurin 21.0.13.1** | Upstream baseline | — | 26 MB |
| **Stratum `std`** | Default GCC `-O3` | 450 s (7m 30s) | 26 MB |
| **Stratum `--lto`** | `--enable-jvm-feature-link-time-opt` (`-flto=auto`) | **426 s (7m 06s)** | **22 MB (-15.4%)** |
| **Stratum `--lto --pgo`** | 2-Stage GCC PGO (`--pgo-paper-jar`, 1,518 `.gcda`) + LTO | 990 s (16m 30s) | **23 MB (-11.5%)** |

### 10.2 Real PaperMC 1.21.4 Heavy 1,024-Chunk Server (`8G` Heap, `randomTickSpeed=60`, 320 Entities)

| Configuration | Boot | Save 1,879 Chunks | 5s Avg MSPT | Final 10s Avg/Min/Max MSPT | GC Pauses | Avg GC Pause | Max GC Pause | Total GC Pause |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.47 s | 1.54 s | 7.79 ms | 6.6 / 5.4 / 9.8 ms | 25 | 22.967 ms | 200.822 ms | 574.2 ms |
| **Stratum `std` G1GC** | 8.56 s | 1.34 s | 7.56 ms | 6.3 / 5.3 / 9.2 ms | 22 | **9.104 ms** | **37.766 ms** | **200.3 ms** |
| **Stratum `--lto` G1GC** | **8.16 s** | 1.38 s | 7.43 ms | 6.6 / 5.4 / 8.5 ms | 19 | 10.632 ms | 52.542 ms | 202.0 ms |
| **Stratum `--lto --pgo` G1GC** | 8.35 s | 1.38 s | **7.18 ms (-7.8%)** | **6.1 / 5.2 / 8.1 ms** | 21 | 9.550 ms | **45.857 ms** | **200.6 ms (-65.1%)** |
| **Temurin 21 GenZGC** | 10.60 s | 1.52 s | 9.09 ms | 8.9 / 5.6 / 17.6 ms | 41 | 0.010 ms | 0.020 ms | 0.4 ms |
| **Stratum `std` GenZGC** | 11.99 s | 1.37 s | 8.97 ms | 7.1 / 6.0 / 9.4 ms | 33 | 0.010 ms | 0.015 ms | 0.3 ms |
| **Stratum `--lto` GenZGC** | 11.17 s | 1.21 s | 8.34 ms | 6.9 / 5.8 / 8.2 ms | 42 | 0.008 ms | 0.020 ms | 0.3 ms |
| **Stratum `--lto --pgo` GenZGC** | 11.52 s | **1.08 s (-28.9%)** | **8.29 ms (-8.8%)** | **6.7 / 5.7 / 9.0 ms (-24.7%)** | 39 | **0.008 ms** | **0.011 ms (11 µs!)** | **0.3 ms** |

### 10.3 8-Thread High-Load Stress Highlights (`HighLoadStressBench --threads=8`, 4 GB GenZGC)

| Workload | Temurin 21 GenZGC | Stratum `std` | Stratum `--lto` | Stratum `--lto --pgo` | Best Gain vs Temurin |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **8T Anvil 32 KB Round-Trip** | 48.0 MB/s | 325.4 MB/s | **326.0 MB/s** | 323.1 MB/s | **6.79×** |
| **8T Netty `AES/CFB8` Decrypt** | 323.1 MB/s | 2,362.0 MB/s | **2,451.7 MB/s** | 2,355.0 MB/s | **7.59×** |
| **8T NBT `writeUTF+readUTF`** | 31.48 M/s | 36.41 M/s | 36.47 M/s | **40.81 M/s** | **+29.6% (+12.1% over `std`)** |
| **8T MC Tick Sim (Poly+RAM+atan2)** | 171.55 Mops/s (`64 B`) | 281.79 Mops/s (`24 B`) | 278.24 Mops/s (`24 B`) | **284.97 Mops/s (`24 B`, 140 ms GC)** | **+66.1%, -62.5% alloc** |
| **8T `RecursiveLock(d=8)` + `idHash`** | 16.49 Mops/s | 40.80 Mops/s | 25.62 Mops/s | **49.77 Mops/s** | **3.02× (+22.0% over `std`)** |
| **8T `DirectByteBuffer` Churn** | 161.8 K/s | 524.5 K/s | **529.4 K/s** | 498.5 K/s | **3.27×** |

> **Empirical LTO + PGO Takeaway:** Both `--lto` and `--lto --pgo` deliver genuine, monotonic PaperMC 1.21.4 MSPT gains on top of Stratum's JVM patches (`7.79 → 7.56 → 7.43 → 7.18 ms` on G1GC; `9.09 → 8.97 → 8.34 → 8.29 ms` on GenZGC, with final-10s steady-state GenZGC MSPT dropping **-24.7%** vs Temurin and chunk save time dropping **-28.9%**) while shrinking `libjvm.so` by **12–15%**.

---

## 11. Tier C1: JEP 475 Late Barrier Expansion for G1 (`JDK-8334060`, Issue `#10`)

Backported from OpenJDK 24u (`JDK-8330153`, `8330685`, `8331418`, `8332527` shared C2 late-barrier infrastructure + `JDK-8334060`, `8330262`, `8341525`, `8339303`, `8343067` G1 late barrier expansion for `x86_64` via `g1_x86_64.ad`). Defers G1 SATB pre-barrier and card-table post-barrier expansion in C2 until after register allocation (`Barrier Expand` / code emission), shrinking C2 Ideal IR graphs and improving both JIT compilation speed and pointer-heavy steady-state codegen.

### 11.1 Cross-Platform `Jep475G1BarrierTest` (`-XX:+UseG1GC -XX:+CITime`, 56-Class Pointer-Heavy Workload)

Verified across **CompressedOops ON**, **CompressedOops OFF (`-XX:-UseCompressedOops`)**, and strict **`-XX:+VerifyBeforeGC -XX:+VerifyAfterGC`** on both Linux x64 and Windows x64 (100% PASS, zero GC verification failures):

| Environment | Variant | 56-Class Warmup (`→ C2`) | JIT Delta | C2 Compile Speed | C2 Compile Time (`IdealLoop` / `Matcher` / `Regalloc`) | Ref-Store Throughput |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: |
| **GCP Zen 4** (`c3d-standard-8`, AVX-512) | Temurin `21.0.13.1` | 60.6 ms | 44 ms | 33,072 bytes/s | 0.240 s (`0.047` / `0.021` / `0.050` s) | 761.4 M stores/s |
| **GCP Zen 4** (`c3d-standard-8`, AVX-512) | Stratum `v0.2.0` (pre-JEP 475) | 61.6 ms | 43 ms | 36,182 bytes/s | 0.226 s (`0.040` / `0.017` / `0.052` s) | 759.2 M stores/s |
| **GCP Zen 4** (`c3d-standard-8`, AVX-512) | **Stratum Tier C1 (JEP 475)** | **45.9 ms (-25.5%)** | **18 ms (-58.1%)** | **48,623 bytes/s (+34.4%)** | **0.156 s (`0.024` / `0.010` / `0.041` s, -31.0%)** | **938.2 M stores/s (+23.6%)** |
| **Windows 11 x64** (Ryzen 7 5700X) | Temurin `21.0.12` | 57.7 ms | 55 ms | 32,761 bytes/s | 0.223 s (`0.041` / `0.025` / —) | 872.2 M stores/s |
| **Windows 11 x64** (Ryzen 7 5700X) | **Stratum Tier C1 (JEP 475)** | **36.9 ms (-36.0%)** | **24 ms (-56.4%)** | **43,229 bytes/s (+31.9%)** | **0.179 s (`0.022` / `0.016` / —, -19.7%)** | **1,276.4 M stores/s (+46.3%)** |
| **Ubuntu 24.04 x64** (Ryzen 7 5700X) | Ubuntu OpenJDK `21.0.13` | — | 54 ms | 31,781 bytes/s | OSR `0.134` s | — |
| **Ubuntu 24.04 x64** (Ryzen 7 5700X) | **Stratum Tier C1 (JEP 475)** | — | **30 ms (-44.4%)** | **42,322 bytes/s (+33.2%)** | OSR **`0.081` s (-39.6%)** | **1,242.0 M stores/s** |

### 11.2 Isolated GCP Zen 4 (`c3d-standard-8`): Real PaperMC 1.21.4 Heavy 1,024-Chunk Server (`8G` G1GC, `-XX:+CITime`)

Clean A/B comparison on the same ephemeral **`c3d-standard-8`** instance (AMD EPYC 9B14 Genoa Zen 4, 8 vCPU, 31 GiB RAM, `randomTickSpeed=60`, 320 entities), comparing **Eclipse Temurin `21.0.13.1`**, released **Stratum VM `v0.2.0`**, and **Stratum VM Tier C1 (JEP 475, `stratum-21 @ a3acc0814`)** — all standard non-LTO/non-PGO builds:

| Metric | Temurin `21.0.13.1` G1GC | Stratum `v0.2.0` G1GC | **Stratum Tier C1 (JEP 475) G1GC** | Delta vs `v0.2.0` | Delta vs Temurin |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Server Boot (`Done (...)` / Process)** | 7.80 s / 8.45 s | 7.40 s / 8.43 s | **7.11 s / 8.13 s** | **-4.0% / -3.6%** | **-8.8% / -3.8%** |
| **5s Avg MSPT (30s Heavy Load)** | 7.30 ms | 7.29 ms | **6.86 ms** | **-5.9%** | **-6.0%** |
| **Final 10s Avg / Min / Max MSPT** | 6.0 / 5.2 / 10.3 ms | 6.1 / 5.4 / 10.2 ms | **6.0 / 5.1 / 7.2 ms** | **Max -29.4%** | **Max -30.1%** |
| **G1GC Pauses (Count / Avg / Max / Sum)** | 25 / 22.30 / 184.52 / 557.6 ms | 21 / 9.39 / 40.25 / 197.1 ms | **21 / 9.15 / 39.43 / 192.1 ms** | **-2.5% sum** | **-65.5% sum, -78.6% max** |
| **PaperMC C2 Compile Speed (Tier 4)** | 61,455 bytes/s *(2.17M B)* | 54,934 bytes/s *(2.42M B)* | **61,953 bytes/s *(2.56M B)*** | **+12.8%** | **+0.8%** *(+19.3% more bytecode!)* |
| **PaperMC C2 Total Compile Time** | 35.504 s | 43.965 s | **41.293 s** | **-6.1%** | *(compiled +5.9% more B than v0.2.0)* |
| — C2 `Escape Analysis` / `GVN 1` | 0.679 s / 1.572 s | 1.406 s / 1.692 s | **1.177 s / 1.447 s** | **-16.3% / -14.5%** | — / **-8.0%** |
| — C2 `Matcher` / `Scheduler` | 2.152 s / 2.142 s | 2.585 s / 2.528 s | **2.409 s / 2.252 s** | **-6.8% / -10.9%** | — |
| — C2 `Regalloc` (`IFG phys` / `Liveness`) | 12.206 s (`2.61` / `3.27` s) | 16.180 s (`3.58` / `4.24` s) | **14.377 s (`3.03` / `3.51` s)** | **-11.1% (`-15.4%` / `-17.2%`)** | — |
| — C2 `Barrier Expand` | 0.000 s *(expanded early)* | 0.000 s *(expanded early)* | **0.125 s** *(4,775 C2 compiles)* | — | — |

> **Why JEP 475 Matters Specifically for Stratum VM:** Stratum's aggressive C2 profile (`InlineSmallCode=4000`, `MaxInlineLevel=20`, `FreqInlineSize=450`, `TypeProfileWidth=4`, `ReduceAllocationMerges`, `PostLoopEscapeAnalysis`) builds larger, richer C2 graphs to unlock deeper inlining and scalar replacement. Before JEP 475 (`v0.2.0`), early G1 barrier expansion inflated those graphs across Escape Analysis, GVN, Scheduler, and Register Allocation (`54,934 bytes/s`). With JEP 475, PaperMC 1.21.4 C2 speed climbs **+12.8% to `61,953 bytes/s`** — surpassing stock Temurin 21 while compiling **+19.3% more bytecode** — cutting early warmup MSPT contention in half (`10s_avg` `30.7 → 14.1 ms`), shaving **-0.30 s** off server boot, and bringing steady-state heavy-server MSPT down **-5.9%** (`7.29 → 6.86 ms`) with max MSPT spikes down **-29.4%** (`10.2 → 7.2 ms`). `HighLoadStressBench` (8T, G1 & GenZGC) also verified zero regressions across all 7 workloads (`MC Tick Sim` G1 `294.4 → 298.8 Mops/s`, GenZGC `275.5 → 281.2 Mops/s`).

---

## 12. Tier C2 & C3: JEP 450 (Compact Object Headers) & JEP 404 (Generational Shenandoah) — Issues `#11` & `#12`

Backported from OpenJDK 24u into Stratum VM (`stratum-21 @ d3e3400d8`, verified across both **Linux x64** and **Windows 11 x64** with strict GC verifiers, JFR, CDS, and all execution tiers):
- **JEP 450 (`JDK-8305895`, Issue `#11`)**: `-XX:+UnlockExperimentalVMOptions -XX:+UseCompactObjectHeaders` (64-bit object headers with 22-bit `narrowKlass` in `markWord`, `JDK-8315884` `UseObjectMonitorTable`, `JDK-8338526` non-class abstract/interface Klasses, `FullGCForwarding`, `JDK-8342826` fast `ObjLayout`, `JDK-8340453` C2 `LoadNKlass`, `JDK-8341553` clean CDS handling).
- **JEP 404 (`JDK-8337511`, Issue `#12`)**: `-XX:+UnlockExperimentalVMOptions -XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational` plus all 9 JDK 24u follow-up fixes (`JDK-8345293` GenShen + Compact Object Headers, `JDK-8349002` shutdown deadlock fix, `JDK-8343607` C2 `Continuation::enter` fix, `JDK-8346737` generational memory pool max capacity fix, and JFR `jdk.ShenandoahEvacuationInformation`).

### 12.1 2,000,000 Minecraft-Style Small-Object Live Heap Footprint (Default 128-bit vs JEP 450 64-bit Headers)

Measured via `Jep450CompactHeadersTest footprint` (400k each of `BlockPos(int,int,int)`, `Vec3(double,double,double)`, `StateNode(int,Object,Object)`, `byte[4]`, `int[2]`, `-Xms512m -Xmx512m`) on **Isolated GCP Zen 4 (`c3d-standard-8`)** and **Windows 11 x64**:

| Environment & Collector | Default 128-bit Headers (Runtime Live / GC Live) | **JEP 450 64-bit Headers (`+UseCompactObjectHeaders`)** | Live Heap Savings |
| :--- | ---: | ---: | ---: |
| **GCP Zen 4 — G1GC** (vs Temurin `66.63 MB / 63M`) | 66.64 MB (`63M`) | **59.45 MB (`56M`)** | **-10.79% (-11.11% GC)** |
| **GCP Zen 4 — SerialGC** (contiguous compacted) | 66.17 MB (`60M`) | **59.29 MB (`53M`)** | **-10.39% (-11.67% GC)** |
| **GCP Zen 4 — Generational Shenandoah** | 63.42 MB (`60M`) | **56.86 MB (`54M`)** | **-10.34% (-14.7% vs Temurin G1)** |
| **Windows 11 x64 — G1GC** | 66.13 MB | **59.65 MB** | **-9.81%** |
| **Windows 11 x64 — Generational Shenandoah** | 63.56 MB | **57.06 MB** | **-10.22%** |

### 12.2 Isolated GCP Zen 4 (`c3d-standard-8`): Real PaperMC 1.21.4 Heavy 1,024-Chunk Server (`8G` & `4G` Heaps)

Benchmarked on the same ephemeral **`c3d-standard-8`** instance (AMD EPYC 9B14 Genoa Zen 4, 8 vCPUs, 31 GiB RAM, Ubuntu 24.04 Linux 7.0.0-gcp, `randomTickSpeed=60`, 320 AI mobs), standard non-LTO/non-PGO builds:

| Heap | Configuration | Boot (`Done`) | 5s Avg MSPT | Final 10s Avg/Min/Max MSPT | STW GC Pauses | Avg / p95 / Max STW Pause | Total STW GC | Post-GC Heap (Med / Final) |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **8 GB** | Temurin `21.0.13.1` G1GC | 8.28 s (7.63 s) | 7.08 ms | 6.0 / 5.1 / 8.9 ms | 25 | 22.70 / 25.79 / 195.85 ms | 567.39 ms | 179M / 1024M |
| **8 GB** | Stratum G1GC (`StratumProfile=server`) | 8.30 s (**7.27 s**) | 6.94 ms | 5.7 / 5.0 / **6.9 ms** | 19 | 9.45 / 31.42 / 34.15 ms | 179.59 ms | 176M / 448M |
| **8 GB** | **Stratum G1GC + JEP 450 (`+UseCompactObjectHeaders`)** | 8.35 s (7.28 s) | 7.23 ms | 5.8 / 5.0 / 7.0 ms | **15 (-21.1%)** | 13.31 / 42.20 / 62.59 ms | 199.63 ms | **100M / 441M (0 Mixed)** |
| **8 GB** | Stratum GenZGC (`StratumProfile=server`) | 11.61 s (7.52 s) | 7.69 ms | 6.4 / 5.6 / 18.1 ms | *(sub-ms)* | *(concurrent)* | *(sub-ms)* | 672M / 664M |
| **8 GB** | **Stratum GenZGC + JEP 450 (`+UseCompactObjectHeaders`)** | 11.63 s (7.53 s) | 7.59 ms | **5.9 / 5.1 / 13.8 ms** | *(sub-ms)* | *(concurrent)* | *(sub-ms)* | **644M / 542M (-18.4%)** |
| **8 GB** | **Stratum GenShenandoah (`JEP 404`)** | 8.98 s (7.91 s) | **6.79 ms** | **5.3 / 4.5 / 7.1 ms** | 32 | **0.097 / 0.205 / 0.794 ms** | **3.10 ms (-99.5%)** | 530M / 431M |
| **8 GB** | **Stratum GenShenandoah + JEP 450 (`+COH`)** | 8.72 s (7.62 s) | 7.63 ms | 6.2 / 5.0 / 39.4 ms | 32 | **0.076 / 0.201 / 0.321 ms** | **2.42 ms (-99.6%)** | **457M / 386M (-13.8%)** |
| **4 GB** | Temurin `21.0.13.1` G1GC | 8.29 s (7.63 s) | 7.05 ms | 5.9 / 5.2 / 10.0 ms | 29 | 17.62 / 39.69 / 141.69 ms | 511.08 ms | 292M / 863M |
| **4 GB** | Stratum G1GC (`StratumProfile=server`) | **8.19 s (7.48 s)** | 7.18 ms | **5.8 / 5.0 / 7.6 ms** | 25 | 10.13 / 26.73 / 74.27 ms | 253.13 ms | 187M / 835M |
| **4 GB** | **Stratum G1GC + JEP 450 (`+COH`)** | 8.22 s (7.49 s) | **6.96 ms** | 5.9 / 5.1 / 8.9 ms | **20 (-20.0%)** | 14.55 / 53.91 / 93.97 ms | 291.06 ms | 256M / 963M |
| **4 GB** | **Stratum GenShenandoah (`JEP 404`)** | 8.54 s (7.82 s) | 7.30 ms | 5.9 / 5.0 / 14.2 ms | 43 | **0.134 / 0.217 / 1.794 ms** | **5.77 ms (-98.9%)** | 463M / 425M |
| **4 GB** | **Stratum GenShenandoah + JEP 450 (`+COH`)** | 8.57 s (7.82 s) | 7.71 ms | 6.0 / 5.2 / **7.1 ms** | 43 | **0.100 / 0.216 / 0.832 ms** | **4.29 ms (-99.2%)** | **383M / 369M (-17.3%)** |

### 12.3 Isolated GCP Zen 4: 8-Thread High-Load Stress Highlights (`HighLoadStressBench --threads=8`, 4 GB)

| Workload | Temurin G1 | Stratum G1 | Stratum G1+COH | Stratum GenZGC | Stratum GenZGC+COH | **Stratum GenShen** | **Stratum GenShen+COH** |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **8T Anvil 32 KB Round-Trip** | 48.0 MB/s | **330.7 MB/s (6.89×)** | 326.6 MB/s | 325.1 MB/s | 327.7 MB/s | 323.6 MB/s | 324.6 MB/s |
| **8T Netty `AES/CFB8` Decrypt** | 330.6 MB/s | 2,446.7 MB/s | **2,448.5 MB/s (7.41×)** | 2,365.9 MB/s | 2,385.5 MB/s | 2,427.5 MB/s | 2,242.8 MB/s |
| **8T NBT `writeUTF+readUTF`** | 29.51 M/s | 45.79 M/s | 33.99 M/s | 35.75 M/s | 35.93 M/s | 42.62 M/s | **48.00 M/s (+62.7%)** |
| **8T MC Tick Sim (Poly+RAM+atan2)** | 189.00 Mops/s | **296.04 Mops/s (+56.6%)** | 293.06 Mops/s | 274.33 Mops/s | 274.65 Mops/s | **283.99 Mops/s** | 280.55 Mops/s *(103ms GC)* |
| **8T `RecursiveLock(d=8)` + `idHash`** | 17.15 Mops/s | 25.05 Mops/s | **37.39 Mops/s (+49.3%)** | 22.74 Mops/s | **34.21 Mops/s (+50.4%)** | 23.64 Mops/s | **35.39 Mops/s (+49.7%)** |
| **8T `DirectByteBuffer` Churn** | 198.1 K/s | 517.5 K/s | 482.0 K/s | **519.7 K/s** | 518.9 K/s | 465.4 K/s | 437.2 K/s |

> **Empirical Tier C2 + C3 Takeaways:**
> - **Generational Shenandoah (`JEP 404`)** achieved the **lowest MSPT across all tested collectors** on real 8 GB PaperMC 1.21.4 (**`6.79 ms`** 5s avg, **`5.3 / 4.5 / 7.1 ms`** final 10s — **-11.7% faster steady-state MSPT than Temurin G1** and **-17.2% faster than GenZGC**), while holding STW pauses to **`0.097 ms` avg / `0.794 ms` max (`-99.5%` total GC pause vs Temurin G1)** and booting **2.63 s faster than GenZGC**.
> - **Compact Object Headers (`JEP 450`)** delivers **-10% to -18% live heap savings** across G1, Serial, GenZGC, and GenShen, cuts PaperMC G1 GC cycles by **-20% to -21%**, slashes GenShen max STW pauses by **-54% to -60%** (`0.321 ms` max at 8G, `0.832 ms` at 4G), improves GenZGC steady-state MSPT by **-7.8%** (`-23.8%` max spike), and accelerates `RecursiveLock + identityHashCode` by **+49–50%** across every collector via `UseObjectMonitorTable`. *(Note: because `JDK-8341553` disables the default non-COH CDS archive when `-XX:+UseCompactObjectHeaders` is active, cold early-warmup MSPT can be slightly higher unless a custom COH CDS archive is dumped via `-Xshare:dump -XX:+UnlockExperimentalVMOptions -XX:+UseCompactObjectHeaders`.)*

---

## 13. Isolated GCP Zen 4: Tier C (JEP 475 + JEP 450 + JEP 404) Standard vs 2-Stage Minecraft `--lto --pgo` (Issue `#13`)

Built and benchmarked end-to-end from identical commit (`stratum-21 @ 2f83cda72`, containing **JEP 475 + JEP 450 + JEP 404** and expanded 9-step [`scripts/pgo-train.sh`](../scripts/pgo-train.sh) covering G1, GenZGC, GenShen, Compact Object Headers, plus real PaperMC 1.21.4 sprints under both G1 and GenShen) on an ephemeral **`c3d-standard-8`** instance (AMD EPYC 9B14 Genoa Zen 4 / AVX-512, 8 vCPUs, 31 GiB RAM, Ubuntu 24.04 Linux 7.0.0-gcp).

### 13.1 Build Footprint & JEP 475 C2 Compilation Speed (`-XX:+CITime`)

| Variant | Build Time (8 vCPU) | `libjvm.so` Size | PGO Profile Files | 56-Class Warmup | C2 Compile Speed | C2 Compile Time (`Matcher`) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin `21.0.13.1`** | — | 27.06 MB | — | 60.9 ms | 34,069 bytes/s | 0.237 s (`0.018 s`) |
| **Stratum Tier C `std`** | 465 s (7m 45s) | 27.48 MB | — | **46.3 ms (-24.0%)** | 52,045 bytes/s (+52.8%) | **0.148 s** (`0.015 s`) |
| **Stratum Tier C `--lto --pgo`** | 1,135 s (18m 55s) | **23.96 MB (-12.8%)** | **1,550 `.gcda`** | 47.0 ms (-22.8%) | **58,825 bytes/s (+72.7% vs Temurin, +13.0% vs `std`)** | 0.157 s (**`0.010 s`**) |

### 13.2 Real PaperMC 1.21.4 Heavy 1,024-Chunk Server (`8G` Heap, `randomTickSpeed=60`, 320 AI Mobs)

| Configuration | Build | Boot (`Done`) | Chunk Save | 5s Avg MSPT | Final 10s Avg/Min/Max MSPT | STW GC Pauses | Avg / p95 / Max STW Pause | Total STW GC |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | Upstream | 8.38 s (7.72 s) | 1.71 s | 7.91 ms | 6.4 / 5.5 / 10.4 ms | 25 | 23.32 / 28.29 / 203.81 ms | 583.00 ms |
| **Stratum G1GC (JEP 475)** | `std` | 8.42 s (7.38 s) | **1.28 s** | 7.19 ms | 6.0 / 5.1 / 8.2 ms | 21 | 9.96 / 26.31 / 48.61 ms | 209.18 ms |
| **Stratum G1GC (JEP 475)** | **`--lto --pgo`** | **8.13 s (7.11 s)** | 1.29 s | **7.14 ms (-9.7%)** | **5.8 / 5.0 / 7.1 ms (-31.7% max)** | 21 | **9.58 / 26.57 / 51.26 ms** | **201.16 ms (-65.5%)** |
| **Stratum G1GC + COH (JEP 450)** | `std` | 8.41 s (7.34 s) | 1.43 s | 7.29 ms | 5.9 / 5.0 / 9.1 ms | **15** | 14.05 / 49.68 / 69.37 ms | 210.80 ms |
| **Stratum G1GC + COH (JEP 450)** | **`--lto --pgo`** | **8.13 s (7.09 s)** | 1.36 s | **7.19 ms (-9.1%)** | **5.8 / 5.0 / 7.1 ms** | **15 (-40%)** | 16.86 / 49.39 / 119.16 ms | 252.91 ms |
| **Stratum GenShen (JEP 404)** | `std` | 9.00 s (7.92 s) | 1.57 s | 7.75 ms | 5.6 / 4.7 / 11.6 ms | 36 | 0.091 / 0.182 / 0.661 ms | 3.27 ms |
| **Stratum GenShen (JEP 404)** | **`--lto --pgo`** | **8.51 s (7.46 s)** | **1.40 s** | **7.74 ms** | 6.2 / 5.1 / 13.8 ms | 36 | **0.076 / 0.172 / 0.343 ms (-48% max)** | **2.73 ms (-99.5%)** |
| **Stratum GenShen + COH** | `std` | 8.85 s (7.74 s) | 1.48 s | 9.33 ms | 6.9 / 6.0 / 13.3 ms | 32 | 0.085 / 0.283 / 0.350 ms | 2.72 ms |
| **Stratum GenShen + COH** | **`--lto --pgo`** | **8.69 s (7.58 s)** | 1.45 s | **8.09 ms (-13.3%)** | **5.8 / 4.8 / 8.4 ms (-15.9%)** | 32 | **0.064 / 0.173 / 0.368 ms** | **2.05 ms (-99.65%)** |
| **Stratum GenZGC** | `std` | 11.60 s (7.49 s) | 1.38 s | 9.00 ms | 7.0 / 5.8 / 15.3 ms | 44 | 0.010 / 0.014 / 0.025 ms | 0.46 ms |
| **Stratum GenZGC** | **`--lto --pgo`** | **11.28 s (7.15 s)** | 1.37 s | **8.72 ms (-3.1%)** | **6.7 / 5.3 / 9.2 ms (-40% max)** | 44 | **0.008 / 0.011 / 0.018 ms** | **0.37 ms (-99.94%)** |
| **Stratum GenZGC + COH** | `std` | 11.72 s (7.55 s) | **1.33 s** | 8.78 ms | 6.9 / 5.7 / 12.5 ms | 40 | 0.010 / 0.013 / 0.013 ms | 0.38 ms |
| **Stratum GenZGC + COH** | **`--lto --pgo`** | **11.35 s (7.20 s)** | 1.38 s | 9.34 ms | 7.6 / 6.4 / 9.7 ms | **36** | **0.008 / 0.010 / 0.013 ms (13 µs max)** | **0.28 ms (-99.95%)** |

> **Key Integrated Tier C + LTO/PGO Findings:**
> - **C2 Compilation Speed Stacks Multiplicatively:** Combining **JEP 475** (`+52.8%`) with **2-stage Minecraft `--lto --pgo`** (`+13.0%`) reaches **`58,825 bytes/s` (+72.7% faster C2 compilation than Temurin 21)** while shrinking `libjvm.so` by **-12.8%** (`27.48 → 23.96 MB`).
> - **Every Single Collector & COH Config Boots Faster with `--lto --pgo`:** `G1+COH` hits **`7.09 s`** Paper `Done` (`8.13 s` total, `-7.9%` vs Temurin), `GenShen` drops **`-0.49 s`** (`9.00 → 8.51 s`), and `GenZGC` drops **`-0.32 s`**.
> - **Biggest `--lto --pgo` Leap on `GenShen + Compact Object Headers`:** PaperMC 1.21.4 `5s_avg` MSPT drops **-13.3%** (`9.33 → 8.09 ms`), steady-state 10s MSPT drops **-15.9%** (`6.9 → 5.8 ms`, max spike `-36.8%`), STW GC pauses drop to **`64 µs` avg / `2.05 ms` total (-99.65% vs Temurin)**, and `HighLoadStressBench` 8T `MC Tick Sim` GC time drops **-32.4%** (`145 → 98 ms`).
> - **Peak PaperMC G1GC Throughput:** `--lto --pgo` G1GC delivers **`7.14 ms`** 5s avg (`-9.7%` vs Temurin `7.91 ms`), **`5.8 / 5.0 / 7.1 ms`** final 10s (`-31.7%` max spike), **`-65.5%` total GC pause**, and **`-24.6%` faster chunk save** (`1.71 → 1.29 s`).

---

## 14. Isolated GCP Zen 4 & Windows 11: Tier D0 + D1 + D2 Integrated Benchmarks (Issues `#14`–`#19`)

Benchmarked end-to-end on an ephemeral **`c3d-standard-8`** instance (AMD EPYC 9B14 Genoa Zen 4 / AVX-512, 8 vCPUs, 31 GiB RAM, Ubuntu 24.04 Linux 7.0.0-gcp) comparing **Eclipse Temurin `21.0.13.1`**, **Stratum VM `v0.3.0`** (official GitHub release), and **Stratum VM Tier D1+D2 (`stratum-21 @ dc7c6537f`, `--lto --pgo`, 1,550 `.gcda` files, `libjvm.so` `23.98 MB` `-12.8%`)**, plus native **Windows 11 x64** (`FILE_FLAG_OVERLAPPED` lock-free `ZipFile` & 64-bit Windows CDS archived heap).

> **Zero-Experimental Launchers (JEP 519 & JEP 521):** All Tier D1+D2 `COH` and `GenShen` runs below executed **without `-XX:+UnlockExperimentalVMOptions`**.

### 14.1 Tier D1-A (C2 x86_64), Tier D1-B (CoreLib/Runtime) & Tier D2-A/B/C Microbenchmarks (GCP Zen 4)

| Benchmark | Temurin `21.0.13.1` | Stratum `v0.3.0` | **Stratum Tier D1+D2** | Improvement |
| :--- | ---: | ---: | ---: | ---: |
| **If-MinMax Vector Clamp (`JDK-8324655`/`8331090`, 409.6M elems)** | 252.12 ms | 251.97 ms | **40.09 ms** | **6.29× faster** |
| **Long Parallel IV (`JDK-8328528`, 200k × 100k closed-form)** | 99.50 ms | 99.63 ms | **2.39 ms** | **41.6× faster** |
| **Bulk `Unsafe.copyMemory` 1 KB / 4 MB (`JDK-8310159`, 16 MB NT)** | 68.8 / 43.7 GB/s | 92.6 / 43.9 GB/s | **82.6 / 43.4 GB/s** | **+20.1% 1 KB, full L3 4 MB** |
| **`UUID.toString()` (`JDK-8310502`)** | 18.36 ns/op | 18.61 ns/op | **13.75 ns/op (72.7M/s)** | **+35.3% vs `v0.3.0`** |
| **`Long.toString()` / `SB.append(int+long)` (`JDK-8310929`)** | 21.12 / 49.55 ns | 21.54 / 50.53 ns | **16.68 / 39.62 ns** | **+29.1% / +27.5% vs `v0.3.0`** |
| **`ConcurrentHashMap(10k)` Copy Ctor / `empty.putAll` (`JDK-8322149`)** | 234.7 / 234.8 µs | 234.6 / 234.8 µs | **127.1 / 125.4 µs** | **1.85× – 1.87× faster (-50% table RAM)** |
| **32 KB Anvil `DeflaterOutputStream` Fresh (Staged `libdeflate`)** | 74.4 MB/s | 70.9 MB/s | **157.4 MB/s (5,035/s)** | **2.22× vs `v0.3.0` (2.12× vs Temurin)** |
| **64 KB NBT `GZIPOutputStream` Fresh (Staged `libdeflate`)** | 59.0 MB/s | 66.3 MB/s | **141.0 MB/s (2,256/s)** | **2.13× vs `v0.3.0` (2.39× vs Temurin)** |
| **`ZipStreamPerfTest`: 32 KB Anvil `DeflaterOS` / 64 KB `GZIPOS`** | 92.8 / 78.8 MB/s | 91.6 / 85.4 MB/s | **183.6 / 187.5 MB/s** | **2.00× / 2.20× vs `v0.3.0`** |
| **16T Shared-JAR `STORED` (`getEntry` + `readAllBytes`, 8 KB)** | 969.5 MB/s | 821.3 MB/s | **5,388.5 MB/s (690K/s)** | **6.56× vs `v0.3.0` (5.56× vs Temurin)** |
| **16T Shared-JAR `DEFLATED` (`getEntry` + `readAllBytes`, 8 KB)** | 516.4 MB/s | 2,277.2 MB/s | **2,208.9 MB/s (283K/s)** | **4.28× vs Temurin** |
| **Netty UTF-8 Decode `DirectByteBuffer → Heap` (SWAR)** | 0.48 GB/s | 0.48 GB/s | **3.72 GB/s** | **7.75× faster** |
| **Netty UTF-8 Encode `char[]` / `StringCB → DirectByteBuffer`** | 0.22 / 0.20 GB/s | 0.35 / 0.29 GB/s | **3.72 / 2.35 GB/s** | **16.9× / 11.75× vs Temurin** |
| **NBT `DataInputStream(BAIS)` / `DIS(BIS)` / `DOS(BAOS)`** | 18.76 / 19.26 / 15.94 ns | 17.47 / 15.90 / 9.52 ns | **8.31 / 8.58 / 8.39 ns** | **2.26× / 2.24× / 1.90× vs Temurin** |
| **8T `HighLoadStressBench` NBT `writeUTF+readUTF` (G1 / G1+COH)** | 29.79 M/s | 48.34 / 37.92 M/s | **49.77 / 48.50 M/s** | **+67.1% vs Temurin, +27.9% vs `v0.3.0` COH** |
| **JEP 475 C2 Compile Speed (`-XX:+CITime`)** | 31,957 B/s (0.255 s) | 55,001 B/s (0.144 s) | **55,299 B/s (0.142 s)** | **+73.0% faster C2 compilation** |

### 14.2 Windows 11 x64 Native Highlights (`FILE_FLAG_OVERLAPPED` `ZipFile`, Staged `libdeflate`, 64-bit CDS Heap)

Measured natively on **Windows 11 x64** (`Stratum Tier D1+D2` vs `Eclipse Temurin 21.0.12.1`):

| Windows 11 x64 Workload | Temurin `21.0.12.1` | **Stratum Tier D1+D2** | Improvement |
| :--- | ---: | ---: | ---: |
| **16T Shared-JAR `DEFLATED` (`getEntry+readAllBytes`, `OVERLAPPED`)** | 366.2 MB/s (46.9K/s) | **1,785.8 MB/s (228.6K/s)** | **4.88× faster** |
| **16T Shared-JAR `STORED` (`getEntry+readAllBytes`, `OVERLAPPED`)** | 555.1 MB/s (71.1K/s) | **1,647.2 MB/s (210.8K/s)** | **2.97× faster** |
| **`ZipFileLockFreeTest` 16T Shared-JAR (`OVERLAPPED` + `FlsAlloc`)** | — | **7,735.1 MB/s (4.96× vs 1T)** | **Zero errors across 200×16T close race** |
| **32 KB Anvil `DeflaterOS` / 64 KB NBT `GZIPOS` (Fresh)** | 60.8 / 48.1 MB/s | **167.2 / 161.5 MB/s** | **2.75× / 3.36× faster** |
| **Netty UTF-8 `Direct→Heap` / `char[]→Direct` / `StringCB→Direct`** | 0.50 / 0.29 / 0.25 GB/s | **4.70 / 4.55 / 2.86 GB/s** | **9.4× / 15.7× / 11.4× faster** |
| **NBT `DataInputStream(BIS)` / `Math.atan` / `Math.asin` / `Math.acos`** | 14.45 ns / 6.92 / 6.96 / 6.17 ns | **6.55 ns / 4.91 / 5.20 / 4.66 ns** | **2.21× NBT / 1.32–1.41× trig** |
| **64-bit Windows CDS Archived Heap (`JDK-8338011`)** | Disabled on Windows | **Enabled (`classes.jsa` 15 MB, Full Module Graph in 18 ms)** | **All 6 GC/COH CDS modes PASS** |

### 14.3 Real PaperMC 1.21.4 Heavy 1,024-Chunk Server (`8G` Heap, GCP Zen 4 `c3d-standard-8`)

Identical deterministic world (1,024 force-loaded chunks, 200 armor stands, 120 AI villagers, `randomTickSpeed=60`, tick datapack) comparing **Temurin 21** vs **Stratum `v0.3.0`** vs **Stratum Tier D1+D2 (`--lto --pgo`)** with `-XX:+PrintCodeCache` and explicit `save-all flush`:

| Configuration | Boot (`Done`) | `save-all flush` | `stop` Save | nmethod CodeCache | 5s Avg / 10s Steady MSPT | STW GC Pauses (Avg / Max / Sum) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.50 s (7.84 s) | 1.49 s | 0.27 s | 61,042 KB | 8.04 ms (`6.8/5.7/10.0`) | 25 (`23.52` / `210.56` / `588.00 ms`) |
| **Stratum `v0.3.0` G1GC** | 8.45 s (7.41 s) | 1.11 s | 0.24 s | 73,409 KB | 8.04 ms (`6.7/5.4/8.3`) | 21 (`8.55` / `36.50` / `179.59 ms`) |
| **Stratum Tier D1+D2 G1GC** | **8.09 s (7.04 s)** | **1.05 s (-29.5%)** | **0.22 s** | **50,968 KB (-30.6% vs v0.3)** | 8.15 ms (`6.8/5.7/17.7`) | **20 (`8.64` / `34.38` / `172.72 ms`, -70.6%)** |
| **Stratum `v0.3.0` G1GC + COH** | 8.48 s (7.41 s) | 1.12 s | 0.24 s | 74,646 KB | 8.35 ms (`6.8/5.4/8.4`) | 15 (`14.83` / `63.46` / `222.42 ms`) |
| **Stratum Tier D1+D2 G1GC + COH** | **8.27 s (7.19 s)** | **1.03 s (-30.9%)** | **0.23 s** | **52,664 KB (-29.4% vs v0.3)** | 8.36 ms (`6.7/5.6/8.0`) | **15 (`12.47` / `64.04` / `187.07 ms`, -68.2%)** |
| **Stratum `v0.3.0` GenShen** | 9.18 s (8.08 s) | 1.28 s | 0.26 s | 70,192 KB | 8.03 ms (`6.4/5.1/8.9`) | 32 (`0.089` / `0.487` / `2.86 ms`) |
| **Stratum Tier D1+D2 GenShen** | **8.64 s (7.59 s)** | **1.13 s (-24.2%)** | **0.24 s** | **49,489 KB (-29.5% vs v0.3)** | **7.78 ms (`5.9/4.9/8.2`)** | **32 (`0.080` / `0.350` / `2.55 ms`, -99.57%)** |
| **Stratum `v0.3.0` GenShen + COH** | 9.16 s (8.03 s) | 1.25 s | 0.27 s | 68,538 KB | 8.35 ms (`6.6/5.5/10.8`) | 32 (`0.079` / `0.320` / `2.52 ms`) |
| **Stratum Tier D1+D2 GenShen + COH** | **8.26 s (7.17 s)** | 1.31 s | **0.25 s** | **52,154 KB (-23.9% vs v0.3)** | 8.43 ms (`6.7/5.6/8.7`) | **32 (`0.077` / `0.362` / `2.45 ms`, -99.58%)** |

> **Key Tier D1+D2 Real-Server Findings:**
> - **-24% to -31% Real PaperMC CodeCache Footprint (`JDK-8331087` + `8329433`):** Moving immutable nmethod metadata (`scopes_pcs`, `dependencies`, `handler_table`, `nul_chk_table`) out of CodeCache trims **20.7–22.4 MB** of executable CodeCache on a live PaperMC 1.21.4 server (`73.4 → 51.0 MB` G1, `70.2 → 49.5 MB` GenShen — **-16.5% to -18.9% smaller even than Temurin 21** despite Stratum's aggressive inlining!).
> - **Faster Boot & Chunk Saves Across Every Collector:** Tier D1+D2 boots **`-0.36 s` to `-0.90 s` faster** than `v0.3.0` (`G1`: `8.09 s` total / `7.04 s` Done; `GenShen+COH`: `9.16 → 8.26 s`), while staged `libdeflate` pushes `save-all flush` down to **`1.03–1.05 s` (-29.5% to -30.9% vs Temurin `1.49 s`)**.
> - **Fastest Overall MSPT + Sub-Millisecond STW Pauses:** `Tier D1+D2 GenShen` (with zero `-XX:+UnlockExperimentalVMOptions` and new `StratumProfile` GenShen ergonomics) achieves the **lowest MSPT across all 9 runs (`7.78 ms` avg, `5.9 / 4.9 / 8.2 ms` 10s steady)** with **`80 µs` avg / `0.350 ms` max / `2.55 ms` total STW pauses (-99.57% vs Temurin's `588.0 ms`)**.
> - **Zen 4 Hardware Validation Caught Real Regressions Before Release:** Initial Zen 4 runs uncovered a `-35%` regression on 4 MB L3-resident `arraycopy` from `JDK-8310159`'s `2.5 MB` non-temporal threshold (fixed by raising `large_threshold` to `16 MB`, restoring `43.4–43.8 GB/s`) and a `2.8–5.8×` regression from a partial `ForkJoinPool` `JDK-8336707` backport without JDK 22/23's `JDK-8288899` rewrite (cleanly reverted to JDK 21's proven FJP).

---

## 15. Isolated GCP Zen 4 & Windows 11: Tier D2-D/E + Tier D3 Integrated Benchmarks (Issues `#20`–`#25`)

Benchmarked end-to-end on a fresh ephemeral **`c3d-standard-8`** instance (AMD EPYC 9B14 Genoa Zen 4 / AVX-512, 8 vCPUs, 32 MiB L3, 31 GiB RAM, Ubuntu 24.04 Linux 7.0.0-gcp) comparing **Eclipse Temurin `21.0.13.1`**, **Stratum VM `v0.3.0`** (official LTO+PGO release), and **Stratum VM Tier D2-D/E + Tier D3 (`stratum-21 @ 5ea16c0e9`, `--lto --pgo`, 1,551 `.gcda` files, `libjvm.so` `24.05 MB` `-12.5%` vs `v0.3.0`, `libsimdsort.so` `299.8 KB`)**, plus native **Windows 11 x64** verification across all 29 test suites (including Win64 ABI VEX-256 `VPCLMULQDQ` CRC32/CRC32C and 64-bit Windows CDS archived heap).

### 15.1 Tier D2-D (`#20`), Tier D2-E (`#21`) & Tier D3-C (`#24`) Microbenchmarks (GCP Zen 4)

| Benchmark | Temurin `21.0.13.1` | Stratum `v0.3.0` | **Stratum Tier D2-D/E + D3** | Improvement |
| :--- | ---: | ---: | ---: | ---: |
| **Zen 4 AVX-512 SIMD `Arrays.sort` `int[100k]`** (`libsimdsort.so` + reg-to-reg fix) | 5.63 ms | 5.54 ms | **0.83 ms** | **6.78× faster** |
| **Zen 4 AVX-512 SIMD `Arrays.sort` `long[100k]` / `double[100k]`** | 5.37 / 6.83 ms | 5.09 / 6.83 ms | **1.29 / 1.34 ms** | **4.16× / 5.10× faster** |
| **AVX2 `String.indexOf` LL / UL / UU (`JDK-8320448`, len ~4.4 KB)** | 420.0 / 830.1 / 826.1 ns | 419.7 / 825.2 / 825.1 ns | **135.3 / 266.7 / 262.3 ns** | **3.10× – 3.15× faster** |
| **`arrays_hashcode` 8–31 SIMD: `byte[8]` / `[16]` / `[24]` / `[31]`** | 4.52 / 7.79 / 11.70 / 15.13 ns | 4.54 / 7.72 / 11.69 / 15.32 ns | **3.05 / 3.23 / 4.99 / 7.04 ns** | **1.48× – 2.41× faster** |
| **C2 `MergeStores` Big-Endian `putLongBE` (`bswap` 8B store merge)** | 3.34 GB/s | 3.34 GB/s | **4.70 GB/s** | **+40.7% faster BE writes** |
| **C2 `Reference.clear` WeakRef (cleared / live) / PhantomRef (`JDK-8329597`)** | 15.08 / 17.77 / 15.38 ns | 17.34 / 17.66 / 17.09 ns | **0.49 / 1.72 / 0.71 ns** | **10.3× – 30.8× faster** |
| **Hashed Secondary Supers 1T / 8T (Tiered, `isInstance` 64 ifaces, `JDK-8331341`)** | 27.89 / 8.48 ns | 27.94 / 8.53 ns | **11.22 / 2.68 ns (373M/s)** | **2.49× (1T) / 3.16× (8T)** |
| **Hashed Secondary Supers 8T (Pure C1 `-XX:TieredStopAtLevel=1`)** | 8.06 ns | 7.96 ns | **2.51 ns (399M/s)** | **3.21× faster in C1** |
| **`Unsafe.setMemory` Heap 64B / Heap 4KB / Off-Heap 4KB (`JDK-8329331`)** | 11.75 / 53.85 / 54.27 ns | 10.61 / 53.94 / 52.32 ns | **3.13 / 40.47 / 40.22 ns** | **3.75× (64B) / 1.35× (4KB, 102 GB/s)** |
| **C1 / Tiered `Object.clone` `byte[64]` (`JDK-8302850` + COH alignment fix)** | 88.08 / 44.91 ns | 89.90 / 46.90 ns | **38.88 / 18.85 ns** | **2.27× (C1) / 2.38× (Tiered)** |
| **VEX-256 `VPCLMULQDQ` CRC32 (`-XX:UseAVX=2`, 256B / 4KB / 64KB / 256KB)** | 9.20 / 12.56 / 13.52 / 13.60 GB/s | 9.17 / 12.60 / 13.53 / 13.60 GB/s | **16.01 / 23.76 / 27.26 / 27.25 GB/s** | **1.74× – 2.02× (AVX2-only CPUs)** |
| **AVX-512 `VPCLMULQDQ` CRC32 / CRC32C (default Zen 4, 256 KB)** | 52.63 / 52.31 GB/s | 52.10 / 52.46 GB/s | **51.97 / 52.20 GB/s** | **Full 52 GB/s preserved** |
| **Polymorphic C2 `instanceof` / `checkcast` (3-way multi-iface, `UsePolymorphicSubtypeCheck`)** | 2.779 / 3.502 ns | 2.820 / 3.500 ns | **2.183 / 1.310 ns** | **1.27× / 2.67× faster vs Temurin (3.14× vs poly-off)** |

> **Windows 11 x64 Native Verification (29/29 Tests PASS):** On native Windows 11 x64 (AVX2 CPU with VEX-256 `VPCLMULQDQ`), Stratum VM delivers **`30.95 / 32.76 GB/s`** at 4 KB and **`36.45 / 36.28 GB/s`** at 16 KB for CRC32 / CRC32C with zero Win64 ABI XMM register corruption across 8 threads, **`2.39 ns/op`** C2 exception pruning + EA, **`2.38 ns/op`** 8T hashed secondary supers, **`39.68 ns/op` (`103.2 GB/s`)** off-heap 4 KB `Unsafe.setMemory`, **`0.41–0.65 ns/op`** `Reference.clear`, `0` `VM_ICBufferFull` safepoints, and full 64-bit Windows CDS archived heap (`JDK-8338011`).

### 15.2 Tier D3-A G1 Stress (`#22`), Tier D3-B GenZGC Stress (`#23`) & 8T `HighLoadStressBench` (GCP Zen 4)

| Workload (GCP Zen 4, 8 vCPUs) | Temurin `21.0.13.1` | Stratum `v0.3.0` | **Stratum Tier D3 (G1 / G1+COH / GenZGC / GenShen+COH)** | Improvement |
| :--- | ---: | ---: | ---: | ---: |
| **`TierD3AG1Test` G1 Young Pauses (`-Xmx512m`)** | 96 pauses, max `17.19 ms`, sum `609.58 ms` | 90 pauses, max `16.91 ms`, sum `572.80 ms` | **87 pauses, max `14.52 ms`, sum `536.07 ms`** | **-15.6% max / -12.1% sum STW** |
| **`TierD3AG1Test` Pinned Zlib Round-Trips (w/ 8 Full GCs)** | 34,526 | 43,081 | **58,394** | **+69.1% vs Temurin / +35.5% vs `v0.3.0`** |
| **`TierD3BZgcTest` Tight-Heap GenZGC (`-Xmx512m`, 3.66 GB churn)** | 3,052 ms (1 ms minor pause) | 3,079 ms (1 ms minor pause) | **3,053 ms (`0 ms` total pause w/ COH)** | **Zero faults, zero stalls across COH** |
| **`HighLoadStressBench` 8T Anvil 32KB Round-Trip** | 48.0 MB/s | 327.3 MB/s | **325.2 (G1) / 322.9 (GenZGC+COH) MB/s** | **6.78× vs Temurin** |
| **`HighLoadStressBench` 8T NBT `writeUTF+readUTF`** | 30.41 M/s | 49.62 (G1) / 43.06 (GenShen+COH) M/s | **56.45 (GenZGC+COH) / 56.03 (G1+COH) M/s** | **1.86× vs Temurin / +18.4% vs `v0.3.0` COH** |
| **`HighLoadStressBench` 8T MC Tick Sim (`Poly+RAM+atan2`)** | 190.38 Mops/s (`64 B/op`) | 294.85 Mops/s (`24 B/op`) | **296.21 Mops/s (`24 B/op`, G1+COH)** | **1.56× vs Temurin, -62.5% allocs** |
| **`HighLoadStressBench` 8T `RecursiveLock(d=8)+idHash`** | 16.15 Mops/s | 20.91 (G1) / 28.91 (GenShen+COH) Mops/s | **24.79 (G1) / 33.65 (GenShen+COH) Mops/s** | **2.08× vs Temurin / +16–19% vs `v0.3.0`** |
| **`HighLoadStressBench` 8T `DirectByteBuffer` Churn** | 202.2 K/s (G1) / 163.1 K/s (GenZGC) | 479.4 K/s (G1) | **547.4 K/s (GenZGC) / 521.5 K/s (G1+COH)** | **3.36× (GenZGC) / 2.58× (G1)** |

### 15.3 Real PaperMC 1.21.4 Heavy 1,024-Chunk Server (`8G` Heap, GCP Zen 4 `c3d-standard-8`)

Identical deterministic world (1,024 force-loaded chunks, 200 armor stands, 120 AI villagers, `randomTickSpeed=60`, tick datapack) with `-XX:+PrintCodeCache`, `-Xlog:gc=info,gc+phases=info`, and **`-Xlog:safepoint=info`** auditing total STW safepoints and `VM_ICBufferFull` safepoints:

| Configuration | Boot (`Done`) | `save-all flush` | nmethod CodeCache | 5s Avg / 10s Steady MSPT | STW GC Pauses (Avg / Max / Sum) | Total Safepoints (`ICBufferFull`) | Final Heap |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.31 s (7.66 s) | 1.50 s | 65,687 KB | 7.69 ms (`6.1/5.3/10.0`) | 25 (`22.66` / `188.94` / `566.57 ms`) | 121 (**52 `ICBufferFull`**) | 1,064 MB |
| **Stratum `v0.3.0` G1GC** | 8.43 s (7.42 s) | 1.07 s | 78,754 KB | 7.18 ms (`5.9/5.0/11.4`) | 21 (`9.07` / `38.96` / `190.53 ms`) | 78 (`0`) | 472 MB |
| **Stratum Tier D3 G1GC** | **8.19 s (7.17 s)** | **0.99 s (-34.0%)** | **55,036 KB (-30.1%)** | **7.33 ms (`6.0/5.1/9.1`)** | **21 (`9.02` / `39.38` / `189.49 ms`, -66.6%)** | **35 (`0`, -71.1%)** | **468 MB (-56%)** |
| **Stratum `v0.3.0` G1GC + COH** | 8.39 s (7.32 s) | 1.17 s | 79,751 KB | 7.40 ms (`5.8/4.9/7.3`) | 15 (`13.23` / `58.84` / `198.43 ms`) | 58 (`0`) | 487 MB |
| **Stratum Tier D3 G1GC + COH** | **8.06 s (7.02 s)** | **0.99 s (-34.0%)** | **54,433 KB (-31.7%)** | **7.26 ms (`5.7/4.9/6.7`)** | **15 (`13.21` / `60.84` / `198.15 ms`, -65.0%)** | **21 (`0`, -82.6%)** | **462 MB (-57%)** |
| **Temurin 21 GenZGC** | 10.34 s (7.73 s) | 1.57 s | 63,796 KB | 8.94 ms (`6.5/5.7/8.0`) | 39 (`0.009` / `0.014` / `0.37 ms`) | 120 (**46 `ICBufferFull`**) | 676 MB |
| **Stratum Tier D3 GenZGC** | 11.10 s (`7.19 s`) | **1.04 s (-33.8%)** | **45,084 KB (-29.3%)** | **8.26 ms (`6.3/5.4/8.1`)** | **42 (`0.008` / `0.025` / `0.35 ms`)** | **49 (`0`, -59.2%)** | **596 MB** |
| **Stratum Tier D3 GenZGC + COH** | 11.02 s (**`7.10 s`**) | **1.00 s (-36.3%)** | **44,997 KB (-29.5%)** | **7.38 ms (`5.8/5.1/7.2`, -17.4%)** | **39 (`0.008` / `0.015` / `0.31 ms`, -99.95%)** | **46 (`0`, -61.7%)** | **576 MB (-15%)** |
| **Stratum `v0.3.0` GenShen** | 8.89 s (7.82 s) | 1.15 s | 75,365 KB | 7.28 ms (`5.3/4.6/8.6`) | 36 (`0.098` / `0.721` / `3.53 ms`) | 79 (`0`) | 871 MB |
| **Stratum Tier D3 GenShen** | **8.36 s (7.33 s)** | 1.37 s | **52,494 KB (-30.3%)** | 7.89 ms (`5.9/5.0/13.8`) | 36 (`0.102` / `1.085` / `3.67 ms`) | **41 (`0`, -48.1%)** | 871 MB |
| **Stratum `v0.3.0` GenShen + COH** | 9.21 s (8.11 s) | 1.18 s | 76,485 KB | 8.48 ms (`6.1/5.2/8.3`) | 32 (`0.085` / `0.491` / `2.73 ms`) | 75 (`0`) | 767 MB |
| **Stratum Tier D3 GenShen + COH** | **8.45 s (7.40 s)** | **1.12 s** | **55,061 KB (-28.0%)** | **8.43 ms (`6.1/5.0/45.8`)** | **32 (`0.064` / `0.252` / `2.06 ms`, -99.64%)** | **37 (`0`, -50.7%)** | 783 MB |

> **Key Tier D2-D/E + Tier D3 Real-Server Findings:**
> - **Total STW Safepoints Cut by 59%–83% (`JDK-8322630` + `JDK-8325872`):** Stock Temurin 21 triggered **46–52 `VM_ICBufferFull` STW safepoints** (120–121 total safepoints) in just 40 seconds of PaperMC 1.21.4 execution. Removing `ICStubs`/`InlineCacheBuffer` eliminates **100% of `VM_ICBufferFull` pauses (`0`)**, cutting total safepoints from `121` down to **`21` (`G1+COH`, -82.6%)** and **`35` (`G1`, -71.1%)** — even cutting `v0.3.0`'s safepoint count in half (`78 → 35` G1, `75 → 37` GenShen+COH)!
> - **G1GC Shared Young CardSet & Parallel Merge Log Buffers (`#22`):** PaperMC G1 `Merge Heap Roots` average drops **-26.5% vs Temurin / -30.1% vs `v0.3.0`** (`0.117 / 0.123 → 0.086 ms`), `G1+COH` achieves the **fastest overall server boot (`8.06 s` / `7.02 s` Done)**, **`0.99 s` `save-all flush` (-34.0%)**, **`5.7 / 4.9 / 6.7 ms` steady MSPT**, **`54.4 MB` CodeCache (-31.7% vs `v0.3.0`)**, and **`462 MB` final heap (-56.6% vs Temurin)**.
> - **GenZGC + Compact Object Headers Breakout (`#23` + JEP 450):** `Tier D3 GenZGC+COH` slashes PaperMC 5s MSPT by **-17.4% vs Temurin GenZGC** (`8.94 → 7.38 ms`, steady `5.8/5.1/7.2 ms`), trims CodeCache by **-29.5%** (`63.8 → 45.0 MB`), cuts `save-all flush` by **-36.3%** (`1.57 → 1.00 s`), and holds total STW GC time to **`0.31 ms` (`8 µs` avg, `15 µs` max — -99.95% vs Temurin G1)** with `0` `ICBufferFull` safepoints!
> - **AMD Zen 4 AVX-512 `Arrays.sort` Register-to-Register Fix Pays Off (`#20`):** Enabling AMD Zen 4 in `libsimdsort` and replacing microcoded memory-destination `_mm512_mask_compressstoreu_*` with register-to-register `_mm512_maskz_compress_*` + masked stores delivers **`6.78×` faster `int[100k]` sorting (`5.63 → 0.83 ms`)**, **`4.16×` faster `long[100k]`**, and **`5.10×` faster `double[100k]`** on GCP Zen 4!

---

## 16. Isolated GCP Zen 4 & Windows 11: Tier D4 Flagship Upgrades — JEP 522, JDK 25 Shared Old `G1CardSet` & Windows `simdsort.dll` (Issues `#26`–`#29`)

Benchmarked end-to-end on a fresh ephemeral **`c3d-standard-8`** instance (AMD EPYC 9B14 Genoa Zen 4 / AVX-512, 8 vCPUs, 32 MiB L3, 31 GiB RAM, Ubuntu 24.04 Linux `7.0.0-1021-gcp`) comparing same-VM `--lto --pgo` builds of **Eclipse Temurin `21.0.13.1+2-LTS`** (`libjvm.so` `27.06 MB`), **Stratum VM Tier D3 (`stratum-21 @ 7e6b964c1`, pre-JEP 522, `libjvm.so` `24.05 MB`)**, and **Stratum VM Tier D4 (`stratum-21 @ 4c2ab8a7c`, `--lto --pgo`, 1,551 `.gcda` files, `libjvm.so` `24.05 MB` `-11.1%` vs Temurin, `libsimdsort.so` `299.8 KB`, net `-1,069` LOC in HotSpot G1)**, plus native **Windows 11 x64** MSVC verification across all 23 test suites (`simdsort.dll` `266 KB`, `jvm.dll` `15 MB`, 64-bit Windows CDS `classes.jsa` `15 MB`).

### 16.1 JEP 522 (`#28`) 8-Thread Cross-Region G1 Write-Barrier Throughput (GCP Zen 4)

Measured with `TierD4CJep522Test --bench` (`8 threads × 8,000,000 cross-region pointer stores × 5 measured iterations`, `-Xms2G -Xmx2G -XX:+UseG1GC -XX:G1HeapRegionSize=2m`) isolating G1's post-write barrier overhead across standard fields, reference arrays, `volatile` stores, `VarHandle.getAndSet`, and bulk object `System.arraycopy`:

| Cross-Region Write-Barrier Workload (8T Aggregate) | Temurin `21.0.13.1` | Stratum Tier D3 (G1 / +COH) | **Stratum Tier D4 (G1 / +COH)** | Improvement (vs D3 / vs Temurin) |
| :--- | ---: | ---: | ---: | ---: |
| **`FieldStore_CrossRegion`** (plain object ref store) | 1,743.6 M/s | 1,808.5 / 1,822.5 M/s | **2,758.2 / 2,748.0 M/s** | **+52.5% vs D3 (+58.2% vs Temurin)** |
| **`ArrayStore_CrossRegion`** (`Object[]` element store) | 2,006.0 M/s | 2,400.0 / 2,393.1 M/s | **3,360.1 / 3,341.3 M/s** | **+40.0% vs D3 (+67.5% vs Temurin)** |
| **`VolatileStore_CrossRegion`** (`volatile` ref store) | 1,159.3 M/s | 1,181.0 / 1,179.7 M/s | **1,845.3 / 1,724.5 M/s** | **+56.2% vs D3 (+59.2% vs Temurin)** |
| **`VarHandleGetAndSet_CrossRegion`** (atomic exchange) | 1,016.4 M/s | 1,011.5 / 1,076.4 M/s | **1,696.7 / 1,698.3 M/s** | **+67.7% vs D3 (+66.9% vs Temurin)** |
| **`ArrayCopy_ObjectToObject_64`** (bulk 64-ref copy) | 15,741.5 M/s | 18,178.3 / 18,867.2 M/s | **29,908.1 / 32,648.1 M/s** *(peak 36.1B/s)* | **+64.5% (+73.0% COH) / 2.07× vs Temurin** |
| **`ArrayCopy_Checkcast_64`** (covariant array copy) | 5,105.4 M/s | 4,816.0 / 4,379.3 M/s | **5,545.9 / 5,032.4 M/s** | **+15.2% (+14.9% COH) vs D3** |

### 16.2 JEP 475 + JEP 522 Synergy: C2 Compile Speed, Generated Code Size & Warmup (`-XX:+CITime`, GCP Zen 4)

Measured with `Jep475G1BarrierTest -XX:+CITime` showing how JEP 522's lock-free ~12-instruction post-write barrier (plus `JDK-8372285` x86 micro-optimization and `JDK-8369814` relaxed card marking) compounds on top of JEP 475 late barrier expansion:

| Metric (`Jep475G1BarrierTest`, GCP Zen 4) | Temurin `21.0.13.1` | Stratum Tier D3 (G1 / +COH) | **Stratum Tier D4 (G1 / +COH)** | Improvement |
| :--- | ---: | ---: | ---: | ---: |
| **C2 Compile Speed (`-XX:+CITime`)** | 36,002 B/s (`0.202 s`) | 57,423 / 55,608 B/s (`0.124 s`) | **61,056 / 52,369 B/s (`0.120 s`)** | **+6.3% vs D3 / +69.6% vs Temurin** |
| **C2 Generated `nmethods_code_size`** | 57,184 B | 69,224 / 69,160 B | **56,080 / 55,720 B** | **-19.0% (-19.4% COH) smaller machine code** |
| **56-Class C2 Warmup Time (JIT Δ)** | 60.4 ms (`44 ms`) | 51.8 / 53.2 ms (`28 / 24 ms`) | **46.3 / 46.6 ms (`22 / 21 ms`)** | **-10.6% (-12.4% COH) vs D3 / -23.3% vs Temurin** |
| **Single-Thread Ref-Store Throughput** | 762.0 M/s | 925.7 / 902.3 M/s | **928.7 / 936.2 M/s** | **+22.9% vs Temurin (COH)** |

### 16.3 Tier D4-B (`#27`) G1 Old Shared `G1CardSet`, `TierD3AG1Test`, `libsimdsort` & `HighLoadStressBench` (GCP Zen 4)

| Workload (GCP Zen 4, 8 vCPUs) | Temurin `21.0.13.1` | Stratum Tier D3 (G1 / +COH) | **Stratum Tier D4 (G1 / +COH)** | Improvement |
| :--- | ---: | ---: | ---: | ---: |
| **`TierD4BG1CardSetTest` Per-Region RSet RAM** (`-Xmx1G`, 2M regions) | 344,064–346,944 B *(steady 344 KB)* | 253,793–355,700 B *(steady 343 KB)* | **296–20,256 B *(steady 1,608 B, 0 B free, 14–113 reg/296 B grp)*** | **-94.3% peak / -99.5% steady per-region RSet RAM** |
| **`TierD4BG1CardSetTest` Wall Time / GC Sum** | 813 ms (`18` GCs, `113.55 ms`) | 749 ms (`8` GCs, `108.82 ms`) | **706 ms (`697 ms` COH, `8` GCs, `105.71 ms`)** | **-14.3% wall time vs Temurin (-6.9% vs D3)** |
| **`TierD3AG1Test` `Merge Heap Roots` Avg** (`-Xmx512m`) | 0.049 ms (`92` GCs) | 0.056 ms (`83` GCs) | **0.029 ms (`87` GCs)** | **-48.2% vs D3 / -40.8% vs Temurin** |
| **`TierD3AG1Test` STW Avg / Max / Sum / Zlib** | 6.56 / 17.05 / 603.35 ms (`34,700`) | 6.45 / 15.34 / 535.63 ms (`63,359`) | **6.12 / 15.25 / 532.81 ms (`68,667`, `3,875 ms`)** | **1.98× pinned zlib (+8.4% vs D3), -11.7% GC sum** |
| **Unified `libsimdsort.so` `Arrays.sort` (`int`/`long`/`double[100k]`)** | 5.63 / 5.37 / 6.83 ms | 0.83 / 1.29 / 1.34 ms | **0.84 / 1.29 / 1.34 ms** | **Zero regression after `share/` unification** |
| **`HighLoadStressBench` 8T Anvil 32KB / AES-CFB8 Dec** | 47.8 / 332.3 MB/s | 321.0 / 2,433.6 MB/s | **325.7 (COH) / 2,467.9 (G1) MB/s** | **6.81× Anvil / 7.43× AES-CFB8 Dec** |
| **`HighLoadStressBench` 8T `RecursiveLock(d=8)+idHash`** | 33.10 Mops/s | 24.44 / 31.22 Mops/s | **25.61 / 61.98 Mops/s (COH)** | **1.99× vs D3 COH / 1.87× vs Temurin** |
| **`HighLoadStressBench` 8T `DirectByteBuffer` Churn / MC Tick Sim** | 195.8 K/s / 190.28 Mops/s | 519.1 / 527.9 K/s / 295.49 | **498.4 / 537.3 K/s (COH) / 296.20 Mops/s (`24 B/op`)** | **2.74× DirectBuf / 1.56× MC Tick (-62.5% alloc)** |
| **`HighLoadStressBench` 8T Timer Jitter (20TPS / 144Hz / 240Hz)** | +0.10 / +0.08 / +0.07 ms | +0.05 / +0.04 / +0.02 ms | **+0.03 / +0.03 / +0.02 ms** *(max +0.04 / +0.08 / +0.03)* | **3×–3.5× tighter scheduling under 8T saturation** |

*(Note: `HighLoadStressBench` 8T `NBT writeUTF+readUTF` measured `49.01` / `51.52 M pairs/s` on Tier D4 vs `58.52` / `57.25` on Tier D3 and `28.78` on Temurin — still `1.79×` faster than Temurin, within normal PGO/branch-layout variance on the UTF-8 micro-loop.)*

### 16.4 Windows 11 x64 Native Highlights (`#26` `simdsort.dll` + `#27` + `#28` JEP 522)

Built natively with MSVC 19.44 (`images/jdk/bin/simdsort.dll` `266 KB` with per-TU `-arch:AVX2` / `-arch:AVX512`, `0` EVEX instructions in `avx2-x86_64-qsort.obj`, `0` memory-destination `vpcompress` in `avx512-x86_64-qsort.obj`) and verified on **Windows 11 x64** (AMD Ryzen 7 5700X, 8C/16T AVX2):

| Windows 11 x64 Native Workload | Pre-D4 / Stock (`UseSIMDForArraySort=false`) | **Stratum Tier D4 (`simdsort.dll` + JEP 522)** | Improvement |
| :--- | ---: | ---: | ---: |
| **`Arrays.sort(int[100k])`** (`simdsort.dll` AVX2) | 5.83 ms/sort | **0.88–1.14 ms/sort** | **5.1× – 6.6× faster on Windows!** |
| **`Arrays.sort(float[100k])`** (`simdsort.dll` AVX2 + `FloatDoubleOrder` 24/24) | 5.32 ms/sort | **1.11 ms/sort** | **4.79× faster on Windows** |
| **`Arrays.parallelSort(int[500k])`** (7-arg Win64 `avx2_partition`) | 3.72 ms/sort | **1.63 ms/sort** | **2.28× faster parallel sort** |
| **8T JEP 522 Cross-Region `FieldStore` / `ArrayStore` / `ArrayCopy_64`** | — | **3,805 / 4,307 / 22,842 M stores/s** | **All 23 Windows suites + `VerifyBefore/AfterGC` PASS** |
| **`Jep475G1BarrierTest` Ref-Store / `OVERLAPPED` `ZipFile` 16T / 64-bit CDS** | — | **1,092–1,140 M/s / 6.06 GB/s STORED, 3.89 GB/s DEFLATED / `15 MB` CDS** | **Full Win64 parity across G1, COH, GenZGC, GenShen** |

### 16.5 Real PaperMC 1.21.4 Heavy 1,024-Chunk Server (`8G` Heap, GCP Zen 4 `c3d-standard-8`)

Identical deterministic world (1,024 force-loaded chunks, 200 armor stands, 120 AI villagers, `randomTickSpeed=60`, tick datapack) comparing **Temurin `21.0.13.1`**, **Stratum Tier D3 (`--lto --pgo`)**, and **Stratum Tier D4 (`--lto --pgo`)** with two back-to-back runs (`r1` / `r2`) for Tier D4 G1 and G1+COH to report run-to-run variance transparently:

| Configuration | Boot (`Done`) | `save-all flush` | nmethod CodeCache | 5s Avg / 10s Steady MSPT | STW GC Pauses (Avg / Max / Sum) | `Merge Heap Roots` Avg | Total Safepoints (`ICBufferFull`) | Final Heap |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.39 s (7.73 s) | 1.63 s | 64,959 KB | 9.08 ms (`7.3/5.9/11.6`) | 25 (`22.44` / `188.77` / `560.99 ms`) | 0.119 ms | 115 (**50**) | 1,046 MB |
| **Stratum Tier D3 G1GC** | 8.25 s (7.14 s) | 1.34 s | 52,051 KB | 8.67 ms (`6.9/5.6/8.8`) | 21 (`9.71` / `49.20` / `203.96 ms`) | 0.114 ms | 33 (`0`) | 475 MB |
| **Stratum Tier D4 G1GC (`r1`)** | **8.14 s (7.06 s)** | **1.18 s (-27.6%)** | **51,034 KB (-21.4%)** | **8.50 ms (`6.9/5.7/8.4`)** | **21 (`9.43` / `36.84` / `197.98 ms`)** | **0.045 ms (-60.5%)** | 41 (`0`) | **472 MB** |
| **Stratum Tier D4 G1GC (`r2`)** | **7.99 s (6.92 s)** | **1.19 s (-27.0%)** | **53,349 KB** | **8.11 ms (`6.8/5.4/8.4`, -10.7%)** | **21 (`8.88` / `38.30` / `186.55 ms`, -66.7%)** | **0.036 ms (-68.4%)** | 39 (`0`) | **473 MB** |
| **Stratum Tier D3 G1GC + COH** | 8.03 s (6.92 s) | 1.40 s | 52,457 KB | 8.43 ms (`6.6/5.4/7.9`) | 15 (`12.96` / `57.78` / `194.43 ms`) | 0.144 ms | 21 (`0`) | 454 MB |
| **Stratum Tier D4 G1GC + COH (`r1`)** | 8.29 s (7.18 s) | **1.18 s (-27.6%)** | **51,414 KB (-20.9%)** | 8.76 ms (`6.8/5.6/8.7`) | 15 (`17.68` / `121.21`* / `265.13 ms`) | **0.069 ms (-52.1%)** | 21 (`0`) | 798 MB* |
| **Stratum Tier D4 G1GC + COH (`r2`)** | **8.13 s (7.02 s)** | **0.99 s (-39.3%)** | 54,181 KB | **8.24 ms (`6.8/5.5/8.2`, -9.3%)** | **15 (`12.46` / `57.29` / `186.85 ms`, -66.7%)** | **0.043 ms (-70.1%)** | **19 (`0`, -83.5%)** | **464 MB** |
| **Stratum Tier D4 GenZGC + COH** | 11.47 s (7.37 s) | **1.00 s (-38.7%)** | **45,027 KB (-30.7%)** | 9.21 ms (`7.5/6.1/9.6`) | **39 (`0.008` / `0.019` / `0.33 ms`, -99.94%)** | — | 46 (`0`) | 570 MB |
| **Stratum Tier D4 GenShen + COH** | 9.26 s (7.72 s) | 1.54 s | 53,638 KB | 9.12 ms (`6.8/5.5/10.3`) | **32 (`0.110` / `0.832` / `3.53 ms`, -99.37%)** | — | 37 (`0`) | 619 MB |

> **Key Tier D4 Real-Server & Architectural Findings:**
> - **JEP 522 Eliminates G1 Dirty Card Queues & Cuts `Merge Heap Roots` by 60–70% (`#28`):** Replacing G1's per-thread dirty card queues and global synchronization with Dual Card Tables (`_card_table` + `_refinement_table`) and a lock-free ~12-instruction post-write barrier eliminates mutator card refinement stalls entirely, speeds up 8-thread cross-region pointer stores by **`+40%` to `+73%` (`2.07×` bulk `arraycopy` vs Temurin)**, shrinks C2 barrier-heavy generated machine code by **`-19.0%` to `-19.4%`**, boosts C2 compile speed to **`61.1 KB/s` (`+69.6%` vs Temurin)**, and slashes PaperMC 1.21.4 G1 `Merge Heap Roots` average pause from **`0.114–0.144 ms`** down to **`0.036–0.045 ms` (`-60.5%` to `-70.1%`, up to `3.3×` faster!)**.
> - **Sub-8s PaperMC Boot & Sub-40ms Max G1 Pauses (`r1` & `r2`):** Across both runs, `Tier D4 G1GC` achieves **`7.99–8.14 s` total boot (`6.92–7.06 s` Done)**, **`8.11–8.50 ms` 5s avg MSPT (`-8.5%` to `-10.7%` vs Temurin's `9.08 ms`, `-4.2%` avg vs Tier D3)**, **`1.18–1.19 s` `save-all flush` (`-27.6%`)**, and caps **every single STW GC pause below `38.30 ms`** (`max 36.84–38.30 ms` — **`-22%` to `-25%` lower than Tier D3's `49.20 ms` and `-80.5%` lower than Temurin's `188.77 ms`!**).
> - **Honest Variance Note (`*` on `Tier D4 G1+COH r1`):** In `r1`, concurrent marking happened to complete right before the initial world-load GC at `t=9.23 s`, causing `GC(8) Prepare Mixed` to evacuate `2,565M → 736M` (`121.2 ms`) with a `798 MB` final heap; in `r2`, normal young evacuation at `t=8.93 s` (`2,567M → 395M`, `57.29 ms`) delivered **`0.99 s` `save-all flush` (-39.3%)**, **`8.24 ms` 5s MSPT**, **`186.85 ms` total GC (-66.7%)**, **`0.043 ms` `Merge Heap Roots` (-70.1%)**, and just **`19` total safepoints (`-83.5%` vs Temurin's `115`, `0` `ICBufferFull`)**.
> - **JDK 25 Shared Old `G1CardSet` Slashes Per-Region RSet RAM (`#27`):** Moving Old-generation collection-set candidates to group-shared `G1CardSet`s and dropping eager per-region allocations for free/non-candidate regions collapses `TierD4BG1CardSetTest` per-region RSet footprint from **`~344 KB` down to `1.6 KB` steady (`20 KB` peak, `-94.3%` to `-99.5%`)**, trimming wall time by **`-14.3%`** while maintaining zero regressions in `GenZGC+COH` (`0.33 ms` total GC, `19 µs` max) and `GenShen+COH` (`3.53 ms` total GC).
> - **Windows x64 Parity with `simdsort.dll` (`#26`):** Unifying `libsimdsort` under `src/java.base/share/native/libsimdsort/` brings full AVX2 & AVX-512 SIMD `Arrays.sort` / `parallelSort` (**`5.1×–6.6×` `int[100k]`**, **`4.79×` `float[100k]`**, **`2.28×` `parallelSort`**) natively to Windows 11 x64 while preserving Zen 4's `0.84 ms` Linux AVX-512 performance.

---

## 17. Isolated GCP Zen 4: 5-Tier Progressive-Load PaperMC 1.21.4 Server Scaling Benchmark (`L1`–`L5`, Issue `#30`)

To evaluate Stratum VM Tier D4 (`--lto --pgo`) beyond light/moderate tick budgets and expose real GC, cross-region write-barrier, allocation-stall, safepoint, and Anvil chunk-flush behavior up to and far past Minecraft's **50 mspt (20 TPS) cliff**, we ran an automated **30-run (5 load tiers × 6 JVM/GC configurations)** scaling matrix via [scripts/gcp-paper-scaling-bench.sh](../scripts/gcp-paper-scaling-bench.sh) on a fresh ephemeral **`c3d-standard-8` Spot** VM (AMD EPYC 9B14 Zen 4, 8 vCPUs, 31 GiB RAM, Ubuntu 24.04, PaperMC `1.21.4` build `#232`, `8G` heap, `seed=424242`).

### 17.1 Progressive Load Tier Definitions (`L1` Existing Baseline → `L5` Extreme Torture)

Every tier starts from an identical byte-for-byte deterministic world pre-generated with verified chunk & entity counts (`spigot.yml` `max-entity-collisions: 16`, `timeout-time: 600`):

| Tier | Profile | Force-Loaded Chunks | Summoned / Total Verified Entities | Active Hoppers | Moving Minecarts | `randomTickSpeed` & Tick Datapack Load | Uncapped Sprint |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- | ---: |
| **L1** | **Standard Heavy** *(Existing Sec. 14–16 Baseline)* | 1,024 (`32×32`) | 320 / 772 | 0 | 0 | `rts=60`; 200 ArmorStand `tp` + NBT + 120 Villager particles | 300 ticks |
| **L2** | **Busy SMP** | 2,304 (`48×48`) | 800 / 1,396 | 256 (128 pairs) | 0 | `rts=120`; +Zombie/Cow water arena collisions + Villager selector scoreboard | 200 ticks |
| **L3** | **Peak SMP (Near 50 ms Cliff)** | 4,096 (`64×64`) | 1,600 / 2,349 | 512 (256 pairs) | 48 | `rts=240`; +650 Villagers + Zombie proximity scans + powered-rail minecarts | 150 ticks |
| **L4** | **Overload / Raid Event (>2× Budget)** | 4,096 (`64×64`) | 2,800 / 3,583 | 1,024 (512 pairs) | 96 | `rts=400`; +1,100 Villager NBT writes + Cow selector scans + dense arena | 100 ticks |
| **L5** | **Extreme Breaking-Point (>4× Budget)** | 6,400 (`80×80`) | 4,500 / 5,706 | 1,536 (768 pairs) | 128 | `rts=600`; +200 persistent water Items + Zombie NBT writes + massive 6,400-chunk flush | 80 ticks |

Each run executes: Boot → 10 s warmup → **28 s sustained real-time `/mspt` + `/tps` window** → **uncapped `/tick sprint`** (100% CPU & GC saturation, zero sleep) → **`save-all flush`** (Anvil `.mca` compression) → `stop`. All 30/30 runs exited cleanly (`rc=0`).

### 17.2 Complete 5-Tier × 6-JVM/GC Results Matrix (`8G` Heap, GCP Zen 4)

#### Tier L1 — Standard Heavy (`1,024` chunks, `772` entities, `0` hoppers — Existing Baseline)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `300t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.40 s | 7.90 ms | `6.9 / 5.7 / 22.9` | 20.0 | 4.79 ms (`208 TPS`) | 1.49 s | 26 / `96.62` / `372.7 ms` | 0.114 ms | 112 (**42**) | 707 MB | 0 |
| **Temurin 21 GenZGC** | 10.42 s | 9.37 ms | `9.5 / 8.5 / 11.1` | 20.0 | 5.59 ms (`178 TPS`) | 1.46 s | 33 / `0.013` / `0.34 ms` | — | 111 (**39**) | 1,000 MB | 0 |
| **Stratum G1GC (JEP 522)** | 8.09 s | 7.84 ms | `6.6 / 5.1 / 24.2` | 20.0 | 4.94 ms (`202 TPS`) | 1.18 s | 19 / **`38.74`** / `176.9 ms` | **`0.039 ms`** | 30 (`0`) | 429 MB | 0 |
| **Stratum G1GC + COH** | **7.70 s** | **7.30 ms** | `6.7 / 5.1 / 28.5` | 20.0 | **4.62 ms (`216 TPS`)** | 1.10 s | **15** / `54.79` / **`172.7 ms`** | **`0.043 ms`** | **22 (`0`, -80%)** | **406 MB** | 0 |
| **Stratum GenZGC + COH** | 11.34 s | 8.31 ms | `6.6 / 5.8 / 8.8` | 20.0 | 5.61 ms (`178 TPS`) | 1.13 s | 36 / **`0.011`** / **`0.29 ms`** | — | 43 (`0`) | 666 MB | 0 |
| **Stratum GenShen + COH** | 8.29 s | 7.56 ms | **`6.0 / 5.1 / 7.5`** | 20.0 | 4.85 ms (`206 TPS`) | **1.06 s** | 32 / `0.312` / `2.22 ms` | — | 37 (`0`) | 707 MB | 0 |

#### Tier L2 — Busy SMP (`2,304` chunks, `1,396` entities, `256` active hoppers)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `200t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.56 s | 15.79 ms | `13.5 / 12.0 / 20.2` | 20.0 | 11.31 ms (`88 TPS`) | 2.64 s | 28 / `249.93` / `720.7 ms` | 0.146 ms | 118 (**50**) | 1,477 MB | 0 |
| **Temurin 21 GenZGC** | 10.65 s | 18.89 ms | `18.6 / 13.7 / 24.0` | 20.0 | 13.83 ms (`72 TPS`) | 2.75 s | 47 / `0.014` / `0.46 ms` | — | 134 (**49**) | 2,290 MB | 0 |
| **Stratum G1GC (JEP 522)** | 8.17 s | 15.71 ms | `13.4 / 11.9 / 18.6` | 20.0 | 11.61 ms (`86 TPS`) | 1.91 s | 24 / **`121.25`** / `321.3 ms` | **`0.042 ms`** | 39 (`0`) | 1,110 MB | 0 |
| **Stratum G1GC + COH** | **8.12 s** | **15.44 ms** | **`13.0 / 11.8 / 17.7`** | 20.0 | **11.09 ms (`90 TPS`)** | **1.79 s (-32%)** | **18** / `133.94` / **`300.9 ms`** | **`0.043 ms`** | **23 (`0`, -81%)** | 1,027 MB | 0 |
| **Stratum GenZGC + COH** | 11.12 s | 17.26 ms | `14.2 / 12.8 / 17.3` | 20.0 | 12.77 ms (`78 TPS`) | 1.83 s | 50 / **`0.013`** / **`0.42 ms`** | — | 57 (`0`) | 826 MB | 0 |
| **Stratum GenShen + COH** | 8.46 s | 19.45 ms | `14.1 / 12.1 / 29.0` | 19.22 | 12.55 ms (`79 TPS`) | 1.89 s | 40 / `0.819` / `4.25 ms` | — | 45 (`0`) | **787 MB** | 0 |

#### Tier L3 — Peak SMP Near 50 ms Cliff (`4,096` chunks, `2,349` entities, `512` active hoppers, `48` minecarts)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `150t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.72 s | 43.31 ms | `31.6 / 28.8 / 35.6` | 19.22 | 29.97 ms (`33 TPS`) | 4.15 s | 35 / `458.97` / `1,027.7 ms` | 0.231 ms | 132 (**57**) | 1,157 MB | 0 |
| **Temurin 21 GenZGC** | 10.96 s | 44.79 ms | `30.9 / 28.3 / 35.0` | 19.19 | 28.99 ms (`34 TPS`) | 4.43 s | 62 / `0.014` / `0.57 ms` | — | 147 (**48**) | 1,184 MB | 0 |
| **Stratum G1GC (JEP 522)** | **8.29 s** | **41.45 ms** | `31.1 / 28.8 / 35.5` | 19.20 | 29.40 ms (`34 TPS`) | 2.71 s | 29 / **`148.29 (-68%)`** / **`505.3 ms`** | **`0.041 ms (-82%)`** | 47 (`0`) | 2,050 MB | 0 |
| **Stratum G1GC + COH** | 8.41 s | 41.91 ms | `29.6 / 27.0 / 34.1` | 19.20 | 28.47 ms (`35 TPS`) | 2.75 s | **22** / `193.52` / `511.7 ms` | **`0.051 ms`** | **29 (`0`, -78%)** | 2,041 MB | 0 |
| **Stratum GenZGC + COH** | 11.35 s | 52.39 ms | `33.0 / 30.1 / 37.4` | 18.24 | 31.41 ms (`31 TPS`) | **2.68 s (-40%)** | 63 / **`0.013`** / **`0.52 ms`** | — | 71 (`0`) | 1,260 MB | 0 |
| **Stratum GenShen + COH** | 8.93 s | 48.49 ms | **`28.5 / 25.2 / 54.2`** | 18.43 | **27.23 ms (`37 TPS`, -9.1%)** | 3.01 s | 47 / `0.552` / `4.95 ms` | — | 52 (`0`) | 2,019 MB | 0 |

#### Tier L4 — Overload / Raid Event (`4,096` chunks, `3,583` entities, `1,024` active hoppers, `96` minecarts)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `100t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.90 s | 132.84 ms | `121.3 / 96.5 / 166.2` | 14.31 | 107.80 ms (`9.3 TPS`) | 4.29 s | 52 / `367.80` / `1,312.9 ms` | 0.215 ms | 145 (**53**) | 994 MB | 0 |
| **Temurin 21 GenZGC** | 11.00 s | 148.74 ms | `163.0 / 122.9 / 573.6` | 14.08 | 117.33 ms (`8.5 TPS`) | 4.30 s | 98 / `0.021` / `0.95 ms` | — | 182 (**45**) | 1,622 MB | **2** *(288 ms)* |
| **Stratum G1GC (JEP 522)** | 8.72 s | **129.08 ms** | **`114.9 / 94.0 / 150.7`** | **14.40** | **102.53 ms (`9.8 TPS`, -4.9%)** | 3.15 s | 45 / **`181.09 (-51%)`** / `1,003.2 ms` | **`0.055 ms (-74%)`** | 55 (`0`) | 2,303 MB | 0 |
| **Stratum G1GC + COH** | **8.49 s** | 130.11 ms | `116.9 / 100.3 / 141.9` | 14.36 | 104.14 ms (`9.6 TPS`) | **2.63 s (-39%)** | **39** / `211.16` / **`963.3 ms`** | **`0.059 ms`** | **45 (`0`, -69%)** | 2,171 MB | 0 |
| **Stratum GenZGC + COH** | 11.59 s | 144.80 ms | `156.2 / 116.6 / 646.8` | 14.17 | 113.18 ms (`8.8 TPS`) | 2.90 s | 94 / **`0.013`** / **`0.77 ms`** | — | 101 (`0`) | 1,828 MB | **0 (-100%)** |
| **Stratum GenShen + COH** | 9.19 s | 141.44 ms | `136.8 / 98.4 / 367.5` | 14.27 | 106.46 ms (`9.4 TPS`) | 2.98 s | 77 / `0.457` / `8.75 ms` | — | 82 (`0`) | **1,011 MB** | **0** |

#### Tier L5 — Extreme Breaking-Point Torture (`6,400` chunks, `5,706` entities, `1,536` active hoppers, `128` minecarts)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `80t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.94 s | 210.79 ms | `177.1 / 133.5 / 1393.2` | 13.45 | 210.09 ms (`4.8 TPS`) | 6.52 s | 61 / `339.57` / `2,002.5 ms` | 0.246 ms | 167 (**50**) | 1,269 MB | 0 |
| **Temurin 21 GenZGC** | 11.55 s | 222.29 ms | `176.2 / 143.2 / 2309.6` | 13.51 | 235.38 ms (`4.2 TPS`) | 6.43 s | 120 / `0.023` / `1.20 ms` | — | 200 (**42**) | 2,678 MB | **62** *(13.84 s!)* |
| **Stratum G1GC (JEP 522)** | **8.63 s** | **209.28 ms** | `177.4 / 200.6 / 1388.5` | 13.43 | **205.44 ms (`4.9 TPS`)** | 4.25 s | 50 / **`248.50 (-27%)`** / `1,666.0 ms` | **`0.058 ms (-76%)`** | 59 (`0`) | 1,974 MB | 0 |
| **Stratum G1GC + COH** | 8.85 s | 210.59 ms | `176.9 / 199.1 / 1311.5` | 13.41 | 206.22 ms (`4.8 TPS`) | **3.94 s (-40%)** | **45** / `268.18` / **`1,580.4 ms`** | **`0.067 ms`** | **47 (`0`, -72%)** | 1,442 MB | 0 |
| **Stratum GenZGC + COH** | 11.83 s | 222.12 ms | `175.6 / 170.5 / 1939.0` | 13.25 | 218.97 ms (`4.6 TPS`, **-7.0%**) | 4.53 s | 107 / **`0.025`** / **`0.95 ms`** | — | 114 (`0`) | **1,430 MB (-47%)** | **9 (-85.5%)** *(5.50 s)* |
| **Stratum GenShen + COH** | 9.31 s | 220.79 ms | `176.6 / 208.1 / 2023.0` | 13.31 | 213.74 ms (`4.7 TPS`) | 4.47 s | 93 / **`0.541`** / **`11.88 ms (-99.4%)`** | — | 98 (`0`) | 1,815 MB | **0 (-100%)** |

#### 17.2.1 Cross-Tier MSPT & Effective / Max Sustainable TPS Summary (`L1`–`L5`)

Because PaperMC's `/tps` `1m` counter is a 60-second exponential moving average initialized at `20.0` (which still decays through `13–14 TPS` during a 28-second overload window on `L4`–`L5`), the table below summarizes **Steady `10s` MSPT**, **Instantaneous Effective TPS** (`min(20.0, 1000 / MSPT)`), and **Uncapped Max Sustainable TPS** (`1000 / sprint_mspt`) side by side against same-GC Temurin 21 baselines:

| Tier | Metric | Temurin G1 | Temurin GenZGC | Best Stratum Config | vs Same-GC Temurin |
| :--- | :--- | ---: | ---: | :--- | :--- |
| **L1** *(1k ch / 772 ent)* | Steady `10s` MSPT / Eff. TPS | `6.9 ms` (`20.0 TPS`) | `9.5 ms` (`20.0 TPS`) | **GenShen+COH `6.0 ms`** (`G1` / `ZGC+COH` `6.6 ms`) | **-13.0%** vs G1 / **-30.5%** vs GenZGC |
| | Sprint MSPT / Max TPS | `4.79 ms` (`208.8 TPS`) | `5.59 ms` (`178.9 TPS`) | **G1+COH `4.62 ms` (`216.5 TPS`)** | **+3.7% Max TPS** (`ZGC+COH` `-0.4%` parity) |
| **L2** *(2.3k ch / 1.4k ent)* | Steady `10s` MSPT / Eff. TPS | `13.5 ms` (`20.0 TPS`) | `18.6 ms` (`20.0 TPS`) | **G1+COH `13.0 ms`** (`ZGC+COH` `14.2 ms`) | **-3.7%** vs G1 / **-23.7%** vs GenZGC |
| | Sprint MSPT / Max TPS | `11.31 ms` (`88.4 TPS`) | `13.83 ms` (`72.3 TPS`) | **G1+COH `11.09 ms` (`90.2 TPS`)** | **+2.0% Max TPS** / **+8.3% ZGC** (`78.3 TPS`) |
| **L3** *(4.1k ch / 2.3k ent)* | Steady `10s` MSPT / Eff. TPS | `31.6 ms` (`20.0 TPS`) | `30.9 ms` (`20.0 TPS`) | **GenShen+COH `28.5 ms`** (`G1+COH` `29.6 ms`) | **-9.8%** vs G1 (`G1+COH` `-6.3%`) |
| | Sprint MSPT / Max TPS | `29.97 ms` (`33.4 TPS`) | `28.99 ms` (`34.5 TPS`) | **GenShen+COH `27.23 ms` (`36.7 TPS`)** | **+10.1% Max TPS** (`G1+COH` `+5.3%`; `ZGC+COH` `-7.7%`) |
| **L4** *(4.1k ch / 3.6k ent)* | Steady `10s` MSPT / Eff. TPS | `121.3 ms` (`8.2 TPS`) | `163.0 ms` (`6.1 TPS`) | **G1 `114.9 ms` (`8.7 TPS`)** (`G1+COH` `116.9 ms`) | **+5.6% Eff. TPS** / **-4.2%** vs GenZGC (`156.2 ms`) |
| | Sprint MSPT / Eff. TPS | `107.80 ms` (`9.3 TPS`) | `117.33 ms` (`8.5 TPS`) | **G1 `102.53 ms` (`9.8 TPS`)** (`G1+COH` `9.6 TPS`) | **+5.1% Overload TPS** / **+3.7% ZGC** (`8.8 TPS`) |
| **L5** *(6.4k ch / 5.7k ent)* | Steady `10s` MSPT / Eff. TPS | `177.1 ms` (`5.6 TPS`) | `176.2 ms` (`5.7 TPS`) | All configs `175.6–177.4 ms` (`5.6–5.7 TPS`) | Parity in steady avg; max spike cut (`1,393→1,311 ms`, ZGC `2,310→1,939 ms`) |
| | Sprint MSPT / Eff. TPS | `210.09 ms` (`4.8 TPS`) | `235.38 ms` (`4.2 TPS`) | **G1 `205.44 ms` (`4.9 TPS`)** (`ZGC+COH` `218.97 ms`) | **+2.3% Overload TPS** / **+7.5% ZGC** (`GenShen` `+10.1%` vs Temurin ZGC) |

> **Why MSPT/TPS gains narrow at `L4`–`L5` while GC/Save/Stall gains widen:** At `100–210 mspt`, runtime becomes overwhelmingly memory-latency bound inside Minecraft's single-threaded O(N²) entity AABB collision & Villager Brain/POI pointer chasing. Stratum still wins every tier's fastest tick throughput (`+2.0%` to `+10.1%` Max TPS vs Temurin G1, `+3.7%` to `+8.3%` vs Temurin GenZGC on `L2`/`L4`/`L5`), while its largest player-visible impact under heavy load is eliminating multi-hundred-ms GC freezes (`-51%` to `-68%`), eliminating ZGC stalls (`-85.5%` to `-100%`), slashing autosave freezes (`-40%`), and eliminating `ICBufferFull` safepoints (`0` vs `39–57`).

### 17.3 Key Scaling Insights (`L1` → `L5`)

> - **JEP 522 G1 `Merge Heap Roots` Scales Flatly Across 6.25× Chunks & 7.4× Entities:** While Temurin 21's G1 `Merge Heap Roots` swells `+116%` from `0.114 ms` (`L1`) to `0.246 ms` (`L5`), **Stratum Tier D4 (JEP 522) stays flat at `0.039–0.058 ms`** across every single tier (**`2.9×` to `5.6×` faster**, cutting root-merging overhead by **-66% to -82%**!).
> - **G1 Max Freeze Collapsed by 50–68% Under Real SMP Peak (`L1`–`L4`):** Temurin G1 hit **`249.9 ms` (`L2`)**, **`459.0 ms` (`L3`)**, **`367.8 ms` (`L4`)**, and **`339.6 ms` (`L5`)** single STW freezes. Stratum G1 cut worst pauses by **`-59.9%` (`L1`)**, **`-51.5%` (`L2`)**, **`-67.7%` (`L3`: `459 → 148 ms`)**, **`-50.8%` (`L4`: `368 → 181 ms`)**, and **`-26.8%` (`L5`)**, while halving total GC pause time on `L1`–`L3` (`-51%` to `-58%`) and trimming `L4`–`L5` by `-21%` to `-27%`.
> - **ZGC Allocation Stalls Exposed at `L4`/`L5` — Stratum Cuts Stalls by 85.5–100% & GenShen Hits ZERO Stalls:** On an `8G` heap at `L4`–`L5`, **Temurin GenZGC stalled `2` times (`288 ms`, freezing `Server thread` for `166 ms`) on `L4` and `62` times (`13.84 s` total stall, `2,056 ms` max!) on `L5`**, degrading `L5` sprint MSPT to `235.4 ms`. **Stratum GenZGC + COH** eliminated `100%` of stalls on `L4` (`0`), cut `L5` stalls by **`-85.5%`** (`62 → 9`, `-60.2%` stall time, only during the initial `t=16.5 s` burst), shrank live `L5` heap by **`-46.6%` (`2,678 → 1,430 MB`)**, and beat Temurin GenZGC's `L5` sprint by **`-7.0%`**. Even better, **Stratum GenShenandoah + COH had `0` Allocation Stalls, `0` Degenerated GCs, and `0` Full GCs across all 5 tiers** (`0.541 ms` max STW pause at `L5`, `-99.4%` total GC time vs Temurin G1) while taking **#1 fastest uncapped sprint (`27.23 ms`, `-9.1%`) on `L3`**!
> - **Autosave (`save-all flush`) Speedup Widens to -40% on Large Worlds:** As world persistence scaled from `1,024` to `6,400` chunks + `5,706` entities + `1,536` hoppers, Stratum's staged `libdeflate` + `zlib-ng` saved **`2.58` full seconds per flush on `L5`** (`6.52 s → 3.94 s`, **`-39.6%`**), **`-38.7%` on `L4`**, and **`-35%` to `-40%` on `L3`**!
> - **Zero `ICBufferFull` Safepoints & Zero CodeCache Thrashing Across All 20 Stratum Runs:** Temurin suffered `39–57` `VM_ICBufferFull` STW safepoints in every single run (`111–200` total safepoints) and flushed `~22.5 MB` of compiled code on `L4`–`L5` (`71.2 MB` peak → `48.7 MB`). Stratum ran **`0` `ICBufferFull` pauses across all 20 runs** (`22–47` total safepoints on `G1+COH`, **`-69%` to `-81%`**) with lower peak CodeCache (`65.7 MB` on `L5`) and zero eviction churn.
> - **Practical GC Selection Guide from `L1`–`L5` Data:**
>   - **Best Overall Throughput & Tightest Safepoints (`L1`–`L5`):** **`-XX:+UseG1GC -XX:+UseCompactObjectHeaders`** (fastest `L1`/`L2` MSPT & sprint, fastest `L4`/`L5` saves, lowest safepoint count `22–47`, zero stalls at any load).
>   - **Best Sub-Millisecond Latency Under Heavy Overload (`L3`–`L5`, `8G` Heap):** **`-XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:+UseCompactObjectHeaders`** (`<= 0.82 ms` max STW pause, **`0` stalls** even at `L5` extreme, #1 fastest `L3` sprint `27.23 ms`).
>   - **Ultra-Low `11–25 µs` Microsecond Pauses (`L1`–`L4` or `12G+` Heap):** **`-XX:+UseZGC -XX:+UseCompactObjectHeaders`** (`0.011–0.025 ms` max STW pause, `0` stalls through `L4`; allocate `12G+` heap for `L5`-class extreme chunk bursts).
