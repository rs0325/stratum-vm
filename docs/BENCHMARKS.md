# Stratum VM `v1.0.0` — Benchmarks & Verification Report

**English** | [日本語 (docs/BENCHMARKS.ja.md)](BENCHMARKS.ja.md)

This document records the reproducible benchmark and verification results for the latest **Stratum VM `v1.0.0`** release (`stratum-21`, OpenJDK `21.0.14` LTS baseline) compared against stock **Eclipse Temurin `21.0.13.1+2-LTS`**.

All primary server and multi-threaded benchmarks are executed on clean, isolated **Google Cloud `c3d-standard-8`** instances (eliminating background desktop/OS load noise), complemented by native **Windows 11 x64** verification and SIMD benchmarks.

---

## 1. Test Environments & `v1.0.0` Build Footprint

| Property | Environment A: Isolated Google Cloud (Linux x64) | Environment B: Native Windows 11 x64 |
| :--- | :--- | :--- |
| **Instance / CPU** | `c3d-standard-8` Spot — AMD EPYC 9B14 (Genoa Zen 4, 8 vCPUs, 32 MiB L3, AVX-512) | AMD Ryzen 7 5700X (Zen 3, 8C / 16T, AVX2 + FMA + AES-NI) |
| **Memory** | 31 GiB RAM | 64 GB DDR4 |
| **OS / Kernel** | Ubuntu 24.04 LTS, Linux `7.0.0-1021-gcp` (amd64) | Windows 11 (amd64), native NTFS |
| **Baseline JDK** | Eclipse Temurin `21.0.13.1+2-LTS` (`libjvm.so` `27.06 MB`) | Same-build baseline (`UseSIMDForArraySort=false`) / Stock Temurin 21 |
| **Stratum VM `v1.0.0`** | GCC `--lto --pgo` (`1,551` `.gcda` files, `libjvm.so` **`24.05 MB` `-11.1%`**, `libsimdsort.so` `299.8 KB`) | MSVC 19.44 (`jvm.dll` `15 MB`, **`simdsort.dll` `266 KB`**, 64-bit CDS `classes.jsa` `15 MB`) |

---

## 2. 5-Tier Progressive-Load PaperMC 1.21.4 Server Scaling (`L1`–`L5`, GCP Zen 4)

Automated 30-run (**5 load tiers × 6 JVM/GC configurations**) scaling benchmark run via [scripts/gcp-paper-scaling-bench.sh](../scripts/gcp-paper-scaling-bench.sh) on a fresh ephemeral **`c3d-standard-8` Spot** VM (PaperMC `1.21.4` build `#232`, `8G` heap, `seed=424242`, `spigot.yml` `max-entity-collisions: 16`, `timeout-time: 600`).

### 2.1 Progressive Load Tier Definitions (`L1` Standard Heavy → `L5` Extreme Breaking-Point)

Every tier starts from an identical byte-for-byte deterministic world with verified chunk and entity counts:

| Tier | Profile | Force-Loaded Chunks | Summoned / Total Verified Entities | Active Hoppers | Moving Minecarts | `randomTickSpeed` & Tick Datapack Load | Uncapped Sprint |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- | ---: |
| **L1** | **Standard Heavy** | 1,024 (`32×32`) | 320 / 772 | 0 | 0 | `rts=60`; 200 ArmorStand `tp` + NBT + 120 Villager particles | 300 ticks |
| **L2** | **Busy SMP** | 2,304 (`48×48`) | 800 / 1,396 | 256 (128 pairs) | 0 | `rts=120`; +Zombie/Cow water arena collisions + Villager selector scoreboard | 200 ticks |
| **L3** | **Peak SMP (Near 50 ms Cliff)** | 4,096 (`64×64`) | 1,600 / 2,349 | 512 (256 pairs) | 48 | `rts=240`; +650 Villagers + Zombie proximity scans + powered-rail minecarts | 150 ticks |
| **L4** | **Overload / Raid Event (>2× Budget)** | 4,096 (`64×64`) | 2,800 / 3,583 | 1,024 (512 pairs) | 96 | `rts=400`; +1,100 Villager NBT writes + Cow selector scans + dense arena | 100 ticks |
| **L5** | **Extreme Breaking-Point (>4× Budget)** | 6,400 (`80×80`) | 4,500 / 5,706 | 1,536 (768 pairs) | 128 | `rts=600`; +200 persistent water Items + Zombie NBT writes + 6,400-chunk flush | 80 ticks |

