# Stratum VM 25 — Benchmarks & Verification Report

**English** | [日本語 (docs/BENCHMARKS.ja.md)](BENCHMARKS.ja.md)

This document records the reproducible benchmark and CI verification results for **Stratum VM 25 `v25.0.0`** (OpenJDK `25.0.6` LTS baseline, branch `stratum-25`, benchmarked on JVM integration commit `e61da13906`) compared against stock **Eclipse Temurin `25.0.5.1+2-LTS`**.

All server, stress, microbenchmark, and AOTCache measurements were executed on clean, isolated **Google Cloud `c3d-standard-8` Spot** instances (eliminating background desktop/OS noise), complemented by automated **GitHub Actions** 9-stage full-smoke CI verification on both **Linux x64** and **Windows x64**.

---

## 1. Test Environment, Build Times & Binary Footprint

### 1.1 Hardware & Software Environment (Isolated Google Cloud)

| Property | Value |
| :--- | :--- |
| **Instance / CPU** | Google Cloud `c3d-standard-8` Spot — AMD EPYC 9B14 (Genoa Zen 4, 8 vCPUs, 4C / 8T, 32 MiB L3, AVX-512) |
| **Memory & Disk** | 31 GiB RAM, 145 GB root volume (0 B swap) |
| **OS / Kernel** | Ubuntu 24.04.5 LTS (Noble Numbat), Linux `7.0.0-1021-gcp` (amd64) |
| **Baseline JDK** | Eclipse Temurin `25.0.5.1+2-LTS` (`OpenJDK 64-Bit Server VM Temurin-25.0.5.1+2-LTS`) |
| **Stratum VM 25** | `25.0.6+-stratum` (`Stratum VM 64-Bit Server VM`, branch `stratum-25`, commit `e61da13906`) |
| **Minecraft Server** | PaperMC `1.21.4` build `#232` (`paper-1.21.4-232.jar`, `8G` heap) |

### 1.2 Build Times & `libjvm.so` Binary Sizes (GCP Zen 4, 8 vCPUs)

| Build Configuration | Build Time | `libjvm.so` Size | Notes |
| :--- | ---: | ---: | :--- |
| **Eclipse Temurin `25.0.5.1+2-LTS`** | *(prebuilt)* | `29M` | Upstream reference binary |
| **Stratum VM 25 Standard** (`-O3`) | `505 s` | `28M` | Default GCC release build |
| **Stratum VM 25 `--lto`** | `491 s` | **`24M`** | HotSpot `--enable-jvm-feature-link-time-opt` |
| **Stratum VM 25 `--lto --pgo`** | `1,266 s` *(A/B)* / `1,269 s` *(scaling)* | `25M` | 2-stage GCC PGO + LTO trained on Minecraft workloads |

---

## 2. 5-Tier Progressive-Load PaperMC 1.21.4 Scaling & JEP 514/515 `AOTCache` (GCP Zen 4)

Automated 30-run (**5 load tiers × 6 JVM/GC configurations**) scaling suite plus 4-run JEP 514/515 `AOTCache` boot suite executed via [scripts/gcp-paper-scaling-bench.sh](../scripts/gcp-paper-scaling-bench.sh) (`Stratum VM 25 --lto --pgo`, `8G` heap, `seed=424242`, `spigot.yml` `max-entity-collisions: 16`, `timeout-time: 600`).

### 2.1 Progressive Load Tier Definitions (`L1` → `L5`)

Every tier starts from an identical byte-for-byte deterministic pre-generated world:

| Tier | Profile | Force-Loaded Chunks | Summoned Entities | Active Hoppers | Moving Minecarts | `randomTickSpeed` & Tick Datapack Load | Uncapped Sprint |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- | ---: |
| **L1** | **Standard Heavy** | 1,024 (`32×32`) | 320 | 0 | 0 | `rts=60`; 200 ArmorStand `tp`+NBT + 120 Villager particles | 300 ticks |
| **L2** | **Busy SMP** | 2,304 (`48×48`) | 800 | 256 (128 pairs) | 0 | `rts=120`; +250 AS / 300 Villager / 150 Zombie / 100 Cow + selector scoreboard | 200 ticks |
| **L3** | **Peak SMP** | 4,096 (`64×64`) | 1,600 | 512 (256 pairs) | 48 | `rts=240`; +350 AS / 650 Villager / 350 Zombie / 250 Cow + proximity scans + powered-rail minecarts | 150 ticks |
| **L4** | **Overload / Raid Event** | 4,096 (`64×64`) | 2,800 | 1,024 (512 pairs) | 96 | `rts=400`; +500 AS / 1,100 Villager NBT writes / 700 Zombie / 500 Cow selector scans | 100 ticks |
| **L5** | **Extreme Breaking-Point** | 6,400 (`80×80`) | 4,500 | 1,536 (768 pairs) | 128 | `rts=600`; +800 AS / 1,700 Villager / 1,100 Zombie NBT writes / 700 Cow / 200 persistent Items | 80 ticks |

