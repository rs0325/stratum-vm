# Stratum VM

**English** | [日本語 (README.ja.md)](README.ja.md)

**Stratum VM** is a Minecraft-specialized fork of **OpenJDK 21 LTS (`jdk-21.0.14`)** engineered for both **Minecraft clients / modpacks** (Vanilla, Fabric, NeoForge) and **dedicated servers** (Paper, Purpur, Folia, Fabric) on **Windows x64** and **Linux x64**, while preserving 100% Java 21 specification compatibility.

Instead of relying on brittle 30-flag JVM startup scripts, Stratum VM combines HotSpot C2 JIT, G1 / Generational ZGC, locking, OS timer/scheduler, SIMD compression, AES-NI cryptography, NBT serialization, and NIO DirectByteBuffer improvements with a single ergonomic flag: **`-XX:StratumProfile=client`** or **`-XX:StratumProfile=server`**.

> Full `v1.0.0` benchmark & verification report: **[docs/BENCHMARKS.md](docs/BENCHMARKS.md)** · [日本語版 (docs/BENCHMARKS.ja.md)](docs/BENCHMARKS.ja.md)
> Upstream OpenJDK README & licensing: **[README.openjdk.md](README.openjdk.md)** · **[LICENSE](LICENSE)**

---

## `v1.0.0` Benchmark Highlights

Measured on **Stratum VM `v1.0.0`** (`--lto --pgo`) vs **Eclipse Temurin `21.0.13.1+2-LTS`** on isolated **Google Cloud `c3d-standard-8`** (AMD EPYC 9B14 Zen 4, 8 vCPUs, 31 GiB RAM) and natively on **Windows 11 x64** (AMD Ryzen 7 5700X):

| Workload (`v1.0.0`) | Temurin `21.0.13.1` / Baseline | **Stratum VM `v1.0.0`** | Improvement |
| :--- | ---: | ---: | ---: |
| **Paper 1.21.4 L1 Standard Heavy** (1,024 ch, 772 ent, 8G) | 6.9 ms 10s / `96.6 ms` max GC / 112 SP | **6.0 ms (`GenShen+COH`) / `38.7 ms` (`G1`) / 22 SP (`G1+COH`)** | **-13.0% MSPT, -60% max GC, -80% SP (`0` IC)** |
| **Paper 1.21.4 L3 Peak SMP** (4,096 ch, 2,349 ent, 512 hoppers) | 29.97 ms sprint / `459.0 ms` max GC / 4.15 s save | **27.23 ms (`GenShen+COH`) / `148.3 ms` (`G1`) / 2.68 s save** | **+10.1% Max TPS, -68% G1 freeze, -35% save** |
| **Paper 1.21.4 L4 Overload** (4,096 ch, 3,583 ent, 1,024 hoppers) | 107.80 ms sprint / `367.8 ms` G1 / 2 ZGC stalls | **102.53 ms (`G1`) / `181.1 ms` G1 / `0` ZGC stalls** | **+5.1% TPS, -51% G1 freeze, -100% ZGC stalls** |
| **Paper 1.21.4 L5 Extreme** (6,400 ch, 5,706 ent, 1,536 hoppers) | 6.52 s save / 62 ZGC stalls (`13.8 s`) / 167 SP | **3.94 s save (`G1+COH`) / `0` GenShen stalls (`0.54 ms` max) / 47 SP** | **-39.6% save, -85.5% ZGC stalls (`62→9`), -72% SP** |
| **Paper 1.21.4 G1 `Merge Heap Roots` (`L1` → `L5`)** | 0.114 → 0.246 ms | **0.039 → 0.058 ms** (JEP 522) | **-66% to -82% (up to 5.6× faster)** |
| **8T Anvil 32KB Chunk Round-Trip** (`zlib-ng` + `libdeflate`) | 47.8 MB/s | **325.7 MB/s (`G1+COH`)** | **6.81× faster** |
| **8T Netty `AES/CFB8` 4KB Decrypt / Encrypt** (8-way AES-NI) | 332.3 / 322.0 MB/s | **2,467.9 / 503.2 MB/s** | **7.43× Dec / 1.56× Enc** |
| **8T MC Tick Sim / `DirectByteBuffer` / NBT UTF** | 190.3 Mops (`64 B`) / 195.8 K/s / 28.8 M/s | **296.2 Mops (`24 B`) / 537.3 K/s / 51.5 M/s** | **1.56× Tick (-62.5% alloc) / 2.74× DBB / 1.79× NBT** |
| **8T `RecursiveLock(d=8)+idHash` & Timer Jitter (`20TPS`/`240Hz`)** | 33.10 Mops/s / +0.10 / +0.07 ms | **61.98 Mops/s (`COH`) / +0.03 / +0.02 ms** | **1.87× lock+idHash / 3×–3.5× tighter jitter** |
| **JEP 522 8T Cross-Region G1 Write Barriers (`Field`/`Array`/`Copy64`)** | 1,744 / 2,006 / 15,742 M/s | **2,758 / 3,360 / 32,648 M/s (`COH`)** | **+58% / +68% / 2.07× faster** |
| **JEP 475 + 522 C2 Compile Speed & 56-Class Warmup (`-XX:+CITime`)** | 36.0 KB/s / 60.4 ms | **61.1 KB/s / 46.3 ms (`55.7 KB` code)** | **+69.6% C2 speed, -23.3% warmup** |
| **JDK 25 G1 Old Shared `G1CardSet` Per-Region RSet RAM (`-Xmx1G`)** | 344 KB steady (347 KB peak) | **1.6 KB steady (20 KB peak, `0 B` free)** | **-94.3% peak / -99.5% steady RSet RAM** |
| **Zen 4 AVX-512 SIMD `Arrays.sort` (`int`/`long`/`double[100k]`)** | 5.63 / 5.37 / 6.83 ms | **0.84 / 1.29 / 1.34 ms** | **4.16× – 6.70× faster sorting** |
| **AVX2 `String.indexOf` / `arrays_hashcode` 8–31 / `MergeStores` BE** | 420–830 ns / 4.5–15.1 ns / 3.34 GB/s | **135–278 ns / 3.06–7.04 ns / 4.67 GB/s** | **3.1× indexOf / 2.4× short hash / +40% BE** |
| **Windows 11 x64 Native `simdsort.dll` & `OVERLAPPED` `ZipFile`** | 5.83 / 5.32 / 3.72 ms sort | **0.88–1.14 / 1.11 / 1.63 ms · 6.06 GB/s `ZipFile`** | **5.1×–6.6× `int`, 4.79× `float`, 2.28× `parallelSort`** |