Each run executes: Boot → 10 s warmup → **28 s sustained real-time `/mspt` + `/tps` window** → **uncapped `/tick sprint`** (100% CPU & GC saturation, zero sleep) → **`save-all flush`** (Anvil `.mca` compression) → `stop`. All 30/30 runs exited cleanly (`rc=0`).

### 2.2 Complete 5-Tier × 6-JVM/GC Results Matrix (`8G` Heap, GCP Zen 4)

#### Tier L1 — Standard Heavy (`1,024` chunks, `772` entities, `0` hoppers)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | Sprint `300t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.40 s | 7.90 ms | `6.9 / 5.7 / 22.9` | 4.79 ms (`208.8 TPS`) | 1.49 s | 26 / `96.62` / `372.7 ms` | 0.114 ms | 112 (**42**) | 707 MB | 0 |
| **Temurin 21 GenZGC** | 10.42 s | 9.37 ms | `9.5 / 8.5 / 11.1` | 5.59 ms (`178.9 TPS`) | 1.46 s | 33 / `0.013` / `0.34 ms` | — | 111 (**39**) | 1,000 MB | 0 |
| **Stratum G1GC (JEP 522)** | 8.09 s | 7.84 ms | `6.6 / 5.1 / 24.2` | 4.94 ms (`202.4 TPS`) | 1.18 s | 19 / **`38.74`** / `176.9 ms` | **`0.039 ms`** | 30 (`0`) | 429 MB | 0 |
| **Stratum G1GC + COH** | **7.70 s** | **7.30 ms** | `6.7 / 5.1 / 28.5` | **4.62 ms (`216.5 TPS`)** | 1.10 s | **15** / `54.79` / **`172.7 ms`** | **`0.043 ms`** | **22 (`0`, -80%)** | **406 MB** | 0 |
| **Stratum GenZGC + COH** | 11.34 s | 8.31 ms | `6.6 / 5.8 / 8.8` | 5.61 ms (`178.3 TPS`) | 1.13 s | 36 / **`0.011`** / **`0.29 ms`** | — | 43 (`0`) | 666 MB | 0 |
| **Stratum GenShen + COH** | 8.29 s | 7.56 ms | **`6.0 / 5.1 / 7.5`** | 4.85 ms (`206.2 TPS`) | **1.06 s** | 32 / `0.312` / `2.22 ms` | — | 37 (`0`) | 707 MB | 0 |

#### Tier L2 — Busy SMP (`2,304` chunks, `1,396` entities, `256` active hoppers)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | Sprint `200t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.56 s | 15.79 ms | `13.5 / 12.0 / 20.2` | 11.31 ms (`88.4 TPS`) | 2.64 s | 28 / `249.93` / `720.7 ms` | 0.146 ms | 118 (**50**) | 1,477 MB | 0 |
| **Temurin 21 GenZGC** | 10.65 s | 18.89 ms | `18.6 / 13.7 / 24.0` | 13.83 ms (`72.3 TPS`) | 2.75 s | 47 / `0.014` / `0.46 ms` | — | 134 (**49**) | 2,290 MB | 0 |
| **Stratum G1GC (JEP 522)** | 8.17 s | 15.71 ms | `13.4 / 11.9 / 18.6` | 11.61 ms (`86.1 TPS`) | 1.91 s | 24 / **`121.25`** / `321.3 ms` | **`0.042 ms`** | 39 (`0`) | 1,110 MB | 0 |
| **Stratum G1GC + COH** | **8.12 s** | **15.44 ms** | **`13.0 / 11.8 / 17.7`** | **11.09 ms (`90.2 TPS`)** | **1.79 s (-32%)** | **18** / `133.94` / **`300.9 ms`** | **`0.043 ms`** | **23 (`0`, -81%)** | 1,027 MB | 0 |
| **Stratum GenZGC + COH** | 11.12 s | 17.26 ms | `14.2 / 12.8 / 17.3` | 12.77 ms (`78.3 TPS`) | 1.83 s | 50 / **`0.013`** / **`0.42 ms`** | — | 57 (`0`) | 826 MB | 0 |
| **Stratum GenShen + COH** | 8.46 s | 19.45 ms | `14.1 / 12.1 / 29.0` | 12.55 ms (`79.7 TPS`) | 1.89 s | 40 / `0.819` / `4.25 ms` | — | 45 (`0`) | **787 MB** | 0 |