Each run executes: Boot → 10 s warmup → **28 s sustained real-time `/mspt` + `/tps` window** → **uncapped `/tick sprint`** → **`save-all flush`** → `stop`. **All 30/30 runs completed cleanly (`rc=0`).**

### 2.2 Complete 5-Tier × 6-Configuration Results Matrix (`8G` Heap, GCP Zen 4)

#### Tier L1 — Standard Heavy (`1,024` chunks, `320` summoned entities, `0` hoppers)

| Configuration | `rc` | Boot (s) | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `300t` (`ms/t` / Max TPS) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Stalls | Final Heap |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.17 | 7.89 ms | `6.6 / 5.8 / 8.2` | 20.00 | 6.72 ms (`148.0`) | 1.48 s | 17 / `80.714` / `308.74 ms` | 0.070 ms | 20 (`0`) | 0 | 415.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.15 | 11.27 ms | `7.4 / 6.4 / 13.7` | 20.00 | 5.44 ms (`183.0`) | 1.47 s | 36 / `0.015` / `0.37 ms` | — | 43 (`0`) | 0 | 636.0 MB |
| **Stratum 25 G1GC** | 0 | 8.21 | 7.89 ms | **`6.4 / 5.4 / 8.1`** | 20.00 | 4.78 ms (`209.0`) | 1.60 s | 21 / `31.063` / `180.63 ms` | 0.046 ms | 36 (`0`) | 0 | 425.0 MB |
| **Stratum 25 G1GC + COH** | 0 | **8.17** | 7.91 ms | `6.4 / 5.3 / 25.4` | 20.00 | **4.42 ms (`226.0`, -34.2%)** | **1.18 s** | 20 / **`30.850`** / **`168.12 ms`** | **`0.038 ms`** | 37 (`0`) | 0 | **396.0 MB** |
| **Stratum 25 GenZGC + COH** | 0 | 11.07 | 9.33 ms | `7.2 / 6.2 / 10.0` | 19.22 | 5.58 ms (`179.0`) | 1.35 s | 39 / `0.022` / **`0.35 ms`** | — | 46 (`0`) | 0 | 524.0 MB |
| **Stratum 25 GenShen + COH** | 0 | 8.84 | 8.54 ms | `6.7 / 5.4 / 14.4` | 20.00 | 6.01 ms (`166.0`) | 1.40 s | 24 / `0.919` / `3.63 ms` | — | 29 (`0`) | 0 | 491.0 MB |

#### Tier L2 — Busy SMP (`2,304` chunks, `800` summoned entities, `256` active hoppers)

| Configuration | `rc` | Boot (s) | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `200t` (`ms/t` / Max TPS) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Stalls | Final Heap |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.45 | 22.78 ms | `16.0 / 13.2 / 20.4` | 19.20 | 18.31 ms (`54.0`) | 2.76 s | 21 / `195.914` / `695.23 ms` | 0.176 ms | 25 (`0`) | 0 | 1,760.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.19 | 27.29 ms | `17.5 / 15.1 / 32.3` | 19.16 | 15.76 ms (`63.0`) | 2.94 s | 42 / `0.021` / `0.43 ms` | — | 49 (`0`) | 0 | 1,246.0 MB |
| **Stratum 25 G1GC** | 0 | **8.40** | 23.01 ms | **`15.7 / 13.6 / 21.2`** | 19.20 | **13.33 ms (`75.0`, -27.2%)** | **1.83 s (-33.7%)** | 24 / `162.194` / `380.10 ms` | **`0.044 ms`** | 41 (`0`) | 0 | 1,347.0 MB |
| **Stratum 25 G1GC + COH** | 0 | 8.53 | 23.51 ms | `16.1 / 13.9 / 19.1` | 19.20 | 14.44 ms (`69.0`) | 1.92 s | 23 / **`157.361`** / **`368.54 ms (-47.0%)`** | `0.047 ms` | 41 (`0`) | 0 | 1,248.0 MB |
| **Stratum 25 GenZGC + COH** | 0 | 11.16 | 24.02 ms | `16.8 / 14.0 / 20.9` | 19.22 | 14.22 ms (`70.0`) | 1.91 s | 48 / `0.022` / **`0.42 ms`** | — | 55 (`0`) | 0 | **718.0 MB (-42.4%)** |
| **Stratum 25 GenShen + COH** | 0 | 8.83 | 27.09 ms | `17.0 / 14.2 / 22.3` | 19.19 | 14.54 ms (`68.0`) | 1.96 s | 30 / `1.075` / `4.78 ms` | — | 35 (`0`) | 0 | 828.0 MB |

