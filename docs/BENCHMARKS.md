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
```