#### Tier L3 — Peak SMP Near 50 ms Cliff (`4,096` chunks, `2,349` entities, `512` active hoppers, `48` minecarts)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | Sprint `150t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.72 s | 43.31 ms | `31.6 / 28.8 / 35.6` | 29.97 ms (`33.4 TPS`) | 4.15 s | 35 / `458.97` / `1,027.7 ms` | 0.231 ms | 132 (**57**) | 1,157 MB | 0 |
| **Temurin 21 GenZGC** | 10.96 s | 44.79 ms | `30.9 / 28.3 / 35.0` | 28.99 ms (`34.5 TPS`) | 4.43 s | 62 / `0.014` / `0.57 ms` | — | 147 (**48**) | 1,184 MB | 0 |
| **Stratum G1GC (JEP 522)** | **8.29 s** | **41.45 ms** | `31.1 / 28.8 / 35.5` | 29.40 ms (`34.0 TPS`) | 2.71 s | 29 / **`148.29 (-68%)`** / **`505.3 ms`** | **`0.041 ms (-82%)`** | 47 (`0`) | 2,050 MB | 0 |
| **Stratum G1GC + COH** | 8.41 s | 41.91 ms | `29.6 / 27.0 / 34.1` | 28.47 ms (`35.1 TPS`) | 2.75 s | **22** / `193.52` / `511.7 ms` | **`0.051 ms`** | **29 (`0`, -78%)** | 2,041 MB | 0 |
| **Stratum GenZGC + COH** | 11.35 s | 52.39 ms | `33.0 / 30.1 / 37.4` | 31.41 ms (`31.8 TPS`) | **2.68 s (-40%)** | 63 / **`0.013`** / **`0.52 ms`** | — | 71 (`0`) | 1,260 MB | 0 |
| **Stratum GenShen + COH** | 8.93 s | 48.49 ms | **`28.5 / 25.2 / 54.2`** | **27.23 ms (`36.7 TPS`, -9.1%)** | 3.01 s | 47 / `0.552` / `4.95 ms` | — | 52 (`0`) | 2,019 MB | 0 |

#### Tier L4 — Overload / Raid Event (`4,096` chunks, `3,583` entities, `1,024` active hoppers, `96` minecarts)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | Sprint `100t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.90 s | 132.84 ms | `121.3 / 96.5 / 166.2` | 107.80 ms (`9.3 TPS`) | 4.29 s | 52 / `367.80` / `1,312.9 ms` | 0.215 ms | 145 (**53**) | 994 MB | 0 |
| **Temurin 21 GenZGC** | 11.00 s | 148.74 ms | `163.0 / 122.9 / 573.6` | 117.33 ms (`8.5 TPS`) | 4.30 s | 98 / `0.021` / `0.95 ms` | — | 182 (**45**) | 1,622 MB | **2** *(288 ms)* |
| **Stratum G1GC (JEP 522)** | 8.72 s | **129.08 ms** | **`114.9 / 94.0 / 150.7`** | **102.53 ms (`9.8 TPS`, -4.9%)** | 3.15 s | 45 / **`181.09 (-51%)`** / `1,003.2 ms` | **`0.055 ms (-74%)`** | 55 (`0`) | 2,303 MB | 0 |
| **Stratum G1GC + COH** | **8.49 s** | 130.11 ms | `116.9 / 100.3 / 141.9` | 104.14 ms (`9.6 TPS`) | **2.63 s (-39%)** | **39** / `211.16` / **`963.3 ms`** | **`0.059 ms`** | **45 (`0`, -69%)** | 2,171 MB | 0 |
| **Stratum GenZGC + COH** | 11.59 s | 144.80 ms | `156.2 / 116.6 / 646.8` | 113.18 ms (`8.8 TPS`) | 2.90 s | 94 / **`0.013`** / **`0.77 ms`** | — | 101 (`0`) | 1,828 MB | **0 (-100%)** |
| **Stratum GenShen + COH** | 9.19 s | 141.44 ms | `136.8 / 98.4 / 367.5` | 106.46 ms (`9.4 TPS`) | 2.98 s | 77 / `0.457` / `8.75 ms` | — | 82 (`0`) | **1,011 MB** | **0** |