#### Tier L3 — Peak SMP (`4,096` chunks, `1,600` summoned entities, `512` active hoppers, `48` minecarts)

| Configuration | `rc` | Boot (s) | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `150t` (`ms/t` / Max TPS) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Stalls | Final Heap |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.48 | 52.92 ms | `33.1 / 29.4 / 52.3` | 19.17 | 33.80 ms (`29.0`) | 4.14 s | 25 / `197.551` / `984.29 ms` | 0.219 ms | 29 (`0`) | 0 | 1,158.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.45 | 62.49 ms | `38.4 / 32.0 / 65.5` | 17.78 | 34.05 ms (`29.0`) | 4.37 s | 61 / `0.020` / `0.64 ms` | — | 69 (`0`) | 0 | 1,248.0 MB |
| **Stratum 25 G1GC** | 0 | 8.51 | 52.94 ms | `33.3 / 29.2 / 42.3` | 18.41 | 30.67 ms (`32.0`) | 3.06 s | 27 / **`176.398`** / **`579.53 ms (-41.1%)`** | **`0.047 ms (-78.5%)`** | 43 (`0`) | 0 | 2,397.0 MB |
| **Stratum 25 G1GC + COH** | 0 | 8.67 | 55.51 ms | `33.6 / 29.7 / 43.0` | 18.31 | **30.64 ms (`32.0`, -9.3%)** | **2.67 s (-35.5%)** | 26 / `194.934` / `609.11 ms` | **`0.047 ms (-78.5%)`** | 42 (`0`) | 0 | 2,183.0 MB |
| **Stratum 25 GenZGC + COH** | 0 | 11.58 | 63.73 ms | `36.5 / 30.8 / 43.9` | 17.77 | 33.28 ms (`30.0`) | 3.00 s | 62 / `0.020` / **`0.57 ms`** | — | 70 (`0`) | 0 | 1,516.0 MB |
| **Stratum 25 GenShen + COH** | 0 | 9.19 | 67.81 ms | `41.0 / 35.2 / 54.6` | 17.47 | 36.46 ms (`27.0`) | 2.86 s | 33 / `0.451` / `4.71 ms` | — | 38 (`0`) | 0 | 1,268.0 MB |

#### Tier L4 — Overload / Raid Event (`4,096` chunks, `2,800` summoned entities, `1,024` active hoppers, `96` minecarts)

| Configuration | `rc` | Boot (s) | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `100t` (`ms/t` / Max TPS) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Stalls | Final Heap |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.57 | 149.92 ms | `160.5 / 26.9 / 474.5` | 14.50 | **115.93 ms (`8.0`)** | 4.20 s | 35 / `192.296` / `1,362.61 ms` | 0.236 ms | 38 (`0`) | 0 | 1,188.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.68 | 158.50 ms | `158.4 / 27.0 / 615.7` | 14.47 | 140.15 ms (`7.0`) | 4.54 s | 92 / `0.016` / `0.95 ms` | — | 100 (`0`) | **4** *(1,275.19 ms)* | 1,676.0 MB |
| **Stratum 25 G1GC** | 0 | 8.50 | 147.74 ms | `163.7 / 39.3 / 532.3` | 14.31 | 116.30 ms (`8.0`) | 3.10 s | 41 / `182.225` / `950.38 ms` | `0.055 ms` | 59 (`0`) | 0 | 1,193.0 MB |
| **Stratum 25 G1GC + COH** | 0 | **8.42** | **147.68 ms** | `163.3 / 39.7 / 552.2` | 14.40 | 117.05 ms (`8.0`) | **3.09 s (-26.4%)** | 39 / **`173.880`** / **`883.07 ms (-35.2%)`** | **`0.052 ms (-78.0%)`** | 54 (`0`) | 0 | **1,137.0 MB** |
| **Stratum 25 GenZGC + COH** | 0 | 11.45 | 166.37 ms | `175.2 / 51.3 / 1131.9` | 13.94 | 133.80 ms (`7.0`, -4.5%) | 3.22 s | 92 / **`0.014`** / **`0.77 ms`** | — | 100 (`0`) | **0 (-100%)** | 1,794.0 MB |
| **Stratum 25 GenShen + COH** | 0 | 9.27 | 166.56 ms | `175.6 / 54.1 / 762.4` | 14.23 | 135.16 ms (`7.0`) | **3.09 s** | 50 / `0.898` / `7.67 ms` | — | 55 (`0`) | **0** | 1,880.0 MB |