See **[docs/BENCHMARKS.md](docs/BENCHMARKS.md)** for full `L1`–`L5` scaling tables, MSPT/TPS analysis, GC selection guide, Windows 11 x64 verification, and reproduction steps.

---

## Quickstart & Recommended Launch Flags

Verify your Stratum VM installation and inspect the active ergonomic profile with Unified Logging (`-Xlog:stratum`):

```bash
java -Xms4G -Xmx4G -XX:StratumProfile=server -Xlog:stratum -version
```

```text
[0.003s][info][stratum] Stratum VM profile 'server' active: GC=G1GC MaxHeap=4096M CodeCache=512M SystemMemoryBarrier=on
```

> **User flags always win:** Every ergonomic setting applied by `-XX:StratumProfile` uses `FLAG_SET_ERGO_IF_DEFAULT` (or checks whether a `-D` property is unset). Any explicit `-XX:` or `-D` option you supply on the command line always takes precedence.

### Minecraft Server (Paper / Purpur / Folia / Fabric)

- **G1GC (4–12 GB heap, balanced throughput & low pauses):**
  ```bash
  java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Generational ZGC (8+ GB heap, sub-millisecond GC pauses — `-XX:+ZGenerational` is default ON):**
  ```bash
  java -Xms12G -Xmx12G -XX:+UseZGC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Generational Shenandoah (4–12 GB heap, JEP 404/521 product flag — sub-millisecond pauses + lowest PaperMC MSPT):**
  ```bash
  java -Xms8G -Xmx8G -XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Optional Compact Object Headers (JEP 450/519 product flag, 10–18% lower live heap — combinable with G1, GenZGC, or GenShenandoah):**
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

---

## Key Optimizations

### 1. C2 JIT Compiler
- **JEP 475: Late Barrier Expansion for G1 (backported from JDK 24u):** Includes `JDK-8334060`, `JDK-8330262`, `JDK-8341525`, `JDK-8339303`, `JDK-8343067` plus shared C2 late-barrier infrastructure (`JDK-8330153`, `8330685`, `8331418`, `8332527`) and x86_64 `g1_x86_64.ad` rules. Defers G1 pre/post barrier expansion until after register allocation, accelerating PaperMC 1.21.4 C2 compilation speed by **+12.8%** (`-11.1%` Regalloc, `-16.3%` Escape Analysis), cutting 56-class warmup by **26–36%**, raising pointer-store throughput by **+24–46%**, and dropping PaperMC 1.21.4 heavy-server MSPT by **-5.9%** (`-29.4%` tail spikes).
- **Reduce Allocation Merges (`-XX:+ReduceAllocationMerges`, default ON) & Post-Loop Escape Analysis (`-XX:+PostLoopEscapeAnalysis`, default ON):** Backported from OpenJDK 23u (`JDK-8287061`, `JDK-8316991` + 18 fixes) plus a bounded conditional 2nd Escape Analysis pass after `optimize_loops()` and `PhaseCCP` (with `EliminateAllocationArraySizeLimit=128` under `StratumProfile`). Scalar-replaces `Phi`-merged `BlockPos`/`Vec3`/`Optional` and post-unroll/post-unswitch/post-CCP arrays (`0.00 B/op`, up to **38.7× faster**).
- **3–4 Way Polymorphic Inlining with `ciMethod*` Deduplication:** Raises `TypeProfileWidth` default `2` → `4` and deduplicates multiple receiver `Klass*` types that resolve to the same `ciMethod*` (preventing megamorphic collapse in `Block` / `BlockState` / `Entity` hierarchies).
- **SuperWord AVX2 Variable Vector Shifts:** Auto-vectorizes variable-shift loops (`vpsllvd`/`vpsrlvd`/`vpsravd`) used by chunk `PalettedContainer` / `SimpleBitStorage` bit packing.
- **x86_64 2× Unrolled Megamorphic Itable Scan:** Unrolls `L_scan_holder` in `macroAssembler_x86.cpp` with safe null-sentinel checks before touching slot 1.
- **AMD Zen 4/5 AVX-512 Threshold & AVX2 `OptimizeFill`:** Sets `AVX3Threshold=0` by default on AMD Zen 4/5 & Intel Sapphire Rapids+ (plus `ArrayOperationPartialInlineSize=64` and `byte_array_inflate` zero-threshold fix) and enables `-XX:+OptimizeFill` by default on AVX2+ CPUs (`UseAVX >= 2 && UseUnalignedLoadStores`), accelerating `Arrays.fill` chunk lighting/palette clears by **3.4×–6.9×**.
- **x86_64 AVX Pipeline, `Unsafe::arrayCopy`, `If-MinMax`, Long Parallel IV & `VPMULDQ` (Tier D1-A, JDK 24u):** Backports `JDK-8323116` (AVX `cvt*` false-dependency fix), `JDK-8327147` (`roundsd` `Math.floor/ceil/rint` false-dependency fix), `JDK-8310159`+`8330185`+`8344068` (AVX-512 bulk `Unsafe.copyMemory`/`arraycopy` tuned with a `16 MB` non-temporal threshold to keep L3-resident copies at full L3 bandwidth), `JDK-8324655`+`8331090`+`8329797`+`8343944` (branchless/vectorized `if`-`min`/`max` clamping, **6.29×**), `JDK-8328528` (`long` parallel IV elimination, **41.6×**), `JDK-8341137` (`VPMUL[U]DQ`), and `JDK-8347718` (`ReduceAllocationMerges` C2 NPE fix).
- **CodeCache & Runtime Footprint Compression (Tier D1-B, JDK 24u):** Backports `JDK-8331087` + `8329433` + `8341708` (moves immutable nmethod metadata out of CodeCache and shrinks headers/safepoint poll encoding — **-24% to -31.7% live PaperMC CodeCache**), `JDK-8325872` (`GuaranteedSafepointInterval=0` default, eliminating 1 s housekeeping STW safepoints), `JDK-8338011` (64-bit Windows CDS archived heap with Full Module Graph), `JDK-8344831` (CDS parallel relocation), `JDK-8293650`+`8341913` (Shenandoah CDS archived heap), and `JDK-8332139`/`8334220`/`8334231` (`SymbolTable`/`Klass`/`MethodData` footprint fixes).
- **C2 `MergeStores` (+ Big-Endian `bswap`), `arrays_hashcode` 8–31 SIMD, AVX2 `String.indexOf` & Cross-Platform SIMD `Arrays.sort` (Tier D2-D + D4-A, JDK 24u):** Backports `JDK-8318446` + `8335392` + follow-ups extended with Big-Endian `ReverseBytes` store merging (**+40.7%** `putLongBE` Netty/NBT writes), AVX2/AVX-512 8–31 element `arrays_hashcode` (**1.48×–2.41×** for `ResourceLocation`/NBT keys), `JDK-8320448` AVX2 `String.indexOf` (**3.10×–3.15×**, including UTF-16 & COH fixes), and `JDK-8309130`+`8319577` unified under `src/java.base/share/native/libsimdsort/` for **both Linux x64 (`libsimdsort.so`) and Windows x64 (`simdsort.dll`, MSVC `-arch:AVX2`/`-arch:AVX512`)** — enabled on AMD Zen 3/4/5 with register-to-register `_mm512_maskz_compress_*` replacing microcoded Zen 4 memory-dest `vpcompress` (**4.16×–6.78×** on Zen 4 Linux, **5.1×–6.6× `int[100k]`** & **4.79× `float[100k]`** on Windows 11).
- **C2 Exception Pruning, C1/Interp Hashed Secondary Supers, `Unsafe.setMemory`, C1 `clone` & `Reference.clear` (Tier D2-E, JDK 24u):** Backports `JDK-8267532`+`8320310` (prunes untaken exception handlers to unlock EA inside `try/finally`), `JDK-8331341`+`8344355` (hashed secondary supers in C1 & Interpreter — **3.16×–3.21×** 8T scaling), `JDK-8329331`+`8331033`+`8339627` (`Unsafe::setMemory` intrinsic — **3.75×** 64B / **102 GB/s** 4KB), `JDK-8302850`+`8332462`+`8332670` (C1 primitive-array `Object.clone` with COH alignment fix — **2.27×–2.38×** `byte[64]`), and `JDK-8329597` (C2 `Reference.clear` across G1 JEP 475, GenZGC, and GenShen — **10.3×–30.8×**).
- **ICStubs Removal, Intel VEX-256 `VPCLMULQDQ` CRC32 & Polymorphic C2 `instanceof`/`checkcast` (Tier D3-C, JDK 24u + Stratum):** Backports `JDK-8322630`+`8333264`+`8333005`+`8341168` to eliminate `ICStubs`/`InlineCacheBuffer` and **100% of `VM_ICBufferFull` STW safepoints** (cutting total PaperMC safepoints by **59%–83%**, with JEP 450 COH `ic_check` and ZGC `_ic_lock` deadlock fix); adds a dedicated `VM_Version::supports_vex_vpclmulqdq()` VEX-256 `VPCLMULQDQ` 8×YMM CRC32/CRC32C path for Intel 12th–15th Gen / Core Ultra & AVX2 CPUs (**2.0×–2.8×**, **27.3–36.5 GB/s** on `UseAVX=2`); and adds `-XX:+UsePolymorphicSubtypeCheck` (up to 3 concrete profiled types with zero deopt loops — **2.67×** faster multi-interface `checkcast`).

### 2. Garbage Collection, Object Headers & Locking
- **JEP 450 / 519: Compact Object Headers (product flag `-XX:+UseCompactObjectHeaders`, backported from JDK 24u):** Full prerequisite & follow-up stack (`JDK-8305895`, `8315884` `UseObjectMonitorTable`, `8338526` non-class abstract/interface Klasses, `FullGCForwarding`, `8342826` fast `ObjLayout`, `8340453` C2 `LoadNKlass`, `8341553`). Shrinks object headers from 128 bits to 64 bits across all 5 GCs without needing `-XX:+UnlockExperimentalVMOptions`, cutting live heap by **10–18%**, reducing G1 GC cycles by **20–21%**, and boosting locked `identityHashCode` by **+49–50%**.
- **JEP 404 / 521: Generational Shenandoah (product flag `-XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational`, backported from JDK 24u):** Includes `JDK-8337511`, all 9 JDK 24u stability fixes (`8345293`, `8349002`, `8343607`, `8346737`, JFR `ShenandoahEvacuationInformation`), and dedicated `StratumProfile` GenShen ergonomics (`ConcGCThreads`, `ShenandoahUncommit`, `ShenandoahPacing`, `ShenandoahAllocSpikeFactor=10`, `ShenandoahMinYoungPercentage=30`). Delivers the **fastest 8G PaperMC 1.21.4 MSPT** with **`64–80 µs` avg / `0.35 ms` max STW pauses (-99.57% total GC pause)** — no `-XX:+UnlockExperimentalVMOptions` required.
- **JEP 423: Region Pinning for G1 (backported from JDK 23u + `JDK-8352508`):** Includes `JDK-8318706`, `JDK-8322484` per-thread `G1RegionPinCache`, `JDK-8323610`, `JDK-8329528`, `JDK-8325857`, and `JDK-8352508` (JNI-only-reachable pinned-region fix + Remark pin-cache flush). Eliminates global `GCLocker` stalls and OOMs during JNI critical sections.
- **JEP 522: G1 GC Dual Card Tables & Lock-Free Post-Write Barrier (Tier D4-C, backported from JDK 26 + 15 stability/perf fixes):** Backports `JDK-8342382` plus 15 post-JEP-522 fixes (`8372285` x86 barrier micro-opt, `8369814` relaxed card mark ordering, `8375541` `write_ref_field_post` race, `8372747` heap alignment, `8390930`/`8392731` large-heap overflow, `8394809`, `8392820` STW hang fix, and more; net `-1,069` LOC). Replaces G1's per-thread dirty card queues (`g1DirtyCardQueue`, `G1UpdateBufferSize` obsolete) and global refinement synchronization with dual card tables (`_card_table` + `_refinement_table`) and a lock-free ~12-instruction post-write barrier — eliminating synchronous mutator card refinement stalls entirely, accelerating 8-thread cross-region reference stores by **+40%–73% (`2.07×` bulk `arraycopy` vs Temurin)**, shrinking C2 barrier-heavy machine code by **-19.0% to -19.4%**, raising C2 compile speed to **61.1 KB/s (+69.6%)**, cutting PaperMC G1 `Merge Heap Roots` by **-60% to -70%** (`0.036–0.045 ms`), and keeping PaperMC max G1 pauses **`<= 38.3 ms` (-80.5% vs Temurin)**.
- **JDK 25 G1 Old Shared `G1CardSet` & Mixed GC Early Pruning (Tier D4-B, backported from JDK 25 + 7 bugfixes):** Backports `JDK-8341238`, `JDK-8343782` (shared `G1CardSet` groups for Old-generation collection-set candidates), `JDK-8351405` (early Mixed GC candidate pruning), plus 7 upstream fixes including `JDK-8394730` (humongous Full GC cardset leak fix). Cuts per-region native RSet RAM by **-94.3% peak / -99.5% steady** (zero RSet allocation for free/non-candidate old regions).
- **G1GC Shared Young CardSet, Balanced Code-Root Cleanup & Startup Predictor (Tier D3-A, JDK 24u):** Backports `JDK-8336086`+`8339369`+`8345397` (single shared `G1CardSet` for all young regions), `JDK-8349213`+`8341643` (balanced code-root/cardset cleanup), `JDK-8343189` (fast G1 startup predictor), `JDK-8337815` (relaxed `G1EvacStats` atomics), plus `JDK-8342182` & `JDK-8330847`. Cuts G1 stress STW pauses by **-11.7% to -15.6%** and boosts pinned zlib throughput to **`1.98×`** Temurin.
- **Recursive Lightweight Locking (`-XX:LockingMode=2`, default ON) & `TrySpin` SMT Backoff:** Backported from JDK 23u (`JDK-8319797`, `JDK-8319799`, `JDK-8315880`, `JDK-8329757`, `JDK-8323724`) plus `SpinPause()` every 4 iterations inside `ObjectMonitor::TrySpin` (+51.6% contended 4-lock throughput, 3.04× faster locked `System.identityHashCode`).
- **Generational ZGC Default & JDK 23u/24u Hardening (Tier D3-B):** `-XX:+ZGenerational` defaults to `true`, with backports of `JDK-8330000` / `8329998` (fast non-segmented `TypeArray` zeroing), `JDK-8322692` (C2 barrier-loop unrolling), `JDK-8330626` / `8339648` / `8332717` (ZDirector stability), plus Tier D3-B production hardening (`JDK-8340426` move defragment out of allocation path, `JDK-8339161` remove unused remsets, `JDK-8339399` skip page reset on split, `JDK-8342102`, `JDK-8343460`, `JDK-8339163`). Delivers **-17.4% PaperMC MSPT** (`GenZGC+COH`) with **`8 µs` avg / `15 µs` max / `0.31 ms` total STW pauses (-99.95% vs Temurin G1)**.
- **`UseSystemMemoryBarrier=true` by default:** Enables OS-assisted asymmetric safepoint barriers (`membarrier` on Linux, `FlushProcessWriteBuffers` on Windows) to remove `lock addl` fencing on every JNI transition.

### 3. Compression, Cryptography, NBT, NIO & Math
- **`libzip` SIMD Engine (`zlib-ng` 2.3.3 + `libdeflate` v1.27), Staged `libdeflate` Streaming, & Cross-Platform Lock-Free `ZipFile`:** Compiled at `OPTIMIZATION := HIGHEST` with AVX2/AVX-512 dispatch; lazy `zlib-ng` init (~300 KB saved per unused stream), pooled per-level `libdeflate` compressors, and `<= 256 KB` staged `libdeflate` streaming compression for `DeflaterOutputStream`/`GZIPOutputStream`/`ZipOutputStream` (**2.1–3.4× faster** Anvil/NBT writes, **-30.9%** PaperMC `save-all flush`); lock-free UTF-8 `ZipFile.getEntry()`, lock-free `STORED` (`<= 256 KB`, **6.56×** on Linux) & `DEFLATED` fast paths using POSIX `pread64` on Linux and `FILE_FLAG_OVERLAPPED` + `FlsAlloc` on Windows (**4.88×** 16T shared-JAR loading on Windows 11, **11.1 GB/s** on Linux). Stock `libzip/zlib` is preserved for `libjli` / `libsplashscreen`.
- **x86_64 AES-NI 8-Way Pipelined `AES/CFB8/NoPadding` C2 Intrinsic:** Accelerates Minecraft online-mode Netty packet encryption (~1.8×) and decryption (**~11–16×**).
- **Netty Direct UTF-8, NBT `DataInput`/`DataOutput` Direct Paths & CoreLib Speedups (`JDK-8310502`, `8310929`, `8312164`, `8322149`):** 8-byte SWAR ASCII fast paths for `DirectByteBuffer` & `StringCharBuffer` in `UTF_8.java` (**7.75×–16.9×** faster Netty packet codecs); exact-class direct `ByteArray` primitive fast paths in `DataInputStream`/`DataOutputStream` (**1.9–2.26×** faster NBT primitive I/O) plus Modified UTF-8 Latin1 fast paths; faster `UUID.toString()` (**+35%**), `Long.toString()` (**+29%**), and `ConcurrentHashMap` copy/presizing (**1.87×**).
- **DirectByteBuffer Overhaul (`Bits.java`, `DirectByteBuffer`, `unsafe.cpp`):**
  - Bootstrap-safe `@Contended` striped counters for `RESERVED_MEMORY` and `COUNT`.
  - Lazy zero-page OS allocation (`calloc` via `Unsafe.allocateMemoryZeroed`) for buffers `>= 128 KB` (**193× faster** 16 MB allocation on Windows).
  - `-XX:+DisableExplicitGC`-safe direct memory reclamation fallback preventing spurious `OutOfMemoryError: Direct buffer memory`.
- **C2-Inlinable Estrin `Math.atan2` / `atan` / `asin` / `acos`:** Compact (`< 325`-byte) Estrin minimax implementations in `Math.java` that C2 inlines automatically at default `FreqInlineSize` (**1.2–1.4×** faster than `StrictMath`, ≤ 2 ULP for `atan2` and ≤ 0.88 true ULP for `atan`/`asin`/`acos`, 0 monotonicity violations).

### 4. Windows & Linux OS Layer
- **Windows Native `WaitOnAddress` `WaitBarrier`, High-Resolution Timers & `PlatformParker`:** Replaces striped kernel semaphores with zero-handle `WaitOnAddress` / `WakeByAddressAll` (`-50.1%` safepoint p99 tail, `+75.7%` mutator throughput), fixes `ForceTimeHighResolution` (`DllMain` → `os::init_2()`), fixes `HighResolutionInterval` (`ms % 10` skip bug), adds 3-state atomic `PlatformParker` + lazy 0.5 ms `CREATE_WAITABLE_TIMER_HIGH_RESOLUTION`, 10 MHz integer QPC `javaTimeNanos()`, `-XX:+DisableWindowsEcoQoS`, and `UseAllWindowsProcessorGroups`.
- **Hybrid P-Core / E-Core GC Ergonomics & Linux Tuning:** Detects P-core counts via `GetSystemCpuSetInformation` (Windows) and `/sys/devices/cpu_core/cpus` (Linux 5.18+) to size `ParallelGCThreads` to performance cores under `StratumProfile`, tightens Linux `TimerSlack=1000` (1 µs), enables silent ergonomic THP on non-ZGC server heaps, and scales custom ClassLoader dictionaries (`107` → `2048`).

---

## Flag Reference

### New & Changed Default JVM Flags

| Flag | Stratum Default | Upstream JDK 21 Default | Platform | Description |
| :--- | :--- | :--- | :--- | :--- |
| `-XX:StratumProfile=<mode>` | `"off"` | *(new)* | All | Workload profile: `"off"`, `"client"`, or `"server"`. |
| `-Xlog:stratum` | *(off)* | *(new tag)* | All | Logs active Stratum profile summary at startup. |
| `-XX:+ReduceAllocationMerges` | `true` | *(JDK 22+)* | All (C2) | Scalar-replaces Phi-merged allocations (`BlockPos`/`Vec3`/`Optional`). |
| `-XX:+PostLoopEscapeAnalysis` | `true` | *(new)* | All (C2) | Bounded conditional 2nd EA pass after `optimize_loops()` and `PhaseCCP`. |
| `-XX:+MergeStores` | `true` *(diagnostic)* | *(JDK 23/24)* | All (C2) | Merges adjacent scalar stores into wider native & Big-Endian `bswap` stores. |
| `-XX:+UsePolymorphicSubtypeCheck` | `true` | *(new)* | All (C2) | Emits 2–3 way profiled klass guard cascade for polymorphic `instanceof`/`checkcast` (zero deopt loops). |
| `-XX:+UseCompactObjectHeaders` | `false` *(product, JEP 519)* | *(JDK 24/25)* | All (64-bit) | Shrinks object headers from 128-bit to 64-bit (-10–18% live heap). |
| `-XX:+UseObjectMonitorTable` | `false` *(auto ON w/ COH)* | *(JDK 24)* | All | Concurrent `oop -> ObjectMonitor*` table (`JDK-8315884`). |
| `-XX:ShenandoahGCMode=generational` | `satb` *(product, JEP 521)* | *(JDK 24/25)* | All | Enables Generational Shenandoah with `-XX:+UseShenandoahGC`. |
| `-XX:GuaranteedSafepointInterval` | `0` *(JDK-8325872)* | `1000` ms | All | Disables periodic 1 s housekeeping STW safepoints. |
| `-XX:LockingMode` | `2` (`LM_LIGHTWEIGHT`) | `1` (`LM_LEGACY`) | All | Enables Recursive Lightweight Locking by default (product flag). |
| `-XX:TypeProfileWidth` | `4` | `2` | All | Receiver types profiled per call/cast site (3–4 way poly inlining). |
| `-XX:+UseSystemMemoryBarrier` | `true` | `false` | Linux / Win | OS-assisted asymmetric safepoint barriers when supported. |
| `-XX:+ZGenerational` | `true` | `false` | All | Selects Generational ZGC automatically with `-XX:+UseZGC`. |
| `-XX:+DisableWindowsEcoQoS` | `true` | *(new)* | Windows | Opts JVM out of Windows 11 EcoQoS E-core throttling. |
| `-XX:+OptimizeFill` | `true` *(AVX2+)* | `false` *(pre-AVX512)* | x86_64 (C2) | Enables AVX2 `Arrays.fill` intrinsics without requiring AVX-512. |
| `-XX:+UseAllWindowsProcessorGroups` | `true` *(ergo Win11+)* | `false` | Windows | Enables scheduling across >64 logical CPUs. |

### `-XX:StratumProfile` Ergonomic Matrix

Applied in [stratumProfile.cpp](src/hotspot/share/runtime/stratumProfile.cpp) **only when still at default**:

| Category | Flag / Property | `client` | `server` | Notes |
| :--- | :--- | :--- | :--- | :--- |
| **GC** | `ExplicitGCInvokesConcurrent` | `true` | `true` | Prevents STW Full GC from explicit `System.gc()` calls. |
| **GC** | `AlwaysPreTouch` | `true` *(if `-Xms==-Xmx >= 2G`)* | `true` | Faults heap pages upfront (override with `-XX:-AlwaysPreTouch`). |
| **G1GC** | `MaxGCPauseMillis` / `G1ReservePercent` | `35` / `15` | `50` / `20` | Frame pacing vs 20 TPS tick budget + chunk headroom. |
| **G1GC** | `G1NewSizePercent` / `Max` / `IHOP` | `25` / `50` / `30` | `30` / `50` / `25` | Keeps Young steady; early concurrent marking (`AdaptiveIHOPInitialSamples=1`). |
| **G1GC** | `G1HeapRegionSize` | `4M` (`≥2G`), `8M` (`≥6G`), `16M` (`≥16G`) | Same | Prevents humongous chunk/Netty allocations. |
| **G1GC** | `MaxTenuringThreshold` / `SurvivorRatio` | `2` / `32` | `1` / `32` | Reduces survivor copy ping-pong (`TargetSurvivorRatio=90`). |
| **G1GC** | `G1MixedGCLiveThresholdPercent` / `CountTarget` | `90` / `4` | `90` / `4` | Plus `G1RSetUpdatingPauseTimePercent=5` (mutator refinement completely eliminated by JEP 522). |
| **GenZGC** | `ZAllocationSpikeTolerance` / `SoftMaxHeapSize` | `3.0` / `90%` | `3.0` / `90%` | Plus `ZUncommit=false` (`server`) or `ZUncommitDelay=1800` (`client`). |
| **GenShen** | `ShenandoahUncommit` / `Pacing` / `Spike` / `MinYoung` | `Delay=1800s` / `MaxDelay=2` / `10` / `30%` | `Uncommit=off` / `Pacing=off` / `10` / `30%` | Plus hybrid P-core `ConcGCThreads` & `CompactHeaders=on/off` log. |
| **TLAB** | `TLABWasteTargetPercent` / `RefillWasteFraction` / `Inc` | `2` / `24` / `16` | `2` / `24` / `16` | Keeps 16–64 KB chunk/lighting arrays in TLAB. |
| **CodeCache** | `ReservedCodeCacheSize` / `NonNMethod` | `512M` / `16M` | `512M` / `16M` | Plus `SweeperThreshold=25.0`, `DontCompileHugeMethods=false` (`InlineCacheBuffer` eliminated by `JDK-8322630`). |
| **C2 JIT** | `InlineSmallCode` / `MaxInlineLevel` / `FreqInlineSize` | `4000` / `20` / `450` | `4000` / `20` / `450` | Pierces Mixin/Codec wrappers (`LoopUnrollLimit=100`). |
| **C2 JIT** | `LoopStripMiningIter` / `ShortLoop` / `AutoBoxCacheMax` | `4096` / `256` / `2048` | `4096` / `256` / `4096` | Aligned to `16×16×16` chunk sections & `16×16` columns (`EliminateAllocationArraySizeLimit=128`). |
| **Compiler** | `CICompilerCount` | `clamp(cpus/3, 4, 6)` *(if `≥8` CPUs)* | *(default)* | Prevents JIT bursts from starving client render thread. |
| **Runtime** | `SymbolTableSize` / `StringTableSize` / `CLD Dict` | `131072` / `131072` / `2048` | `131072` / `262144` / `2048` | Sized for modded/plugin class graphs & NBT keys. |
| **OS & Props** | `ForceTimeHighResolution` (Win) / `TimerSlack` (Lin) | `true` / `1000` ns | `true` / `1000` ns | Plus Linux silent `UseTransparentHugePages` (non-ZGC `server`). |
| **OS & Props** | `jdk.nio.maxCachedBufferSize` / `MH.COMPILE_THRESHOLD` | `262144` / `20` | `262144` / `20` | Bounds off-heap cache & reduces DFU/Codec startup churn. |

---

## Building from Source

Reproducible build scripts live in [scripts/](scripts/) and automated GitHub Actions CI & tag releases are defined in [.github/workflows/stratum-release.yml](.github/workflows/stratum-release.yml).

> **Important Build Notes:**
> - **Linux `--with-zlib=bundled`:** Always configure Linux with `--with-zlib=bundled` so `libzip` compiles Stratum's vendored `zlib-ng 2.3.3` + `libdeflate v1.27` rather than system `zlib1g-dev`. Both `scripts/build-linux.sh` and CI enforce this automatically.
> - **PaperMC / Purpur / Folia `--without-version-pre`:** Both build scripts and CI pass `--without-version-pre` by default so `java.version` is GA-style (`21.0.14`) rather than `21.0.14-internal` (which PaperMC rejects by default).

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
  libx11-dev libxext-dev libxrandr-dev libxrender-dev libxt-dev libxtst-dev \
  openjdk-21-jdk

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
java -Xms2G -Xmx2G -XX:+UseG1GC -XX:StratumProfile=server -cp benchmarks HighLoadStressBench

# Noise-free isolated Google Cloud benchmarks (ephemeral VM auto-deleted on exit)
bash scripts/gcp-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --suite all --heaps "4G 8G"

# 5-tier progressive-load PaperMC 1.21.4 scaling benchmark (L1–L5 × 6 JVM/GC configs)
bash scripts/gcp-paper-scaling-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot
bash scripts/gcp-lto-pgo-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --paper-heap 8G
```
