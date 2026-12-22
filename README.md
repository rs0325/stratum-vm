# Stratum VM 25

**English** | [日本語 (README.ja.md)](README.ja.md)

**Stratum VM 25** is a Minecraft-specialized fork of **OpenJDK 25 LTS (`jdk-25.0.6`, branch `stratum-25`)** engineered for both **Minecraft clients / modpacks** (Vanilla, Fabric, NeoForge) and **dedicated servers** (Paper, Purpur, Folia, Fabric) on **Windows x64** and **Linux x64**, while preserving 100% Java 25 specification compatibility.

Instead of relying on brittle 30-flag JVM startup scripts, Stratum VM 25 combines OpenJDK 25's native platform improvements (JEP 514/515 AOTCache, JEP 519 Compact Object Headers, JEP 521 Generational Shenandoah, Generational ZGC) with Stratum's HotSpot C2 JIT, OpenJDK 26 JEP 522 G1 dual card table backport, locking, OS timer/scheduler, SIMD compression, AES-NI cryptography, NBT serialization, and NIO DirectByteBuffer optimizations behind a single ergonomic flag: **`-XX:StratumProfile=client`** or **`-XX:StratumProfile=server`**.

> **Branch & Release Policy:** This `stratum-25` branch tracks **OpenJDK 25.0.6 LTS** in parallel alongside the default `stratum-21` branch (OpenJDK 21 LTS). Tagged releases on this branch will follow SemVer **`v25.x.y`** (currently pre-release development on integration commit `e61da13906`; no public `v25.x.y` release has been published yet).
>
> Full Stratum VM 25 benchmark & verification report: **[docs/BENCHMARKS.md](docs/BENCHMARKS.md)** · [日本語版 (docs/BENCHMARKS.ja.md)](docs/BENCHMARKS.ja.md)
> Upstream OpenJDK README & licensing: **[README.openjdk.md](README.openjdk.md)** · **[LICENSE](LICENSE)**

---

## Stratum VM 25 Benchmark Highlights

Measured on **Stratum VM 25** (`stratum-25` commit `e61da13906`, GCC `--lto --pgo` / `--lto`) vs **Eclipse Temurin `25.0.5.1+2-LTS`** on isolated **Google Cloud `c3d-standard-8` Spot** instances (AMD EPYC 9B14 Genoa Zen 4, 8 vCPUs, 31 GiB RAM, Ubuntu 24.04.5 LTS, Linux `7.0.0-1021-gcp`):