#### Tier L5 — Extreme Breaking-Point Torture (`6,400` chunks, `5,706` entities, `1,536` active hoppers, `128` minecarts)

| Configuration | Boot | RT `5s` Avg | RT `10s` (`avg/min/max`) | Sprint `80t` (`ms/t`) | `save-all` | STW GC (`n` / Max / Sum) | G1 `Merge Roots` | Safepoints (`IC`) | Final Heap | Stalls |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.94 s | 210.79 ms | `177.1 / 133.5 / 1393.2` | 210.09 ms (`4.8 TPS`) | 6.52 s | 61 / `339.57` / `2,002.5 ms` | 0.246 ms | 167 (**50**) | 1,269 MB | 0 |
| **Temurin 21 GenZGC** | 11.55 s | 222.29 ms | `176.2 / 143.2 / 2309.6` | 235.38 ms (`4.2 TPS`) | 6.43 s | 120 / `0.023` / `1.20 ms` | — | 200 (**42**) | 2,678 MB | **62** *(13.84 s!)* |
| **Stratum G1GC (JEP 522)** | **8.63 s** | **209.28 ms** | `177.4 / 200.6 / 1388.5` | **205.44 ms (`4.9 TPS`)** | 4.25 s | 50 / **`248.50 (-27%)`** / `1,666.0 ms` | **`0.058 ms (-76%)`** | 59 (`0`) | 1,974 MB | 0 |
| **Stratum G1GC + COH** | 8.85 s | 210.59 ms | `176.9 / 199.1 / 1311.5` | 206.22 ms (`4.8 TPS`) | **3.94 s (-40%)** | **45** / `268.18` / **`1,580.4 ms`** | **`0.067 ms`** | **47 (`0`, -72%)** | 1,442 MB | 0 |
| **Stratum GenZGC + COH** | 11.83 s | 222.12 ms | `175.6 / 170.5 / 1939.0` | 218.97 ms (`4.6 TPS`, **-7.0%**) | 4.53 s | 107 / **`0.025`** / **`0.95 ms`** | — | 114 (`0`) | **1,430 MB (-47%)** | **9 (-85.5%)** *(5.50 s)* |
| **Stratum GenShen + COH** | 9.31 s | 220.79 ms | `176.6 / 208.1 / 2023.0` | 213.74 ms (`4.7 TPS`) | 4.47 s | 93 / **`0.541`** / **`11.88 ms (-99.4%)`** | — | 98 (`0`) | 1,815 MB | **0 (-100%)** |

### 2.3 Cross-Tier MSPT & Effective / Max Sustainable TPS Summary (`L1`–`L5`)

Instantaneous Effective TPS is computed directly from measured MSPT (`min(20.0, 1000 / MSPT)`), avoiding the slow 60 s decay lag of Paper's `/tps` `1m` exponential moving average:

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

### 2.4 Key Scaling Insights & GC Selection Guide