#### Tier L5 — Extreme Breaking-Point (`6,400` chunks, `4,500` summoned entities, `1,536` active hoppers, `128` minecarts)

| Configuration | `rc` | Boot (s) | RT `5s` Avg | RT `10s` (`avg/min/max`) | `1m` TPS | Sprint `80t` (`ms/t` / Max TPS) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Stalls | Final Heap |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.84 | 189.18 ms | `175.5 / 16.7 / 672.5` | 14.34 | 220.89 ms (`4.0`) | 6.22 s | 39 / `208.692` / `2,110.94 ms` | 0.302 ms | 43 (`0`) | 0 | 1,508.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.82 | 188.61 ms | `170.6 / 24.6 / 2272.2` | 13.93 | 247.10 ms (`4.0`) | 6.45 s | 119 / `0.024` / `1.32 ms` | — | 127 (`0`) | **91** *(14,415.45 ms)* | 2,966.0 MB |
| **Stratum 25 G1GC** | 0 | 9.10 | 208.53 ms | `176.0 / 49.3 / 861.1` | 13.69 | 214.61 ms (`4.0`) | **4.01 s (-35.5%)** | 48 / `256.259` / `1,548.73 ms` | `0.057 ms` | 61 (`0`) | 0 | **1,450.0 MB** |
| **Stratum 25 G1GC + COH** | 0 | 8.93 | 201.28 ms | `175.5 / 29.8 / 984.7` | 13.83 | **210.60 ms (`4.0`, -4.7%)** | 4.69 s | 44 / `247.394` / **`1,440.18 ms (-31.8%)`** | **`0.051 ms (-83.1%)`** | 59 (`0`) | 0 | 1,539.0 MB |
| **Stratum 25 GenZGC + COH** | 0 | 11.85 | 215.71 ms | `175.1 / 49.0 / 1944.6` | 13.58 | 245.60 ms (`4.0`) | 4.30 s | 109 / **`0.017`** / **`0.92 ms`** | — | 116 (`0`) | **7 (-92.3%)** *(7,476.16 ms)* | 1,628.0 MB (-45.1%) |
| **Stratum 25 GenShen + COH** | 0 | 9.57 | 213.04 ms | `175.0 / 61.0 / 1000.8` | 13.38 | 246.80 ms (`4.0`) | 4.43 s | 70 / `0.496` / `10.10 ms` | — | 75 (`0`) | **0 (-100%)** | 2,264.0 MB |

### 2.3 JEP 514/515 `AOTCache` Boot Time Comparison (PaperMC 1.21.4 `L1`, `8G` Heap)

| Configuration | Phase | Flag | Boot Time (s) | `rc` | Speedup vs Train |
| :--- | :--- | :--- | ---: | ---: | ---: |
| **Stratum 25 G1GC (`stratum-g1-aot`)** | Train | `-XX:AOTCacheOutput=...` | `8.50 s` | 0 | — |
| **Stratum 25 G1GC (`stratum-g1-aot`)** | Cached | `-XX:AOTCache=...` | **`5.94 s`** | 0 | **`-2.56 s` (`-30.1%`)** |
| **Stratum 25 G1GC + COH (`stratum-g1-coh-aot`)** | Train | `-XX:AOTCacheOutput=...` | `8.24 s` | 0 | — |
| **Stratum 25 G1GC + COH (`stratum-g1-coh-aot`)** | Cached | `-XX:AOTCache=...` | **`5.91 s`** | 0 | **`-2.33 s` (`-28.3%`)** |