| Workload (`stratum-25`, GCP Zen 4) | Temurin `25.0.5.1+2-LTS` | **Stratum VM 25** | Improvement |
| :--- | ---: | ---: | ---: |
| **Paper 1.21.4 L1 Standard Heavy** (`1,024` ch, `8G`) | Sprint `6.72 ms` (`148 TPS`) / Max GC `80.71 ms` | **Sprint `4.42 ms` (`226 TPS`, `G1+COH`) / Max GC `30.85 ms`** | **-34.2% Sprint MSPT, -61.8% Max GC, -45.5% GC Sum** |
| **Paper 1.21.4 L2 Busy SMP** (`2,304` ch, `256` hoppers) | Sprint `18.31 ms` (`54 TPS`) / Save `2.76 s` | **Sprint `13.33 ms` (`75 TPS`, `G1`) / Save `1.83 s`** | **-27.2% Sprint MSPT, -33.7% Save, -47.0% GC Sum (`G1+COH`)** |
| **Paper 1.21.4 L3 Peak SMP** (`4,096` ch, `512` hoppers) | Sprint `33.80 ms` / Save `4.14 s` / GC Sum `984.29 ms` | **Sprint `30.64 ms` (`G1+COH`) / Save `2.67 s` / GC Sum `579.53 ms` (`G1`)** | **-9.3% Sprint MSPT, -35.5% Save, -41.1% GC Sum** |
| **Paper 1.21.4 L5 Extreme** (`6,400` ch, `1,536` hoppers) | Save `6.22 s` / ZGC Stalls `91` (`14.42 s`) / Heap `2,966 MB` | **Save `4.01 s` (`G1`) / ZGC Stalls `7` (`GenZGC+COH`) / `0` (`GenShen+COH`)** | **-35.5% Save, -92.3% ZGC Stalls (-45.1% Heap), -100% GenShen Stalls** |
| **Paper 1.21.4 G1 `Merge Heap Roots` (`L1` → `L5`)** | `0.070` → `0.302 ms` | **`0.038` → `0.051 ms`** (`G1+COH`, JEP 522) | **-45.7% to -83.1% (up to 5.92× faster)** |
| **Paper 1.21.4 JEP 514/515 `AOTCache` Boot (`L1`, `8G`)** | Train `8.50 s` (`G1`) / `8.24 s` (`G1+COH`) | **Cached `5.94 s` (`G1`) / `5.91 s` (`G1+COH`)** | **-30.1% (`G1`) / -28.3% (`G1+COH`) cold boot** |
| **8T Anvil 32KB Chunk Round-Trip** (`HighLoadStressBench` G1) | `47.8 MB/s` | **`324.1 MB/s` (`std`) / `320.1 MB/s` (`--lto`)** | **6.78× faster** |
| **8T Netty `AES/CFB8` 4KB Encrypt / Decrypt** (`G1` / `ZGC`) | `315.3 / 322.2` (`G1`) · `237.2 / 321.9 MB/s` (`ZGC`) | **`493.6 / 2,442.2` (`G1 --lto`) · `487.1 / 2,466.0 MB/s` (`ZGC --lto --pgo`)** | **1.57×–2.05× Enc / 7.58×–7.66× Dec** |
| **8T MC Tick Sim (`Poly+RAM+atan2`) & `DirectByteBuffer` Churn** | `180.74 Mops/s` (`64 B/op`) / `210.3 K/s` (`G1`) | **`294.59 Mops/s` (`24 B/op`) / `520.7 K/s` (`G1 --lto`)** | **1.63× Tick (-62.5% alloc) / 2.48× DBB** |
| **1T `StratumBench` `libzip` Deflate/Inflate & NBT `readUTF`** | `68.7 / 622.4 MB/s` · `17.09 M/s` | **`166.5 / 1,340.3 MB/s` · `45.41 M/s` (`std`)** | **2.42× Deflate / 2.15× Inflate / 2.66× NBT** |
| **8T Timer Jitter Under Load (`20TPS` / `144Hz` / `240Hz`)** | `+0.10 / +0.08 / +0.07 ms` (`G1`) | **`+0.04 / +0.03 / +0.02 ms`** | **2.5× – 3.5× tighter jitter** |

See **[docs/BENCHMARKS.md](docs/BENCHMARKS.md)** for full `L1`–`L5` scaling tables, Standard vs `--lto` vs `--lto --pgo` A/B results, honest trade-off notes, GitHub Actions CI verification (Linux x64 & Windows x64), and reproduction commands.

---

## Quickstart & Recommended Launch Flags

Verify your Stratum VM 25 installation and inspect the active ergonomic profile with Unified Logging (`-Xlog:stratum`):

```bash
java -Xms4G -Xmx4G -XX:StratumProfile=server -Xlog:stratum -version
```

```text
[0.003s][info][stratum] Stratum VM profile 'server' active: GC=G1GC MaxHeap=4096M CodeCache=512M CompactHeaders=off SystemMemoryBarrier=on
```

> **User flags always win:** Every ergonomic setting applied by `-XX:StratumProfile` uses `FLAG_SET_ERGO_IF_DEFAULT` (or checks whether a `-D` property is unset). Any explicit `-XX:` or `-D` option you supply on the command line always takes precedence.

### Minecraft Server (Paper / Purpur / Folia / Fabric)