> - **JEP 522 `Merge Heap Roots` Scales Flatly Across 6.25× Chunks & 7.4× Entities:** Temurin G1 swells `+116%` (`0.114 → 0.246 ms`), while Stratum G1 (JEP 522) stays flat at **`0.039–0.058 ms`** (**`2.9×`–`5.6×` faster**, `-66%` to `-82%`).
> - **G1 Worst-Case Freeze Cut by 51–68% (`L1`–`L4`):** Temurin G1 hit `250 ms` (`L2`), **`459 ms` (`L3`)**, and `368 ms` (`L4`) freezes; Stratum G1 cut them to `121 ms`, **`148 ms` (-68%)**, and `181 ms` (-51%) while cutting `L1`–`L3` total GC pause time by `-51%` to `-58%`.
> - **ZGC Allocation Stalls Exposed at `L4`/`L5` — Zero Stalls on GenShen+COH:** Temurin GenZGC stalled `2×` on `L4` (`288 ms`, `166 ms` on `Server thread`) and **`62×` on `L5` (`13.84 s` total, `2.06 s` max)**. Stratum GenZGC+COH eliminated `100%` of `L4` stalls, cut `L5` stalls by **`-85.5%` (`62 → 9`)** and live heap by **`-46.6%` (`2,678 → 1,430 MB`)**, and **Stratum GenShen+COH hit `0` stalls / `0` Degenerated GCs / `0` Full GCs across all 5 tiers** (`<= 0.82 ms` max STW).
> - **`save-all flush` Speedup Widens to -40% on Large Worlds:** Staged `libdeflate` + `zlib-ng` cuts `L5` 6,400-chunk flushes from `6.52 s` down to **`3.94 s` (`-39.6%`, saving `2.58 s` per autosave)**.
> - **Zero `VM_ICBufferFull` Safepoints Across All 20 Stratum Runs:** Temurin suffered `39–57` `ICBufferFull` STW safepoints in every run (`111–200` total) and evicted `~22.5 MB` of CodeCache on `L4`–`L5`; Stratum had **`0` `ICBufferFull`** (`22–47` total safepoints on `G1+COH`, `-69%` to `-81%`) and zero CodeCache thrashing.
> - **Recommended GC per Workload:**
>   - **Best Overall Throughput, Fastest Saves & Fewest Safepoints (`L1`–`L5`):** `-XX:+UseG1GC -XX:+UseCompactObjectHeaders`
>   - **Sub-Millisecond Latency & Zero Stalls Under Extreme Overload (`L3`–`L5`, `8G` Heap):** `-XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:+UseCompactObjectHeaders`
>   - **Microsecond (`11–25 µs`) Pauses (`L1`–`L4` or `12G+` Heap):** `-XX:+UseZGC -XX:+UseCompactObjectHeaders`

---

## 3. 8-Thread Full-Core Saturation Stress Benchmarks (`HighLoadStressBench`, GCP Zen 4)

Measured with `HighLoadStressBench --threads=8` (`4G` heap, 8 vCPUs saturated) comparing **Temurin `21.0.13.1` G1GC** vs **Stratum `v1.0.0` (`--lto --pgo`) G1GC & G1GC+COH**:

| 8-Thread Stress Workload (`4G` Heap, GCP Zen 4) | Temurin `21.0.13.1` G1 | **Stratum `v1.0.0` G1** | **Stratum `v1.0.0` G1 + COH** | Improvement |
| :--- | ---: | ---: | ---: | ---: |
| **[1] 8T Anvil Chunk 32KB RoundTrip** (`zlib-ng` + `libdeflate`) | 47.8 MB/s | 319.3 MB/s | **325.7 MB/s** | **6.81× faster** |
| **[2] 8T Netty `AES/CFB8` 4KB Encrypt / Decrypt** (8-way AES-NI) | 322.0 / 332.3 MB/s | **502.8 / 2,467.9 MB/s** | **503.2 / 2,444.1 MB/s** | **1.56× Enc / 7.43× Dec** |
| **[3] 8T NBT `writeUTF+readUTF`** | 28.78 M pairs/s | 49.01 M pairs/s | **51.52 M pairs/s** | **1.79× faster** |
| **[4] 8T MC Tick Sim** (`Poly+RAM+atan2`) | 190.28 Mops/s (`64 B/op`) | **296.20 Mops/s (`24 B/op`)** | 291.75 Mops/s (`24 B/op`) | **1.56× faster, -62.5% alloc** |
| **[5] 8T `RecursiveLock(d=8)+idHash`** | 33.10 Mops/s | 25.61 Mops/s | **61.98 Mops/s** | **1.87× faster (COH)** |
| **[6] 8T `DirectByteBuffer` Churn** | 195.8 K allocs/s | 498.4 K allocs/s | **537.3 K allocs/s** | **2.74× faster** |
| **[7] Timer Jitter (`20TPS` / `144Hz` / `240Hz` under CPU load)** | +0.10 / +0.08 / +0.07 ms | **+0.03 / +0.03 / +0.02 ms** | **+0.03 / +0.03 / +0.02 ms** | **3.0× – 3.5× tighter** |

---

## 4. G1GC Architecture Benchmarks (`v1.0.0` JEP 522 + JEP 475 + Shared Old `G1CardSet`, GCP Zen 4)

### 4.1 JEP 522 8-Thread Cross-Region Write-Barrier Throughput (`TierD4CJep522Test --bench`)

`8 threads × 8,000,000 cross-region pointer stores × 5 iterations`, `-Xms2G -Xmx2G -XX:+UseG1GC -XX:G1HeapRegionSize=2m`:

| Cross-Region Write-Barrier Workload (8T Aggregate) | Temurin `21.0.13.1` | **Stratum `v1.0.0` G1** | **Stratum `v1.0.0` G1 + COH** | Improvement vs Temurin |
| :--- | ---: | ---: | ---: | ---: |
| **`FieldStore_CrossRegion`** (plain ref store) | 1,743.6 M/s | **2,758.2 M/s** | **2,748.0 M/s** | **+58.2%** |
| **`ArrayStore_CrossRegion`** (`Object[]` store) | 2,006.0 M/s | **3,360.1 M/s** | **3,341.3 M/s** | **+67.5%** |
| **`VolatileStore_CrossRegion`** (`volatile` ref store) | 1,159.3 M/s | **1,845.3 M/s** | 1,724.5 M/s *(best 1,850.8)* | **+59.2%** |
| **`VarHandleGetAndSet_CrossRegion`** (atomic exchange) | 1,016.4 M/s | **1,696.7 M/s** | **1,698.3 M/s** | **+67.1%** |
| **`ArrayCopy_ObjectToObject_64`** (bulk 64-ref copy) | 15,741.5 M/s | 29,908.1 M/s | **32,648.1 M/s** *(peak 36.1B/s)* | **2.07× faster** |
| **`ArrayCopy_Checkcast_64`** (covariant array copy) | 5,105.4 M/s | **5,545.9 M/s** | 5,032.4 M/s | **+8.6%** |

### 4.2 JEP 475 + JEP 522 Synergy (`Jep475G1BarrierTest -XX:+CITime`)

| Metric (GCP Zen 4) | Temurin `21.0.13.1` | **Stratum `v1.0.0` G1** | **Stratum `v1.0.0` G1 + COH** | Improvement |
| :--- | ---: | ---: | ---: | ---: |
| **C2 Compile Speed (`-XX:+CITime`)** | 36,002 B/s (`0.202 s`) | **61,056 B/s (`0.120 s`)** | 52,369 B/s (`0.139 s`) | **+69.6% faster C2** |
| **C2 Generated `nmethods_code_size`** | 57,184 B | **56,080 B** | **55,720 B** | **Smaller than stock despite inlining (-19% vs pre-JEP 522)** |
| **56-Class C2 Warmup (JIT Δ)** | 60.4 ms (`44 ms`) | **46.3 ms (`22 ms`)** | **46.6 ms (`21 ms`)** | **-23.3% warmup (-52% JIT)** |
| **Single-Thread Ref-Store Throughput** | 762.0 M/s | 928.7 M/s | **936.2 M/s** | **+22.9% faster** |

### 4.3 JDK 25 Old Shared `G1CardSet` & Multi-Region Stress (`TierD4BG1CardSetTest` & `TierD3AG1Test`)

| G1 Stress Workload (GCP Zen 4) | Temurin `21.0.13.1` | **Stratum `v1.0.0` (G1 / G1+COH)** | Improvement |
| :--- | ---: | ---: | ---: |
| **`TierD4BG1CardSetTest` Per-Region RSet RAM** (`-Xmx1G`, 2M regions) | 344.1–346.9 KB *(steady 344 KB)* | **0.3–20.3 KB *(steady 1.6 KB, 0 B free)*** | **-94.3% peak / -99.5% steady RSet RAM** |
| **`TierD4BG1CardSetTest` Wall Time / GC Sum** | 813 ms (`18` GCs, `113.55 ms`) | **706 / 697 ms (`8` GCs, `105.71 ms`)** | **-14.3% wall time** |
| **`TierD3AG1Test` `Merge Heap Roots` Avg** (`-Xmx512m`) | 0.049 ms (`92` GCs) | **0.029 ms (`87` GCs)** | **-40.8% faster** |
| **`TierD3AG1Test` STW Avg / Max / Sum / Pinned Zlib** | 6.56 / 17.05 / 603.35 ms (`34,700`) | **6.12 / 15.25 / 532.81 ms (`68,667`)** | **1.98× pinned zlib, -11.7% GC sum** |

---

## 5. C2 & AVX-512 / AVX2 SIMD Microbenchmarks (`TierD2DC2SimdTest`, GCP Zen 4)

Measured on `v1.0.0` (`--lto --pgo`, unified `libsimdsort.so`) vs Temurin `21.0.13.1`:

| C2 / SIMD Microbenchmark (GCP Zen 4) | Temurin `21.0.13.1` | **Stratum `v1.0.0`** | Improvement |
| :--- | ---: | ---: | ---: |
| **Zen 4 AVX-512 SIMD `Arrays.sort` `int[100k]`** | 5.63 ms | **0.84 ms** | **6.70× faster** |
| **Zen 4 AVX-512 SIMD `Arrays.sort` `long[100k]` / `double[100k]`** | 5.37 / 6.83 ms | **1.29 / 1.34 ms** | **4.16× / 5.10× faster** |
| **AVX2 `String.indexOf` LL / UL / UU** (len ~4.4 KB) | 420.0 / 830.1 / 826.1 ns | **135.3 / 266.2 / 277.7 ns** | **2.97× – 3.12× faster** |
| **`arrays_hashcode` 8–31 SIMD (`byte[8]` / `[16]` / `[24]` / `[31]`)** | 4.52 / 7.79 / 11.70 / 15.13 ns | **3.06 / 3.24 / 5.00 / 7.04 ns** | **1.48× – 2.40× faster** |
| **C2 `MergeStores` Big-Endian `putLongBE` / `putIntBE`** | 3.34 GB/s *(putLongBE)* | **4.67 / 3.57 GB/s** | **+39.8% faster BE writes** |

---

## 6. Native Windows 11 x64 `v1.0.0` Verification & Benchmarks (Ryzen 7 5700X)

Built natively with MSVC 19.44 (`images/jdk/bin/simdsort.dll` `266 KB`, per-TU `-arch:AVX2` / `-arch:AVX512` with `0` EVEX instructions in `avx2-x86_64-qsort.obj` and `0` memory-destination `vpcompress` in `avx512-x86_64-qsort.obj`) and verified across all **23/23** native Windows 11 test suites:

| Windows 11 x64 Native `v1.0.0` Workload | Baseline (`UseSIMDForArraySort=false`) | **Stratum `v1.0.0` (Windows x64)** | Improvement / Status |
| :--- | ---: | ---: | ---: |
| **`Arrays.sort(int[100k])`** (`simdsort.dll` AVX2) | 5.83 ms/sort | **0.88–1.14 ms/sort** | **5.1× – 6.6× faster on Windows** |
| **`Arrays.sort(float[100k])`** (`FloatDoubleOrder` 24/24) | 5.32 ms/sort | **1.11 ms/sort** | **4.79× faster on Windows** |
| **`Arrays.parallelSort(int[500k])`** (Win64 `avx2_partition`) | 3.72 ms/sort | **1.63 ms/sort** | **2.28× faster parallel sort** |
| **8T JEP 522 Cross-Region `FieldStore` / `ArrayStore` / `ArrayCopy_64`** | — | **3,805 / 4,307 / 22,842 M/s** | **23/23 suites + `VerifyBefore/AfterGC` PASS** |
| **`Jep475G1BarrierTest` Ref-Store / `TierD4BG1CardSetTest`** | — | **1,092–1,140 M/s / 770–879 ms** | **Full Win64 G1 + COH parity** |
| **16T Lock-Free `FILE_FLAG_OVERLAPPED` `ZipFile`** | — | **6.06 GB/s STORED / 3.89 GB/s DEFLATED** | **Zero contention across 16 threads** |
| **64-bit Windows CDS Archived Heap (`JDK-8338011`)** | Disabled in stock JDK 21 | **Enabled (`classes.jsa` `15 MB`)** | **All 6 GC/COH CDS modes PASS** |

---

## 7. Reproducing `v1.0.0` Benchmarks

```bash
# 1. Isolated Google Cloud 5-Tier PaperMC 1.21.4 Scaling Benchmark (L1–L5 × 6 GC configs, auto-deletes VM)
bash scripts/gcp-paper-scaling-bench.sh \
  --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a \
  --machine-type c3d-standard-8 --spot

# 2. Local 8T/16T High-Load Stress Benchmark
javac benchmarks/HighLoadStressBench.java
java -Xms4G -Xmx4G -XX:+UseG1GC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
  -cp benchmarks HighLoadStressBench

# 3. Single-Thread Microbenchmarks
javac benchmarks/StratumBench.java
java -Xms2G -Xmx2G -XX:+UseZGC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
  -cp benchmarks StratumBench
```