### 2.4 Scaling Observations & Honest Trade-Offs

- **JEP 522 `Merge Heap Roots` scales flatly across `L1`–`L5`:** Temurin 25 G1 grows `+331%` (`0.070 → 0.302 ms`), whereas Stratum 25 `G1+COH` stays at **`0.038–0.052 ms`** (**`-45.7%` to `-83.1%`**, up to **`5.92×` faster**), cutting G1 total STW GC time by **`-31.8%` to `-47.0%`** across every tier.
- **`save-all flush` scales with world size:** Staged `libdeflate` + `zlib-ng` reduces `L2`–`L5` saves by **`-26.4%` to `-35.5%`** (`L5`: `6.22 s → 4.01 s`, saving `2.21 s` per flush).
- **ZGC stalls under extreme overload & GenShen zero-stall guarantee:** Under `8G` heap pressure, Temurin 25 GenZGC hit `4` stalls (`1,275.19 ms`) on `L4` and **`91` stalls (`14,415.45 ms`)** on `L5`. Stratum 25 `GenZGC+COH` eliminated all `L4` stalls (`0`), cut `L5` stalls by **`-92.3%` (`91 → 7`, `7,476.16 ms`)**, and reduced `L5` final heap by **`-45.1%` (`2,966 → 1,628 MB`)**. Stratum 25 `GenShen+COH` achieved **`0` stalls across all 5 tiers** (`<= 1.075 ms` max STW pause).
- **Trade-offs observed at `L4`/`L5`:**
  - On `L1`–`L3`, Stratum G1/G1+COH leads uncapped Sprint MSPT by **`-9.3%` to `-34.2%`**. On `L4` and `L5`, where single-threaded Minecraft entity/hopper CPU saturates >100 ms/tick, `stratum-g1` / `stratum-g1-coh` maintain lower Sprint MSPT on `L5` (`210.60` vs `220.89 ms`), lower total STW GC time (`-31.8%` to `-35.2%`), and much faster `save-all`, but showed higher real-time `5s` averages on `L5` (`201.28–208.53 ms` vs `189.18 ms`) and higher single max G1 pause on `L5` (`247.394–256.259 ms` vs `208.692 ms`).
  - `GenShen+COH` trades higher steady/sprint MSPT on `L3`–`L5` (e.g., `L3` Sprint `36.46 ms` vs `30.64 ms` on `G1+COH`) in exchange for sub-millisecond STW pauses (`0.451–1.075 ms` max) and zero allocation stalls.
  - Because OpenJDK 25 already includes upstream ICStubs removal, all 30 runs (both Temurin 25 and Stratum 25) recorded `0` `ICBufferFull` safepoints.

---

## 3. Standard vs `--lto` vs `--lto --pgo` A/B Benchmarks (GCP Zen 4)

Executed via [scripts/gcp-lto-pgo-bench.sh](../scripts/gcp-lto-pgo-bench.sh) on an isolated `c3d-standard-8` Spot VM comparing **Eclipse Temurin `25.0.5.1+2-LTS`** against **Stratum VM 25 Standard (`std`)**, **`--lto`**, and **`--lto --pgo`**.

### 3.1 Single-Thread Microbenchmarks (`StratumBench`, `2G` Heap)