- **G1GC (4–12 GB heap, best overall throughput, fastest saves, JEP 522 dual card tables):**
  ```bash
  java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Generational ZGC (8+ GB heap, microsecond GC pauses — generational mode is the only ZGC mode in JDK 25):**
  ```bash
  java -Xms12G -Xmx12G -XX:+UseZGC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Generational Shenandoah (4–12 GB heap, JEP 521 product flag — sub-millisecond pauses & zero allocation stalls under extreme overload):**
  ```bash
  java -Xms8G -Xmx8G -XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Optional Compact Object Headers (JEP 519 product flag, combinable with G1, GenZGC, or GenShenandoah):**
  ```bash
  # Append to any launch command above (no -XX:+UnlockExperimentalVMOptions needed):
  -XX:+UseCompactObjectHeaders
  ```
*(Tip: If cold server startup speed matters more than steady-state page-fault elimination, add `-XX:-AlwaysPreTouch`.)*

### Minecraft Client (Vanilla / Fabric / NeoForge / Modpacks)

- **G1GC (4–8 GB RAM, recommended default):**
  ```bash
  java -Xms4G -Xmx4G -XX:+UseG1GC -XX:StratumProfile=client ...
  ```
- **Generational ZGC (8+ GB RAM, ultra-smooth frame pacing on heavy modpacks):**
  ```bash
  java -Xms6G -Xmx8G -XX:+UseZGC -XX:StratumProfile=client ...
  ```

### JDK 21 → JDK 25 Migration Notes

When migrating launch scripts from Stratum VM 21 (or OpenJDK 21) to Stratum VM 25:
- **`-XX:+ZGenerational` is obsolete in JDK 25:** Generational ZGC is now the sole ZGC implementation in OpenJDK 25. Remove `-XX:+ZGenerational` from your startup scripts and pass `-XX:+UseZGC` directly.
- **`-XX:+UseCompactObjectHeaders` (JEP 519) & `-XX:ShenandoahGCMode=generational` (JEP 521) are standard product flags:** Neither requires `-XX:+UnlockExperimentalVMOptions`.
- **`-XX:G1UpdateBufferSize` & `-XX:+DeferInitialCardMark` are obsolete (JEP 522):** With the OpenJDK 26 JEP 522 dual card table backport, legacy dirty-card queue flags print an obsolescence warning and are safely ignored rather than aborting JVM startup.

---

## JEP 514/515 `AOTCache` Quick Guide

OpenJDK 25 introduces **JEP 514 (Ahead-of-Time Command-Line Ergonomics)** and **JEP 515 (Ahead-of-Time Method Profiling)**, enabling one-step AOT cache training to accelerate Minecraft server cold startups:

1. **Step 1 — One-step training run (`-XX:AOTCacheOutput=...`):**
   Launch your server with `-XX:AOTCacheOutput=paper.aot`, wait for `Done (...)!`, and cleanly issue `stop`:
   ```bash
   java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server \
     -XX:AOTCacheOutput=paper.aot -jar paper.jar --nogui
   ```
2. **Step 2 — Production run (`-XX:AOTCache=...`):**
   Reuse the generated `paper.aot` cache with matching JVM flags:
   ```bash
   java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server \
     -XX:AOTCache=paper.aot -jar paper.jar --nogui
   ```

> **Important Requirements & Verified Scope:**
> - **JAR classpath required:** JEP 514/515 AOTCache requires JAR-based classpaths (`-jar paper.jar` or `-cp app.jar`); non-empty unpacked class directories on `-cp` are rejected by HotSpot AOTCache.
> - **Matching flags:** Keep GC and `-XX:+UseCompactObjectHeaders` consistent between the training run and production run (generate separate `.aot` files for standard vs COH).
> - **Verified scope:** Tested in GitHub Actions CI (`StratumProfile=server`, Linux x64 & Windows x64, standard & COH) and measured on GCP Zen 4 PaperMC 1.21.4 (`8G` heap, `L1` world):
>   - `Stratum G1`: **`8.50 s` → `5.94 s` (`-30.1%`)**
>   - `Stratum G1 + COH`: **`8.24 s` → `5.91 s` (`-28.3%`)**
>   - Other GC/flag combinations (such as GenZGC or GenShenandoah with AOTCache) have not been benchmarked here and are not claimed as verified.

---

## Key Optimizations (Waves 0–3 on OpenJDK 25.0.6 LTS)

Stratum VM 25 builds on OpenJDK 25.0.6 LTS — which already includes upstream **JEP 514/515 (`AOTCache`)**, **JEP 519 (`UseCompactObjectHeaders`)**, **JEP 521 (Generational Shenandoah)**, **JEP 475 (G1 Late Barrier Expansion)**, **JEP 423 (G1 Region Pinning)**, **ICStubs removal**, **`MergeStores` including Big-Endian `ReverseBytes`**, and **`JDK-8360271`** — and adds Stratum's Minecraft-focused Waves 0–3 optimizations:

### 1. Ergonomics, OS Layer & Locking (Wave 0–1)
- **`-XX:StratumProfile=client|server` & `-Xlog:stratum`:** Unified ergonomic profiles for G1, GenZGC, GenShenandoah, TLAB, CodeCache, C2 JIT, Symbol/String tables, OS timers, and NIO/MethodHandle properties (`FLAG_SET_ERGO_IF_DEFAULT` — explicit user flags always win).
- **Windows Native `WaitOnAddress` `WaitBarrier`:** Replaces legacy striped kernel semaphores with zero-handle `WaitOnAddress` / `WakeByAddressAll` for lower safepoint tail latency.
- **Hybrid P-Core / E-Core Detection:** Detects performance-core counts via `GetSystemCpuSetInformation` (Windows) and `/sys/devices/cpu_core/cpus` (Linux 5.18+) to size `ParallelGCThreads` (and Shenandoah `ConcGCThreads`) to P-cores under `StratumProfile`, plus `-XX:+DisableWindowsEcoQoS` and ergonomic `UseAllWindowsProcessorGroups` on Windows 11+.
- **`ObjectMonitor::TrySpin` SMT Backoff & `UseSystemMemoryBarrier=true`:** Throttles `SpinPause()` in `TrySpin` to reduce SMT sibling contention, and enables OS-assisted asymmetric safepoint barriers (`membarrier` on Linux, `FlushProcessWriteBuffers` on Windows) by default to eliminate `lock addl` fencing on JNI transitions.

### 2. Compression, Cryptography, NBT, NIO & Math (Wave 1–2)
- **`libzip` SIMD Engine (`zlib-ng 2.3.3` + `libdeflate v1.27`), Lock-Free `ZipFile` & 8 KB Streams:** Always built with `--with-zlib=bundled`; combines lazy `zlib-ng` initialization, pooled per-level `libdeflate` compressors, staged `<= 256 KB` `libdeflate` streaming compression, and 8 KB default stream buffers (`DeflaterOutputStream`/`GZIPOutputStream`/`ZipOutputStream`). Implements cross-platform lock-free `ZipFile` (`pread64` on Linux, `FILE_FLAG_OVERLAPPED` + `FlsAlloc` on Windows).
- **Cross-Platform `libsimdsort` (Linux x64 & Windows x64):** Unified under `src/java.base/share/native/libsimdsort/` to ship both `libsimdsort.so` (Linux) and `simdsort.dll` (Windows, per-TU `-arch:AVX2`/`-arch:AVX512`), enabled on AMD Zen 3/4/5 with register-to-register AVX-512 compress ops and verified zero EVEX leakage into AVX2 object files.
- **Intel VEX-256 `VPCLMULQDQ` CRC32 / CRC32C:** Dedicated 8×YMM VEX-256 `VPCLMULQDQ` path for AVX2-only CPUs (such as Intel 12th–15th Gen / Core Ultra) verified under `-XX:UseAVX=2`.
- **x86_64 AES-NI 8-Way Pipelined `AES/CFB8/NoPadding` C2 Intrinsic:** Accelerates Minecraft online-mode Netty packet encryption (**1.46×–2.05×**) and decryption (**7.58×–14.17×**), verified bit-exact against `-XX:-UseAESIntrinsics`.
- **DirectByteBuffer Overhaul:** `@Contended` striped `RESERVED_MEMORY`/`COUNT` counters, lazy zero-page `calloc` (`Unsafe.allocateMemoryZeroed`) for `>= 128 KB` buffers, and `-XX:+DisableExplicitGC`-safe reclamation fallback preventing spurious `OutOfMemoryError: Direct buffer memory`.
- **`UTF_8` Direct SWAR, NBT `DataIO` & Estrin `Math`:** 8-byte SWAR ASCII fast paths for `DirectByteBuffer`/`StringCharBuffer` in `UTF_8.java`; direct `ByteArray` primitive and Modified UTF-8 fast paths in `DataInputStream`/`DataOutputStream` (**2.66×** 1T `readUTF`); and C2-inlinable (`< 325`-byte) Estrin minimax `Math.atan2`/`atan`/`asin`/`acos`.

### 3. C2 JIT & OpenJDK 26 JEP 522 G1 Backport (Wave 2–3)
- **C2 3–4 Way Polymorphic Inlining (`TypeProfileWidth=4`), Polymorphic Subtype Check & SuperWord AVX2 Variable Shifts:** Raises `TypeProfileWidth` default `2` → `4` with `ciMethod*` deduplication, adds `-XX:+UsePolymorphicSubtypeCheck` (profiled klass guard cascade without deopt loops), and auto-vectorizes AVX2 variable shifts (`vpsllvd`/`vpsrlvd`/`vpsravd`) for chunk `PalettedContainer` bit packing.
- **x86_64 2× Unrolled Megamorphic Itable Scan & 16 MB Non-Temporal `arraycopy`:** Unrolls `L_scan_holder` with safe null-sentinel checks and tunes bulk `arraycopy` non-temporal threshold to `16 MB` to preserve L3-resident copy bandwidth, alongside AVX2+ `-XX:+OptimizeFill` default enablement.
- **C2 `PostLoopEscapeAnalysis` (`-XX:+PostLoopEscapeAnalysis`, default ON):** Bounded conditional 2nd Escape Analysis pass after `optimize_loops()` and `PhaseCCP` to scalar-replace post-unroll/post-unswitch/post-CCP allocations.
- **OpenJDK 26 JEP 522 Backport + 6 CardSet / G1 Fixes:** Backports dual card tables (`_card_table` + `_refinement_table`) and the lock-free post-write barrier to G1GC along with 6 G1/CardSet stability & memory fixes — eliminating mutator card-refinement stalls, cutting PaperMC G1 `Merge Heap Roots` by **-45.7% to -83.1%**, and reducing G1 STW total pause time by **-31.8% to -47.0%** across `L1`–`L5`.

---

## Flag Reference (JDK 25)

### Stratum VM 25 New, Modified & Key Product Flags

Verified directly against HotSpot `globals.hpp`, `c2_globals.hpp`, `globals_windows.hpp`, `shenandoah_globals.hpp`, `vm_version_x86.cpp`, and `arguments.cpp`:

| Flag | Stratum 25 Default | Upstream JDK 25 Default | Platform | Description |
| :--- | :--- | :--- | :--- | :--- |
| `-XX:StratumProfile=<mode>` | `"off"` *(product)* | *(new)* | All | Workload profile: `"off"`, `"client"`, or `"server"`. |
| `-Xlog:stratum` | *(off)* | *(new tag)* | All | Logs active Stratum profile summary at startup. |
| `-XX:+PostLoopEscapeAnalysis` | `true` *(product)* | *(new)* | All (C2) | Bounded conditional 2nd EA pass after `optimize_loops()` and `PhaseCCP`. |
| `-XX:+UsePolymorphicSubtypeCheck` | `true` *(product)* | *(new)* | All (C2) | Emits 2–3 way profiled klass guard cascade for polymorphic `instanceof`/`checkcast`. |
| `-XX:TypeProfileWidth` | `4` *(product)* | `2` | All | Receiver types profiled per call/cast site (3–4 way polymorphic inlining). |
| `-XX:+UseSystemMemoryBarrier` | `true` *(product)* | `false` | Linux / Win | OS-assisted asymmetric safepoint barriers when supported. |
| `-XX:+DisableWindowsEcoQoS` | `true` *(product)* | *(new)* | Windows | Opts JVM out of Windows 11 EcoQoS E-core throttling. |
| `-XX:+OptimizeFill` | `true` *(AVX2+)* | `false` *(pre-AVX512)* | x86_64 (C2) | Enables AVX2 `Arrays.fill` intrinsics without requiring AVX-512. |
| `-XX:+UseAllWindowsProcessorGroups` | `true` *(ergo Win11+)* | `false` | Windows | Enables scheduling across >64 logical CPUs on supported Windows versions. |
| `-XX:+UseCompactObjectHeaders` | `false` *(product, JEP 519)* | `false` *(product)* | All (64-bit) | 64-bit object headers (automatically enables `UseObjectMonitorTable`). |
| `-XX:ShenandoahGCMode=generational` | `"satb"` *(product, JEP 521)* | `"satb"` *(product)* | All | Enables Generational Shenandoah with `-XX:+UseShenandoahGC`. |
| `-XX:AOTCacheOutput=<file>` / `-XX:AOTCache=<file>` | *(none, JEP 514/515)* | *(none, product)* | All | One-step AOT cache training and production reuse (JAR classpath required). |
| `-XX:+ReduceAllocationMerges` / `-XX:+MergeStores` | `true` *(diagnostic)* | `true` *(diagnostic)* | All (C2) | Upstream JDK 25 defaults ON (includes BE `MergeStores` in JDK 25.0.6). |
| `-XX:GuaranteedSafepointInterval` / `-XX:LockingMode` | `0` / `2` (`LM_LIGHTWEIGHT`) | `0` / `2` | All | Upstream JDK 25 defaults (`LockingMode` deprecated in 24 / obsolete in 26). |
| `-XX:G1UpdateBufferSize` / `-XX:+DeferInitialCardMark` | *(obsolete in 25, JEP 522)* | *(active in 25)* | All (G1) | Accepted with deprecation/obsolescence warning and ignored under JEP 522. |
| `-XX:+ZGenerational` | *(obsolete in 24/25)* | *(obsolete in 24/25)* | All (ZGC) | Obsolete upstream; pass `-XX:+UseZGC` directly instead. |

### `-XX:StratumProfile` Ergonomic Matrix

Applied in [stratumProfile.cpp](src/hotspot/share/runtime/stratumProfile.cpp) **only when still at default**:

| Category | Flag / Property | `client` | `server` | Notes |
| :--- | :--- | :--- | :--- | :--- |
| **GC** | `ExplicitGCInvokesConcurrent` | `true` | `true` | Prevents STW Full GC from explicit `System.gc()` calls. |
| **GC** | `AlwaysPreTouch` | `true` *(if `-Xms==-Xmx >= 2G`)* | `true` | Faults heap pages upfront (override with `-XX:-AlwaysPreTouch`). |
| **G1GC** | `MaxGCPauseMillis` / `G1ReservePercent` | `35` / `15` | `50` / `20` | Frame pacing vs 20 TPS tick budget + chunk headroom. |
| **G1GC** | `G1NewSizePercent` / `Max` / `IHOP` | `25` / `50` / `30` | `30` / `50` / `25` | Keeps Young steady; early concurrent marking (`G1AdaptiveIHOPNumInitialSamples=1`). |
| **G1GC** | `G1HeapRegionSize` | `4M` (`≥2G`), `8M` (`≥6G`), `16M` (`≥16G`) | Same | Prevents humongous chunk/Netty allocations. |
| **G1GC** | `MaxTenuringThreshold` / `SurvivorRatio` | `2` / `32` | `1` / `32` | Reduces survivor copy ping-pong (`TargetSurvivorRatio=90`). |
| **G1GC** | `G1MixedGCLiveThresholdPercent` / `CountTarget` | `90` / `4` | `90` / `4` | Plus `G1RSetUpdatingPauseTimePercent=5` (mutator refinement eliminated by JEP 522). |
| **GenZGC** | `ZAllocationSpikeTolerance` / `SoftMaxHeapSize` | `3.0` / `90%` | `3.0` / `90%` | Plus `ZUncommit=false` (`server`) or `ZUncommitDelay=1800` (`client`). |
| **GenShen** | `ShenandoahUncommit` / `Pacing` / `Spike` / `MinYoung` | `Delay=1800s` / `MaxDelay=2` / `10` / `30%` | `Uncommit=off` / `Pacing=off` / `10` / `30%` | Plus hybrid P-core `ConcGCThreads` & `CompactHeaders=on/off` log. |
| **TLAB** | `TLABWasteTargetPercent` / `RefillWasteFraction` / `Inc` | `2` / `24` / `16` | `2` / `24` / `16` | Keeps 16–64 KB chunk/lighting arrays in TLAB. |
| **CodeCache** | `ReservedCodeCacheSize` / `NonNMethod` | `512M` / `16M` | `512M` / `16M` | Plus `SweeperThreshold=25.0`, `IncreaseFirstTierCompileThresholdAt=75`, `DontCompileHugeMethods=false`. |
| **C2 JIT** | `InlineSmallCode` / `MaxInlineLevel` / `FreqInlineSize` | `4000` / `20` / `450` | `4000` / `20` / `450` | Pierces Mixin/Codec wrappers (`LoopUnrollLimit=100`). |
| **C2 JIT** | `LoopStripMiningIter` / `ShortLoop` / `AutoBoxCacheMax` | `4096` / `256` / `2048` | `4096` / `256` / `4096` | Aligned to `16×16×16` chunk sections & `16×16` columns (`EliminateAllocationArraySizeLimit=128`). |
| **Compiler** | `CICompilerCount` | `clamp(cpus/3, 4, 6)` *(if `≥8` CPUs)* | *(default)* | Prevents JIT bursts from starving client render thread. |
| **Runtime** | `SymbolTableSize` / `StringTableSize` | `131072` / `131072` | `131072` / `262144` | Sized for modded/plugin class graphs & NBT keys. |
| **OS & Props** | `ForceTimeHighResolution` (Win) / `TimerSlack` (Lin) | `true` / `1000` ns | `true` / `1000` ns | Plus Linux silent `UseTransparentHugePages` (non-ZGC `server`). |
| **OS & Props** | `jdk.nio.maxCachedBufferSize` / `MH.COMPILE_THRESHOLD` | `262144` / `20` | `262144` / `20` | Bounds off-heap cache & reduces DFU/Codec startup churn. |

---

## Building from Source

Reproducible build scripts live in [scripts/](scripts/) and automated GitHub Actions CI & tag releases (`v25.*`) are defined in [.github/workflows/stratum-release.yml](.github/workflows/stratum-release.yml). Building Stratum VM 25 requires a **Boot JDK 24 or 25** (e.g., Eclipse Temurin 25).

> **Important Build Notes:**
> - **Linux `--with-zlib=bundled`:** Always configure Linux with `--with-zlib=bundled` so `libzip` compiles Stratum's vendored `zlib-ng 2.3.3` + `libdeflate v1.27` rather than system `zlib1g-dev`. Both [scripts/build-linux.sh](scripts/build-linux.sh) and CI enforce this automatically.
> - **PaperMC / Purpur / Folia `--without-version-pre`:** Both build scripts and CI pass `--without-version-pre` by default so `java.version` is GA-style (`25.0.6`) rather than `25.0.6-internal` (which PaperMC rejects by default).

### Windows x64 (Visual Studio 2022 + WSL2 / MSYS2 / Git Bash)

```bash
bash scripts/build-windows.sh
```

Outputs `build/windows-x86_64-server-release/images/jdk/` and `dist/stratum-vm-<version>-windows-x64.zip` (+ `.sha256`).

### Linux x64 (Ubuntu 24.04 / Native Linux or WSL2)

```bash
sudo apt-get update && sudo apt-get install -y \
  autoconf build-essential ccache file zip unzip \
  libasound2-dev libcups2-dev libfontconfig1-dev \
  libx11-dev libxext-dev libxrandr-dev libxrender-dev libxt-dev libxtst-dev

