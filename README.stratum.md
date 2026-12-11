# Stratum VM

**Stratum VM** is a performance-focused OpenJDK 21u fork tailored for **Minecraft clients, modpacks, and dedicated servers** (Vanilla, Paper, Purpur, Folia, Fabric, NeoForge), while remaining 100% compatible with standard Java 21 workloads.

Built on upstream OpenJDK 21u (`21.0.14` baseline), Stratum VM combines low-level HotSpot JIT, GC, OS timer/scheduler, cryptography, compression, and serialization improvements with a single ergonomic flag — `-XX:StratumProfile=client` or `-XX:StratumProfile=server` — that replaces fragile 30-flag JVM command lines.

> For upstream OpenJDK build and licensing details, see [README.md](README.md) and [LICENSE](LICENSE).

---

## Table of Contents

- [Quickstart & Recommended Launch Flags](#quickstart--recommended-launch-flags)
- [Architecture Overview](#architecture-overview)
- [Flag Reference](#flag-reference)
  - [New & Changed Default JVM Flags](#new--changed-default-jvm-flags)
  - [`-XX:StratumProfile` Ergonomic Matrix](#xxstratumprofile-ergonomic-matrix)
- [Benchmarks & Verification](#benchmarks--verification)
- [Building from Source](#building-from-source)
- [クイックスタート (日本語)](#クイックスタート-日本語)

---

## Quickstart & Recommended Launch Flags

Verify your Stratum VM installation and inspect the active profile via Unified Logging (`-Xlog:stratum`):

```bash
java -Xms4G -Xmx4G -XX:StratumProfile=server -Xlog:stratum -version
```

Example log output:

```text
[0.012s][info][stratum] Stratum VM profile 'server' active: GC=G1GC MaxHeap=4096M CodeCache=512M SystemMemoryBarrier=on
```

> **User overrides always win:** Every setting applied by `-XX:StratumProfile` uses `FLAG_SET_ERGO_IF_DEFAULT` (or checks whether a `-D` property is unset). Any explicit `-XX:` or `-D` option you pass on the command line takes precedence.

### Minecraft Client (Vanilla / Fabric / NeoForge / Modpacks)

**Standard G1GC (4–8 GB RAM, recommended default for most clients):**

```bash
java -Xms4G -Xmx4G -XX:+UseG1GC -XX:StratumProfile=client ...
```

**Generational ZGC (8+ GB RAM, ultra-low frame-time spikes on heavy modpacks):**

```bash
java -Xms6G -Xmx8G -XX:+UseZGC -XX:StratumProfile=client ...
```

*(Note: `-XX:+ZGenerational` is already enabled by default in Stratum VM whenever `-XX:+UseZGC` is used.)*

### Minecraft Server (Paper / Purpur / Folia / Modded)

**G1GC (balanced throughput & low pause times, 4–12 GB heap):**

```bash
java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
```

**Generational ZGC (sub-millisecond GC pauses, ideal for 8+ GB heaps / high player counts):**

```bash
java -Xms12G -Xmx12G -XX:+UseZGC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
```

---

## Architecture Overview

Stratum VM targets the real bottlenecks observed in modern Minecraft servers and clients:

### 1. Compression Engine (`libzip`: `zlib-ng` 2.3.3 + `libdeflate` v1.27 + GCLocker Avoidance)
- **Vendored SIMD `zlib-ng` 2.3.3** (zlib-compat mode, compiled at `OPTIMIZATION := HIGHEST` in `CoreLibraries.gmk`) replaces stock zlib inside `libzip` with runtime CPU dispatch for SSE2, SSSE3, SSE4.1, SSE4.2, PCLMULQDQ, AVX2, AVX-512, AVX-512 VNNI, and VPCLMULQDQ. Stock zlib is preserved untouched for `libjli` and `libsplashscreen`.
- **One-shot `libdeflate` v1.27 fast path** in `Deflater.c` and `Inflater.c` accelerates whole-buffer packet and Anvil region chunk compression/decompression (fresh/reset stream with `Z_FINISH` and `Z_DEFAULT_STRATEGY`), with transparent fallback to `zlib-ng` for streaming calls or tight output buffers.
- **GCLocker pinning avoidance:** Heap `byte[]` buffers `<= 128 KB` use stack buffers (`<= 8 KB`) or reusable per-instance C scratch buffers via `GetByteArrayRegion` / `SetByteArrayRegion` instead of `GetPrimitiveArrayCritical`, preventing JNI critical sections from stalling G1 GC during heavy chunk I/O and packet compression.

### 2. x86_64 AES-NI 8-Way Pipelined C2 Intrinsic for `AES/CFB8/NoPadding`
- Minecraft online-mode servers encrypt every Netty packet with `AES/CFB8/NoPadding`, which upstream OpenJDK 21 executes in scalar Java per byte.
- Stratum VM adds x86_64 C2 compiler intrinsics (`_cipherFeedback_encryptAESCrypt` / `_cipherFeedback_decryptAESCrypt`) in `stubGenerator_x86_64_aes.cpp` and `CipherFeedback.java`, including an **8-way pipelined AES-NI decrypt path** (enabled automatically when `-XX:+UseAESIntrinsics` and SSE4.1 are available).

### 3. NBT String Serialization (`DataInputStream.readUTF` / `DataOutputStream.writeUTF`)
- Minecraft NBT chunk/entity payloads spend significant CPU reading and writing ASCII/Latin1 identifiers (`minecraft:stone`, `BlockEntities`, `Palette`, etc.) through `DataInputStream.readUTF` and `DataOutputStream.writeUTF`.
- Stratum VM introduces a SIMD/SWAR Latin1 fast path using HotSpot's intrinsified `countPositives` scan and direct Latin1 `String` construction/encoding, eliminating intermediate `char[]` allocation and byte-by-byte decoding loops on ASCII strings while preserving full Modified UTF-8 compatibility.

### 4. Windows Timers, `PlatformParker`, QPC & EcoQoS Overhaul
- **Fixed `ForceTimeHighResolution`:** Moved `timeBeginPeriod(1)` out of `DllMain` (which previously ran before JVM option parsing) into `os::init_2()`, with paired cleanup in `DllMain(DLL_PROCESS_DETACH)`.
- **Fixed `HighResolutionInterval` (`ms % 10` bug):** Converted `HighResolutionInterval` from heap-allocated `CHeapObj` to zero-allocation `StackObj` and enabled 1ms resolution for all short sleeps `<= 100ms` — including multiples of 10ms such as Minecraft's `Thread.sleep(50)` 20 TPS tick loop.
- **Overhauled `PlatformParker`:** Implemented a 3-state atomic user-space `_counter` fast path (`0` = idle, `1` = permit, `-1` = kernel wait) backed by an auto-reset event and lazily created `CREATE_WAITABLE_TIMER_HIGH_RESOLUTION` (0.5ms resolution) waitable timer, eliminating redundant Win32 kernel transitions on uncontended `park`/`unpark` and dramatically tightening `LockSupport.parkNanos` precision.
- **Integer `QueryPerformanceCounter` fast path:** `os::javaTimeNanos()` uses `current_count * 100` directly when `performance_frequency == 10000000` (10 MHz, standard on modern Windows), avoiding floating-point division on every `System.nanoTime()` call.
- **Disabled Windows 11 EcoQoS throttling (`-XX:+DisableWindowsEcoQoS`):** Opts the JVM process out of `PROCESS_POWER_THROTTLING_EXECUTION_SPEED` so backgrounded servers and unfocused clients are not demoted onto E-cores.
- **All Windows Processor Groups:** Ergonomically enables `-XX:+UseAllWindowsProcessorGroups` on Windows 11 and Windows Server 2022+ when unset.

### 5. C2 JIT Compiler Enhancements
- **Reduce Allocation Merges (`-XX:+ReduceAllocationMerges`, default ON):** Backported from JDK 23u (`JDK-8287061`, `JDK-8316991`, plus 16 stability/correctness fixes). Allows C2 Escape Analysis to scalar-replace objects merged through `Phi` nodes (`BlockPos`, `Vec3`, nullable `Optional` returns, `switch` branches), eliminating allocation churn down to `0.00 B/op` on hot block/entity paths.
- **3–4 Way Polymorphic Inlining with `ciMethod*` Deduplication:** Raises `TypeProfileWidth` default from `2` to `4` and extends C2's guarded call generator (`doCall.cpp`, `callGenerator.cpp`) to inline up to 4 receiver types while merging distinct receiver classes that resolve to the same `ciMethod*` (common across Minecraft `Block`, `BlockState`, and `Entity` hierarchies).
- **SuperWord AVX2 Variable Shifts:** Extends C2 SuperWord (`superword.cpp`) to auto-vectorize variable-shift loops (`vpsllvd`/`vpsrlvd`/`vpsravd`) used in chunk bit-storage and palette operations.
- **x86_64 2× Unrolled Megamorphic Itable Scan:** Unrolls the `L_scan_holder` interface table linear scan 2× on x86_64 (`macroAssembler_x86.cpp`), preserving exact null-sentinel safety and `vtableStubs` size budgets.
- **AMD Zen 4/5 AVX-512 Threshold:** Sets `VM_Version::avx3_threshold()` to `0` by default on AMD CPUs supporting EVEX (`is_amd() && supports_evex()`), matching Intel Sapphire Rapids+ behavior.

### 6. GC, Locking, NIO, Math & ClassLoader Improvements
- **JEP 423: Region Pinning for G1 (backported from JDK 23u):** Backports `JDK-8318706` + `JDK-8322484` per-thread `G1RegionPinCache` + `JDK-8323610`/`JDK-8329528`/`JDK-8325857` fixes. JNI critical arrays (`GetPrimitiveArrayCritical` in LWJGL/OpenGL, Netty, large `Deflater` buffers) now pin only their individual G1 region instead of stalling the entire heap with `GCLocker Initiated GC`.
- **G1 Mutator Refinement Relief (`StratumProfile` active):** Raises the mutator card-refinement threshold to a 4× emergency ceiling while eagerly waking background refinement threads (`g1ConcurrentRefine.cpp`), preventing Minecraft tick/render threads from being hijacked by card refinement.
- **Recursive Lightweight Locking (`-XX:LockingMode=2`, default ON):** Backported from JDK 23u (`JDK-8319797`, `JDK-8319799`, `JDK-8315880`, `JDK-8329757`, `JDK-8323724`). Handles recursive `synchronized` locks and `System.identityHashCode` inside locked regions without inflating to heavy `ObjectMonitor`s (3× faster locked `identityHashCode`).
- **DirectByteBuffer Overhaul (`Bits.java`, `DirectByteBuffer`, `unsafe.cpp`):**
  - Replaces contended global `AtomicLong` counters (`RESERVED_MEMORY`, `COUNT`) with `@Contended`-padded striped counters (`Unsafe.getAndAddLong`) safe during early module bootstrap.
  - Uses lazy zero-page OS allocation (`calloc` via `Unsafe.allocateMemoryZeroed`) for direct buffers `>= 128 KB`, skipping eager `UNSAFE.setMemory` page faults (**193× faster** 16 MB allocation on Windows).
  - Prevents spurious `OutOfMemoryError: Direct buffer memory` under `-XX:+DisableExplicitGC` by triggering an internal direct-memory collection fallback only when direct capacity is genuinely exhausted after reference draining.
- **Inlinable Estrin `Math.atan2`:** Replaces the `StrictMath.atan2` delegation in `Math.atan2` with a compact (`< 325`-byte) single-division 12-term Estrin minimax polynomial that C2 automatically inlines at default `FreqInlineSize` (**1.35–1.38× faster** than `StrictMath.atan2`, spec-compliant within 2 ULPs & semi-monotonic, zero FMA fallback cliff).
- **`UseSystemMemoryBarrier=true` by default:** Enables OS-assisted asymmetric safepoint barriers (`membarrier` on Linux, `FlushProcessWriteBuffers` on Windows) when supported by the host OS, removing full fence overhead from JNI/VM transitions.
- **Generational ZGC by default (`ZGenerational=true`):** `-XX:+UseZGC` selects Generational ZGC automatically. Also includes fixes for `ZCollectedHeap::max_tlab_size()` (`HeapWordSize` unit fix) and `zDirector.cpp` dynamic minor GC timing rules.
- **Larger Custom ClassLoader Dictionaries:** `ClassLoaderData::create_dictionary()` uses size `2048` when `StratumProfile` is active to minimize lookup collisions in heavy modpacks and plugin servers.
- **Silent Ergonomic Linux THP:** On Linux `-XX:StratumProfile=server` ergonomically requests `UseTransparentHugePages` for non-ZGC heaps and suppresses failure warnings unless explicitly passed on the command line.

---

## Flag Reference

### New & Changed Default JVM Flags

| Flag | Stratum Default | Upstream JDK 21 Default | Platform | Description |
| :--- | :--- | :--- | :--- | :--- |
| `-XX:StratumProfile=<mode>` | `"off"` | *(new)* | All | Workload optimization profile: `"off"`, `"client"`, or `"server"`. |
| `-Xlog:stratum` | *(off)* | *(new tag)* | All | Logs active Stratum VM profile summary (`GC`, `MaxHeap`, `CodeCache`, `SystemMemoryBarrier`). |
| `-XX:+UseSystemMemoryBarrier` | `true` | `false` | Linux / Windows | Enables OS-assisted asymmetric safepoint barriers when supported by the OS. |
| `-XX:+ZGenerational` | `true` | `false` | All | Uses Generational ZGC when `-XX:+UseZGC` is specified. |
| `-XX:TypeProfileWidth` | `4` | `2` | All | Receiver types recorded per call/cast site (pairs with C2 3–4 way polymorphic inlining). |
| `-XX:+ReduceAllocationMerges` | `true` | *(new / JDK 22+)* | All (C2) | Scalar-replaces objects merged across `Phi` nodes (`BlockPos`/`Vec3`/`Optional`). |
| `-XX:LockingMode` | `2` (`LM_LIGHTWEIGHT`) | `1` (`LM_LEGACY`) | All | Enables Recursive Lightweight Locking by default (promoted to product flag). |
| `-XX:+DisableWindowsEcoQoS` | `true` | *(new)* | Windows | Disables Windows 11 EcoQoS process power throttling to keep JVM threads off E-cores. |
| `-XX:+UseAllWindowsProcessorGroups` | `true` *(ergo on Win11 / Server 2022+)* | `false` | Windows | Allows JVM scheduling across all processor groups (>64 logical CPUs). |

### `-XX:StratumProfile` Ergonomic Matrix

All settings below are applied in `src/hotspot/share/runtime/stratumProfile.cpp` **only if the flag/property is still at its default value**.

#### Garbage Collection & Memory

| Flag / Setting | `-XX:StratumProfile=client` | `-XX:StratumProfile=server` | Condition / Notes |
| :--- | :--- | :--- | :--- |
| `ExplicitGCInvokesConcurrent` | `true` | `true` | Prevents STW Full GCs from mod/plugin or DirectByteBuffer `System.gc()` calls. |
| `AlwaysPreTouch` | `true` *(if `-Xms == -Xmx` and `>= 2G`)* | `true` | Avoids demand-zero page faults during live ticks/frames. |
| `MaxGCPauseMillis` | `35` | `50` | G1GC only. Matches frame pacing (client) vs 20 TPS tick budget (server). |
| `G1NewSizePercent` | `25` | `30` | G1GC only. Clamped `<= G1MaxNewSizePercent`. |
| `G1MaxNewSizePercent` | `50` | `50` | G1GC only. Clamped `>= G1NewSizePercent`. |
| `G1ReservePercent` | `15` | `20` | G1GC only. Extra headroom for chunk-gen allocation bursts. |
| `InitiatingHeapOccupancyPercent` | `30` | `25` | G1GC only. Earlier concurrent marking cycles. |
| `G1AdaptiveIHOPNumInitialSamples` | `1` | `1` | G1GC only. Faster IHOP adaptation after startup. |
| `G1MixedGCLiveThresholdPercent` | `90` | `90` | G1GC only. Reclaims dense chunk-heavy Old regions. |
| `G1MixedGCCountTarget` | `4` | `4` | G1GC only. Spreads mixed GC evacuation work. |
| `G1RSetUpdatingPauseTimePercent` | `5` | `5` | G1GC only. Caps RSet update pause budget. |
| `MaxTenuringThreshold` | `2` | `1` | G1GC only. Reduces Survivor copy ping-pong. |
| `SurvivorRatio` | `32` | `32` | G1GC only. |
| `TargetSurvivorRatio` | `90` | `90` | G1GC only. |
| `G1HeapRegionSize` | `4M` (`>=2G`), `8M` (`>=6G`), `16M` (`>=16G`) | `4M` (`>=2G`), `8M` (`>=6G`), `16M` (`>=16G`) | G1GC only, when default (`0`). Avoids humongous chunk/Netty buffers. |
| `ZAllocationSpikeTolerance` | `3.0` | `3.0` | GenZGC only (`UseZGC && ZGenerational`). |
| `ZUncommit` | *(default)* | `false` | GenZGC only. Avoids recommit page-fault spikes on dedicated servers. |
| `ZUncommitDelay` | `1800` (30 min) | *(default)* | GenZGC only. Keeps client heap pages warm across pauses. |
| `SoftMaxHeapSize` | `90%` of `MaxHeapSize` | `90%` of `MaxHeapSize` | GenZGC only, when `MaxHeapSize >= 2G`, aligned down to `ZGranuleSize`. |

#### TLAB, CodeCache & JIT Compiler

| Flag / Setting | `-XX:StratumProfile=client` | `-XX:StratumProfile=server` | Condition / Notes |
| :--- | :--- | :--- | :--- |
| `TLABWasteTargetPercent` | `2` | `2` | Halves TLAB refill frequency (~25 refills/Young GC). |
| `TLABRefillWasteFraction` | `24` | `24` | Keeps 16–64 KB chunk/lighting arrays inside TLAB. |
| `TLABWasteIncrement` | `16` | `16` | Faster TLAB refill threshold growth under bursty allocations. |
| `ReservedCodeCacheSize` | `512M` | `512M` | Sized for vanilla + heavy modpacks / Mixins / DFU. |
| `NonNMethodCodeHeapSize` | `16M` | `16M` | Applied when `ReservedCodeCacheSize >= 128M`. |
| `InlineCacheBufferSize` | `256K` | `256K` | Prevents `VM_ICBufferFull` STW safepoint pauses. |
| `SweeperThreshold` | `25.0` | `25.0` | Reduces premature CodeCache-triggered GCs. |
| `IncreaseFirstTierCompileThresholdAt` | `75` | `75` | Reduces C1 throttling during modpack startup. |
| `DontCompileHugeMethods` | `false` | `false` | Allows heavily Mixin-injected methods (>8000 bytecodes) to JIT-compile. |
| `CICompilerCount` | `clamp(cpus / 3, 4, 6)` *(if `cpus >= 8`)* | *(default)* | Prevents background JIT bursts from starving the single-threaded client render thread. |
| `InlineSmallCode` | `4000` | `4000` | C2 only. Keeps hot leaf accessors inlined. |
| `MaxInlineLevel` | `20` | `20` | C2 only. Pierces Mixin/Codec wrapper chains. |
| `FreqInlineSize` | `450` | `450` | C2 only. |
| `LoopUnrollLimit` | `100` | `100` | C2 only. |
| `UseCountedLoopSafepoints` | `true` | `true` | C2 only. |
| `LoopStripMiningIter` | `4096` | `4096` | C2 only (when counted loop safepoints enabled). Matches 16×16×16 chunk sections. |
| `LoopStripMiningIterShortLoop` | `256` | `256` | C2 only (when counted loop safepoints enabled). Matches 16×16 chunk columns. |
| `AutoBoxCacheMax` | `2048` | `4096` | C2 only. Avoids boxing churn on block state / entity / chunk IDs. |

#### Runtime, OS & System Properties

| Flag / Property | `-XX:StratumProfile=client` | `-XX:StratumProfile=server` | Condition / Notes |
| :--- | :--- | :--- | :--- |
| `SymbolTableSize` | `131072` | `131072` | Pre-sized for large vanilla + modded class graphs. |
| `StringTableSize` | `131072` | `262144` | Pre-sized for identifiers and NBT keys. |
| Custom `ClassLoaderData` dictionary size | `2048` | `2048` | Applied whenever `StratumProfile` is active. |
| `ForceTimeHighResolution` | `true` | `true` | Windows only. Keeps 1ms OS timer active process-wide. |
| `TimerSlack` | `1000` (1 µs) | `1000` (1 µs) | Linux only. Tightened from 50 µs default for tick/frame pacing. |
| `UseTransparentHugePages` | *(default)* | `true` | Linux only, when `!UseZGC && FLAG_IS_DEFAULT(UseLargePages)` (silent fallback if host THP is off). |
| `-Djdk.nio.maxCachedBufferSize` | `262144` (256 KB) | `262144` (256 KB) | Caps per-thread NIO direct buffer cache to avoid off-heap hoarding on chunk I/O workers. |
| `-Djava.lang.invoke.MethodHandle.COMPILE_THRESHOLD` | `20` | `20` | Defers LambdaForm bytecode spinning on one-shot DFU/Codec startup forms. |

---

## Benchmarks & Verification

Measured on **Windows 11 x64 (16 logical CPUs)** comparing **Eclipse Temurin 21.0.12** vs **Stratum VM**:

### 1. Microbenchmarks (`StratumBench` & Track Verification Suites)

| Workload | Temurin 21.0.12 | Stratum VM | Improvement |
| :--- | ---: | ---: | ---: |
| `Thread.sleep(50)` [MC 20 TPS tick overshoot] | 11.34 ms | **0.42 ms** | **27.0× lower jitter** |
| `LockSupport.parkNanos(5ms)` overshoot | 10.33 ms | **0.26 ms** | **39.7× lower jitter** |
| `System.nanoTime()` | 27.33 ns | **21.19 ns** | **1.29× faster** |
| JNI transition (`UseSystemMemoryBarrier`) | 12.96 ns | **8.76 ns** | **1.48× faster** |
| `libzip` 32 KB chunk Deflate / Inflate | 60.9 / 720.3 MB/s | **175.3 / 1592.6 MB/s** | **2.88× / 2.21× faster** |
| `AES/CFB8/NoPadding` 4 KB Encrypt / Decrypt | 50.9 / 49.7 MB/s | **89.3 / 799.0 MB/s** | **1.75× / 16.08× faster** |
| `DataInputStream.readUTF` (NBT keys) | 28.22 M/s | **35.77 M/s** | **1.27× faster** |
| `ReduceAllocationMerges` (`Vec3` / `BlockPos` Phi) | 40 / 24 B/op | **0.00 / 0.00 B/op** | **100% alloc eliminated** |
| Locked `System.identityHashCode` (`LM_LIGHTWEIGHT`) | 14.57 ns/op | **4.79 ns/op** | **3.04× faster** |
| 16 MB `ByteBuffer.allocateDirect` (lazy `calloc`) | 1169.7 µs | **6.1 µs** | **193.3× faster** |
| `Math.atan2` (inlined Estrin vs `StrictMath.atan2`) | 9.44 ns/op | **7.00 ns/op** | **1.35× faster** |
| G1 `GetPrimitiveArrayCritical` stress (`GCLocker` GCs) | GCLocker stalls | **0 (`Region Pinning`)** | **Zero GCLocker stalls** |

### 2. Real-World Paper 1.21.4 Headless Server Benchmark

Deterministic Paper 1.21.4 (build #232) workload (`-Xms4G -Xmx4G`, `level-seed=4242424242`, `view-distance=10`, `simulation-distance=10`, 225 forceloaded chunks, `tick sprint 400` warmup + `tick sprint 1000` measured + `save-all flush`, average of 2 clean runs):

| Metric | Temurin 21.0.12 (G1GC) | Stratum VM (`server` G1GC) | Stratum VM (`server` GenZGC) |
| :--- | ---: | ---: | ---: |
| Cold Startup + Spawn Worldgen | 17.35 s | 18.29 s *(AlwaysPreTouch 4G)* | **16.47 s (-5.1%)** |
| 225-Chunk `forceload` Generation | 4,660 ms | **4,160 ms (-10.7%)** | **4,042 ms (-13.3%)** |
| 1,000-Tick Sprint (Best MSPT / TPS) | 0.33 mspt (3,059 TPS) | **0.28 mspt (3,577 TPS)** | **0.28 mspt (3,621 TPS)** |
| `save-all flush` (Anvil Zlib/NBT) | 682.5 ms | **615.5 ms (-9.8%)** | **601.5 ms (-11.9%)** |
| Total STW GC Pause Time | 251.9 ms (26 pauses) | **201.6 ms (-20.0%, 21 pauses)** | **0.63 ms (397× lower)** |
| Max Single STW GC Pause | 32.09 ms | 32.64 ms | **0.025 ms (1,280× lower)** |
| Allocation Stalls / `GCLocker` GCs | 0 / 0 | 0 / 0 | **0 / 0** |

---

## Building from Source

Stratum VM provides reproducible build scripts in `scripts/` for both Windows x64 and Linux x64, plus automated CI & tag releases in [.github/workflows/stratum-release.yml](.github/workflows/stratum-release.yml).

> **Important (Linux & PaperMC compatibility):**
> - Always configure Linux builds with **`--with-zlib=bundled`** so `libzip` compiles Stratum's vendored `zlib-ng` 2.3.3 + `libdeflate` v1.27 instead of system `zlib1g-dev`. Both `scripts/build-linux.sh` and CI enforce `--with-zlib=bundled` and assert `USE_EXTERNAL_LIBZ:=false`.
> - Always configure with **`--without-version-pre`** (default in both build scripts and CI) so `java.version` is GA-style (`21.0.14`) rather than `21.0.14-internal`, which PaperMC/Purpur/Folia reject by default.

### Prerequisites

- **Boot JDK:** OpenJDK / Temurin 20 or 21
- **Windows x64:** Visual Studio 2022 (Desktop development with C++ / MSVC v143) + WSL2 (Ubuntu) or MSYS2 (`autoconf`, `make`, `zip`, `unzip`)
- **Linux x64 (Ubuntu/Debian):**
  ```bash
  sudo apt-get update
  sudo apt-get install -y autoconf build-essential ccache file zip unzip \
    libasound2-dev libcups2-dev libfontconfig1-dev \
    libx11-dev libxext-dev libxrandr-dev libxrender-dev libxt-dev libxtst-dev \
    openjdk-21-jdk
  ```

### Build on Windows x64 (WSL2 / MSYS2 / Git Bash)

```bash
bash scripts/build-windows.sh
```

Common options:

```bash
# Clean release build with explicit Boot JDK and GA-style version string
bash scripts/build-windows.sh \
  --boot-jdk "/mnt/c/Program Files/Eclipse Adoptium/jdk-21.0.12.101-hotspot" \
  --reconfigure --release --jobs 16
```

- Output JDK image: `build/windows-x86_64-server-release/images/jdk/`
- Output release bundle: `dist/stratum-vm-<version>-windows-x64.zip` (+ `.sha256`)
- Passes `GIT=` to `make` automatically to avoid slow WSL2 9p `git status` scans.

### Build on Linux x64 (Native Linux or WSL2 targeting Linux)

```bash
bash scripts/build-linux.sh
```

Common options:

```bash
# Reconfigure and build Linux x64 release tarball
bash scripts/build-linux.sh --reconfigure --release --jobs "$(nproc)"
```

- Output JDK image: `build/linux-x86_64-server-release/images/jdk/`
- Output release bundle: `dist/stratum-vm-<version>-linux-x64.tar.gz` (+ `.sha256`)
- Automatically enables `ccache` when installed and detects WSL2 to pass `--build=x86_64-unknown-linux-gnu --openjdk-target=x86_64-unknown-linux-gnu`.

---

## クイックスタート (日本語)

**Stratum VM** は、Minecraft（クライアント・MOD環境・Paper/Purpur/Folia サーバー）向けに最適化した OpenJDK 21u ベースの高性能 JVM です。複雑な GC / JIT フラグを大量に書く代わりに、`-XX:StratumProfile` の 1 フラグだけで最適化プロファイルを適用できます。

### 推奨起動オプション

- **Minecraft クライアント (標準 G1GC / 4–8 GB)**
  ```bash
  java -Xms4G -Xmx4G -XX:+UseG1GC -XX:StratumProfile=client ...
  ```
- **Minecraft クライアント (大型 MOD 環境・低フレーム落ち / Generational ZGC)**
  ```bash
  java -Xms6G -Xmx8G -XX:+UseZGC -XX:StratumProfile=client ...
  ```
- **Minecraft サーバー (Paper / Purpur / Folia — G1GC)**
  ```bash
  java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Minecraft サーバー (大規模・低遅延 — Generational ZGC)**
  ```bash
  java -Xms12G -Xmx12G -XX:+UseZGC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```

> **ポイント:**
> - `-XX:+UseZGC` 指定時は Stratum VM のデフォルトで **Generational ZGC** (`-XX:+ZGenerational`) が自動的に有効になります。
> - 明示的に指定した `-XX:` / `-D` オプションは常にプロファイル設定より優先されます。
> - `-Xlog:stratum` を付けると、起動時に有効なプロファイル・GC・ヒープ・CodeCache・SystemMemoryBarrier の状態を確認できます。

### 主な組み込み最適化（プロファイル未指定でも常時有効）

- **圧縮高速化:** `libzip` に `zlib-ng 2.3.3` (AVX2/AVX-512 SIMD) と `libdeflate v1.27` ワンショット高速パスを統合し、128 KB 以下の配列では G1 `GCLocker` ピニングを回避
- **通信暗号化高速化:** Minecraft オンラインモードの `AES/CFB8/NoPadding` に対する x86_64 AES-NI 8-way パイプライン C2 組み込み命令
- **NBT 文字列高速化:** `DataInputStream.readUTF` / `DataOutputStream.writeUTF` の SIMD/SWAR Latin1 高速パス
- **Windows タイマー・スケジューラ刷新:** `Thread.sleep(50)` 等の `mod 10` バグ修正、`PlatformParker` ユーザー空間アトミック高速パス + 0.5ms 高精度タイマー、10 MHz QPC 整数高速化、Windows 11 EcoQoS 無効化 (`-XX:+DisableWindowsEcoQoS`)
- **C2 JIT & ロック・GC 刷新:** `ReduceAllocationMerges` デフォルト有効化（`BlockPos`/`Vec3` Phi マージの 0 B/op スカラー置換）、3–4 way 多態インライン化 (`TypeProfileWidth=4`)、SuperWord AVX2 可変シフト、x86_64 Itable 2× アンロール、AMD Zen 4/5 AVX-512 閾値 0、**JEP 423 G1 Region Pinning**（GCLocker 回避）、**Recursive Lightweight Locking** (`LockingMode=2` デフォルト)、`Bits.java` ストライプ化＋128KB以上 `calloc` 遅延ゼロページ化＋`-XX:+DisableExplicitGC` 救済、インライン化高速 `Math.atan2`、`UseSystemMemoryBarrier=true`

### ソースからのビルド

```bash
# Windows x64 (WSL2 / MSYS2 / Git Bash)
bash scripts/build-windows.sh

# Linux x64 (必ず --with-zlib=bundled で vendored zlib-ng + libdeflate を有効化)
bash scripts/build-linux.sh
```