| Benchmark (`StratumBench`, 1T) | Temurin 25 | Stratum `std` | Stratum `--lto` | Stratum `--lto --pgo` | Best Stratum vs Temurin |
| :--- | ---: | ---: | ---: | ---: | ---: |
| `Thread.sleep(50)` avg / p95 / max | `0.09 / 0.10 / 0.10 ms` | `0.05 / 0.07 / 0.07 ms` | **`0.04 / 0.04 / 0.04 ms`** | `0.05 / 0.07 / 0.07 ms` | **-55.6% overshoot** |
| `Thread.sleep(10)` avg / p95 / max | `0.08 / 0.09 / 0.10 ms` | `0.03 / 0.06 / 0.07 ms` | **`0.03 / 0.04 / 0.04 ms`** | `0.03 / 0.04 / 0.06 ms` | **-62.5% overshoot** |
| `Thread.sleep(5)` avg / p95 / max | `0.07 / 0.08 / 0.11 ms` | **`0.02 / 0.03 / 0.05 ms`** | `0.02 / 0.05 / 0.06 ms` | `0.03 / 0.05 / 0.05 ms` | **-71.4% overshoot** |
| `LockSupport.parkNanos(5ms)` avg / p95 / max | `0.07 / 0.08 / 0.09 ms` | **`0.02 / 0.03 / 0.03 ms`** | **`0.02 / 0.03 / 0.03 ms`** | `0.03 / 0.04 / 0.04 ms` | **-71.4% overshoot** |
| `System.nanoTime()` | `25.86 ns` (`38.7 M/s`) | `25.87 ns` (`38.6 M/s`) | **`25.85 ns` (`38.7 M/s`)** | `26.51 ns` (`37.7 M/s`) | Parity |
| JNI transition (`Runtime.maxMemory`) | `11.31 ns` (`88.4 M/s`) | `10.86 ns` (`92.0 M/s`) | **`10.42 ns` (`96.0 M/s`)** | `10.59 ns` (`94.4 M/s`) | **-7.9% latency (+8.6%)** |
| `libzip` 32KB **Deflate** | `68.7 MB/s` | **`166.5 MB/s`** | `166.3 MB/s` | `152.2 MB/s` | **2.42× faster** |
| `libzip` 32KB **Inflate** | `622.4 MB/s` | **`1,340.3 MB/s`** | `1,340.2 MB/s` | `1,251.7 MB/s` | **2.15× faster** |
| `AES/CFB8` 4KB **Encrypt** | `43.9 MB/s` | `64.2 MB/s` | **`64.4 MB/s`** | `64.2 MB/s` | **1.47× faster** |
| `AES/CFB8` 4KB **Decrypt** | `44.5 MB/s` | `630.1 MB/s` | **`630.6 MB/s`** | `625.5 MB/s` | **14.17× faster** |
| `DataInputStream.readUTF` (NBT) | `17.09 M/s` | **`45.41 M/s`** | `45.15 M/s` | `44.88 M/s` | **2.66× faster** |
| MC Alloc Churn (`128 MB` live) | `11.0 ms` (`0` GCs) | **`10.7 ms`** (`0` GCs) | **`10.7 ms`** (`0` GCs) | `17.6 ms` (`0` GCs) | **-2.7% (`std`/`--lto`)** |

### 3.2 8-Thread Full-Core Stress Benchmarks (`HighLoadStressBench`, `4G` Heap)

#### G1GC (`-XX:+UseG1GC`)

| 8-Thread Stress Workload (`4G`, G1GC) | Temurin 25 | Stratum `std` | Stratum `--lto` | Stratum `--lto --pgo` | Best Stratum vs Temurin |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **[1] 8T Anvil 32KB RoundTrip** | `47.8 MB/s` | **`324.1 MB/s`** | `320.1 MB/s` | `297.0 MB/s` | **6.78× faster** |
| **[2] 8T Netty `AES/CFB8` 4KB Enc / Dec** | `315.3 / 322.2 MB/s` | **`497.1` / `2,370.6 MB/s`** | `493.6` / **`2,442.2 MB/s`** | `495.3 / 2,349.1 MB/s` | **1.58× Enc / 7.58× Dec** |
| **[3] 8T NBT `writeUTF+readUTF`** | `38.18 M pairs/s` | `54.86 M pairs/s` | **`58.02 M pairs/s`** | `57.22 M pairs/s` | **1.52× faster** |
| **[4] 8T MC Tick Sim (`Poly+RAM+atan2`)** | `180.74 Mops/s` (`64 B/op`) | `292.18 Mops/s` (`24 B/op`) | **`294.59 Mops/s` (`24 B/op`)** | `292.71 Mops/s` (`24 B/op`) | **1.63× faster (-62.5% alloc)** |
| **[5] 8T `RecursiveLock(d=8)+idHash`** | `44.12 Mops/s` | `30.60 Mops/s` | **`50.99 Mops/s`** | `31.17 Mops/s` | **+15.6% (`--lto`)** *(see trade-off note)* |
| **[6] 8T `DirectByteBuffer` Churn** | `210.3 K allocs/s` | `507.2 K allocs/s` | **`520.7 K allocs/s`** | `514.7 K allocs/s` | **2.48× faster** |
| **[7] Jitter (`20TPS` / `144Hz` / `240Hz`)** | `+0.10 / +0.08 / +0.07 ms` | **`+0.04 / +0.03 / +0.02 ms`** | **`+0.04 / +0.03 / +0.02 ms`** | **`+0.04 / +0.03 / +0.02 ms`** | **2.5× – 3.5× tighter** |