# Pass --boot-jdk /path/to/jdk-25 if JDK 24/25 is not already on PATH/JAVA_HOME
bash scripts/build-linux.sh
```

Outputs `build/linux-x86_64-server-release/images/jdk/` and `dist/stratum-vm-<version>-linux-x64.tar.gz` (+ `.sha256`).

### Optional HotSpot LTO & 2-Stage Minecraft PGO Builds

Both build scripts support opt-in HotSpot Link-Time Optimization (`--lto`) and 2-stage Profile-Guided Optimization (`--pgo`, driven by [scripts/pgo-train.sh](scripts/pgo-train.sh)):

```bash
# Linux x64 with LTO + 2-stage GCC PGO (optionally include a Paper jar)
bash scripts/build-linux.sh --lto --pgo --pgo-paper-jar /path/to/paper-1.21.4.jar

# Windows x64 with MSVC WPO/LTCG or 2-stage MSVC PGO
bash scripts/build-windows.sh --lto
bash scripts/build-windows.sh --pgo
```

### Running the Included Benchmarks (Local & Isolated Google Cloud)

```bash
# Local benchmarks
javac benchmarks/StratumBench.java benchmarks/HighLoadStressBench.java
java -XX:StratumProfile=server -cp benchmarks StratumBench
java -Xms4G -Xmx4G -XX:+UseG1GC -XX:StratumProfile=server -cp benchmarks HighLoadStressBench

# Noise-free isolated Google Cloud benchmarks (ephemeral VM auto-deleted on exit)
bash scripts/gcp-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --suite all --heaps "4G 8G"

# 5-tier progressive-load PaperMC 1.21.4 scaling benchmark + JEP 514/515 AOTCache boot check
bash scripts/gcp-paper-scaling-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --aot-boot

# Standard vs --lto vs --lto --pgo A/B benchmark
bash scripts/gcp-lto-pgo-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --paper-heap 8G
```