#### Generational ZGC (`-XX:+UseZGC`)

| 8-Thread Stress Workload (`4G`, ZGC) | Temurin 25 | Stratum `std` | Stratum `--lto` | Stratum `--lto --pgo` | Best Stratum vs Temurin |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **[1] 8T Anvil 32KB RoundTrip** | `48.2 MB/s` | `322.3 MB/s` | **`323.0 MB/s`** | `294.6 MB/s` | **6.70× faster** |
| **[2] 8T Netty `AES/CFB8` 4KB Enc / Dec** | `237.2 / 321.9 MB/s` | `473.7 / 2,418.7 MB/s` | `481.1 / 2,447.4 MB/s` | **`487.1 / 2,466.0 MB/s`** | **2.05× Enc / 7.66× Dec** |
| **[3] 8T NBT `writeUTF+readUTF`** | `43.67 M pairs/s` | `51.98 M pairs/s` | `52.42 M pairs/s` | **`59.15 M pairs/s`** | **1.35× faster** |
| **[4] 8T MC Tick Sim (`Poly+RAM+atan2`)** | `163.58 Mops/s` (`64 B/op`) | `283.11 Mops/s` (`24 B/op`) | `288.57 Mops/s` (`24 B/op`) | **`290.18 Mops/s` (`24 B/op`)** | **1.77× faster (-62.5% alloc)** |
| **[5] 8T `RecursiveLock(d=8)+idHash`** | `31.15 Mops/s` | `28.69 Mops/s` | `34.81 Mops/s` | **`38.06 Mops/s`** | **+22.2% (`--lto --pgo`)** |
| **[6] 8T `DirectByteBuffer` Churn** | `164.3 K allocs/s` | **`502.5 K allocs/s`** | `480.4 K allocs/s` | `480.5 K allocs/s` | **3.06× faster** |
| **[7] Jitter (`20TPS` / `144Hz` / `240Hz`)** | `+0.08 / +0.08 / +0.07 ms` | `+0.04 / +0.03 / +0.02 ms` | `+0.04 / +0.03 / +0.03 ms` | **`+0.03 / +0.04 / +0.03 ms`** | **2.0× – 3.5× tighter** |

> **Honest Trade-Off Notes on A/B Stress Results:**
> - **`RecursiveLock(d=8)+idHash` (8T, non-COH):** Without `-XX:+UseCompactObjectHeaders`, `std` (`30.60` G1 / `28.69` ZGC) and `--lto --pgo` G1 (`31.17`) trailed Temurin (`44.12` G1 / `31.15` ZGC) due to heavy contended monitor/hash-code variance; `--lto` G1 (`50.99 Mops/s`) and `--lto --pgo` ZGC (`38.06 Mops/s`) exceeded Temurin.
> - **`--lto` vs `--lto --pgo`:** `--lto` alone builds in `491 s` (vs `1,266 s` for 2-stage PGO), produces the smallest `libjvm.so` (`24M`), and matches or slightly outperforms `--lto --pgo` on several G1 and `StratumBench` microbenchmarks. `--lto --pgo` delivers its clearest gains on ZGC (`HighLoadStressBench` ZGC NBT/Tick/Lock and PaperMC ZGC MSPT).

### 3.3 PaperMC 1.21.4 LTO/PGO A/B Results (`8G` Heap, `1,024` Chunks, `320` Entities, `rts=60`, 30 Samples)

| Configuration | Boot (s) | MSPT `5s` Avg | MSPT Min | MSPT Peak Max | GC Pauses | GC Avg | GC p99 | GC Max |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 8.29 | 7.49 ms | 5.50 ms | 54.50 ms | 17 | 20.336 ms | 97.138 ms | 97.138 ms |
| **Stratum 25 `std` G1GC** | 8.30 | 7.49 ms | 5.40 ms | **30.80 ms** | 21 | **9.500 ms** | 39.779 ms | 39.779 ms |
| **Stratum 25 `--lto` G1GC** | **8.22** | **7.29 ms** | **5.20 ms** | 31.60 ms | 19 | 10.121 ms | **38.448 ms** | **38.448 ms (-60.4%)** |
| **Stratum 25 `--lto --pgo` G1GC** | 8.25 | 7.31 ms | **5.20 ms** | 31.10 ms | 20 | 9.520 ms | 41.357 ms | 41.357 ms |
| **Temurin 25 GenZGC** | 10.36 | 8.72 ms | 6.00 ms | **17.50 ms** | 41 | 0.011 ms | 0.026 ms | 0.026 ms |
| **Stratum 25 `std` GenZGC** | 11.84 | 8.53 ms | 5.70 ms | 21.80 ms | 40 | 0.011 ms | 0.015 ms | 0.015 ms |
| **Stratum 25 `--lto` GenZGC** | 11.21 | 8.34 ms | 5.30 ms | 21.30 ms | 39 | 0.009 ms | 0.018 ms | 0.018 ms |
| **Stratum 25 `--lto --pgo` GenZGC** | 11.21 | **8.20 ms (-6.0%)** | **5.20 ms** | 19.70 ms | 39 | **0.008 ms** | **0.013 ms** | **0.013 ms (-50.0%)** |

---

## 4. GitHub Actions Cloud CI Verification (Linux x64 & Windows x64)

Automated builds and 9-stage full-smoke verification are defined in [.github/workflows/stratum-release.yml](../.github/workflows/stratum-release.yml) and passed on **GitHub Actions Run `51055054108`** (integration commit `e61da13906`) for both **Linux x64 (`ubuntu-24.04`)** and **Windows x64 (`windows-2022`)**:

| Stage | Verification Scope | Linux x64 (`ubuntu-24.04`) | Windows x64 (`windows-2022`) |
| :--- | :--- | :--- | :--- |
| **[1/9]** | Version (`25.0.6`, no `-internal`), `java.vendor = Stratum VM`, `USE_EXTERNAL_LIBZ := false`, `libsimdsort.so` (`avx2_sort`/`avx2_partition` exports & 0 EVEX in `avx2-x86_64-qsort.o`) / `simdsort.dll` | PASS | PASS |
| **[2/9]** | Compile `StratumSmokeTest`, `StratumBench`, `HighLoadStressBench` with built JDK 25 `javac` | PASS | PASS |
| **[3/9]** | `StratumProfile` 18-case matrix (`off`/`client`/`server` × `G1`/`ZGC`/`GenShen` × `std`/`COH`) + explicit flag precedence (`-XX:MaxGCPauseMillis=123`) | PASS | PASS |
| **[4/9]** | Core full smoke (`StratumSmokeTest --mode=core`) + NMT summary + `-Xlog:library` `simdsort` load verification | PASS | PASS |
| **[5/9]** | VEX-256 `VPCLMULQDQ` CRC32 / CRC32C correctness under `-XX:UseAVX=2` | PASS | PASS |
| **[6/9]** | `DirectByteBuffer` reclamation under `-XX:+DisableExplicitGC -XX:MaxDirectMemorySize=64M` across G1, ZGC, and GenShen | PASS | PASS |
| **[7/9]** | x86_64 AES-NI 8-way `AES/CFB8` bit-exact digest parity vs `-XX:-UseAESIntrinsics` | PASS | PASS |
| **[8/9]** | JEP 522 G1 `VerifyBeforeGC` / `VerifyAfterGC` (std & COH) + obsolete flag tolerance (`-XX:G1UpdateBufferSize=256 -XX:+DeferInitialCardMark`) | PASS | PASS |
| **[9/9]** | JEP 514/515 `AOTCache` JAR round-trip (`-XX:AOTCacheOutput` → `-XX:AOTCache`) under `StratumProfile=server` (std & COH) | PASS | PASS |

---

## 5. Reproducing Benchmarks

```bash
# 1. Isolated Google Cloud 5-Tier PaperMC 1.21.4 Scaling + JEP 514/515 AOTCache (auto-deletes VM)
bash scripts/gcp-paper-scaling-bench.sh \
  --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a \
  --machine-type c3d-standard-8 --spot --aot-boot

# 2. Isolated Google Cloud Standard vs --lto vs --lto --pgo A/B Suite (auto-deletes VM)
bash scripts/gcp-lto-pgo-bench.sh \
  --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a \
  --machine-type c3d-standard-8 --spot --paper-heap 8G

# 3. Local 8-Thread High-Load Stress Benchmark
javac benchmarks/HighLoadStressBench.java
java -Xms4G -Xmx4G -XX:+UseG1GC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
  -cp benchmarks HighLoadStressBench

# 4. Local Single-Thread Microbenchmarks
javac benchmarks/StratumBench.java
java -Xms2G -Xmx2G -XX:+UseZGC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
  -cp benchmarks StratumBench
```
