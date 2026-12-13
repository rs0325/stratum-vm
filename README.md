# Stratum VM

**English** | [日本語 (README.ja.md)](README.ja.md)

**Stratum VM** is a Minecraft-specialized fork of **OpenJDK 21 LTS (`jdk-21.0.14`)** engineered for both **Minecraft clients / modpacks** (Vanilla, Fabric, NeoForge) and **dedicated servers** (Paper, Purpur, Folia, Fabric) on **Windows x64** and **Linux x64**, while preserving 100% Java 21 specification compatibility.

Instead of relying on brittle 30-flag JVM startup scripts, Stratum VM combines HotSpot C2 JIT, G1 / Generational ZGC, locking, OS timer/scheduler, SIMD compression, AES-NI cryptography, NBT serialization, and NIO DirectByteBuffer improvements with a single ergonomic flag: **`-XX:StratumProfile=client`** or **`-XX:StratumProfile=server`**.

> Full multi-environment benchmark & torture-test data: **[docs/BENCHMARKS.md](docs/BENCHMARKS.md)**
> Upstream OpenJDK README & licensing: **[README.openjdk.md](README.openjdk.md)** · **[LICENSE](LICENSE)**

---

## Highlights at a Glance

Measured on **AMD Ryzen 7 5700X (8C/16T)** across **Windows 11 x64** (vs Eclipse Temurin `21.0.12`) and **Ubuntu 24.04 Linux x64** (vs Ubuntu OpenJDK `21.0.13`):

| Workload | Stock OpenJDK 21 | Stratum VM | Improvement |
| :--- | ---: | ---: | ---: |
| **Heavy Paper 1.21.4 Server** (1,024 chunks + 320 AI mobs + `randomTickSpeed=60`, 2G–8G) | 4.60–5.91 mspt | **3.95–4.53 mspt** | **up to -23.4% MSPT (+30.2% TPS)** |
| **Paper 1.21.4 G1GC Total / Max STW Pause** (2G–8G, Win & Linux) | 487–754 ms / up to 60.6 ms | **286–445 ms / 24.2–36.1 ms** | **-34% to -43% GC time, 0 `GCLocker`** |
| **Paper 1.21.4 GenZGC STW Pause** (2G–8G) | — | **0.017–0.025 ms p95** | **Sub-millisecond, 0 alloc stalls** |
| **16T Anvil 32KB Chunk Compression Round-Trip** (`zlib-ng` + `libdeflate`) | 85.8 MB/s (Win) / 108.8 (Lin) | **512.5 MB/s (Win) / 452.5 (Lin)** | **4.16× – 5.97× faster** |
| **16T Netty `AES/CFB8` 4KB Decrypt / Encrypt** (8-way AES-NI intrinsic) | 512.8 / 580.5 MB/s (Win) | **5,602.3 / 1,267.0 MB/s** | **10.92× Dec / 2.18× Enc** |
| **16T MC Tick Sim** (4-Way Poly + `ReduceAllocationMerges` + `atan2` + AVX2 VarShift) | 226.1 Mops/s (`64 B/op`) | **549.3 Mops/s (`24 B/op`)** | **2.43× faster, -62.5% alloc** |
| **16T `DirectByteBuffer` Off-Heap Churn** (`@Contended` + lazy `calloc`) | 105.9 K/s (Win) / 98.3 K/s (Lin) | **467.8 K/s (Win) / 249.4 K/s (Lin)** | **2.54× – 4.42× faster** |
| **144 Hz / 240 Hz `parkNanos` Under CPU Load** (Windows 11) | +8.25 / +11.19 ms avg | **+0.18 / +0.33 ms avg** | **34× – 46× lower frame jitter** |
| **Isolated GCP Zen 4 Paper 1.21.4 8G Tier D4 (JEP 522, `--lto --pgo`)** | 9.08 mspt / 188.8 ms max GC / 0.119 ms merge / 115 SP | **8.11–8.50 mspt / `36.8–38.3 ms` max GC / `0.036 ms` merge / `19` SP (`+COH`)** | **-80.5% max GC, -70% `Merge Heap Roots`, -83.5% SP, `7.99 s` boot** |
| **5-Tier Paper 1.21.4 Scaling (`L1` 1k → `L5` 6.4k chunks, 5.7k entities, 1.5k hoppers)** | `459 ms` L3 G1 freeze / `62` L5 ZGC stalls (`13.8 s`) / `6.52 s` L5 save | **`148 ms` L3 G1 (-68%) / `0` GenShen stalls (`0.54 ms` max) / `3.94 s` L5 save** | **-66% to -82% G1 `Merge Roots`, -85.5% ZGC stalls, -40% `save-all`, 0 `ICBufferFull`** |
| **JEP 522 8T Cross-Region G1 Write Barriers (`Field` / `Array` / `ArrayCopy`)** | 1,744 / 2,006 / 15,742 M/s | **2,758 / 3,360 / 32,648 M/s (COH)** | **+58% / +68% / 2.07× vs Temurin (+40%–73% vs pre-JEP 522)** |
| **JEP 475 + 522 C2 Compile Speed & Barrier Code Size (`-XX:+CITime`)** | 36.0 KB/s / 69.2 KB (D3) | **61.1 KB/s / 55.7–56.1 KB** | **+69.6% C2 compile speed, -19.0% to -19.4% smaller C2 code** |
| **JDK 25 G1 Old Shared `G1CardSet` Per-Region RSet RAM (`-Xmx1G`)** | 344 KB steady (347 KB peak) | **1.6 KB steady (20 KB peak, `0 B` free)** | **-94.3% peak / -99.5% steady per-region RSet RAM, -14.3% time** |
| **Windows 11 x64 Native `simdsort.dll` (`int`/`float[100k]` & `parallelSort`)** | 5.83 / 5.32 / 3.72 ms | **0.88–1.14 / 1.11 / 1.63 ms** | **5.1×–6.6× `int`, 4.79× `float`, 2.28× `parallelSort` on Windows** |
| **Isolated GCP Zen 4 Paper 1.21.4 8G Tier D3 (`--lto --pgo`)** | 121 SP (52 `ICBufferFull`) / 1.50 s save / 567 ms GC | **21 SP (`0` `ICBufferFull`) / `0.99 s` save / `0.31 ms` GenZGC+COH GC** | **-82.6% safepoints, -34–36% save, -99.95% GC** |
| **Zen 4 AVX-512 SIMD `Arrays.sort` (`int`/`long`/`double[100k]`)** | 5.63 / 5.37 / 6.83 ms | **0.83 / 1.29 / 1.34 ms** | **4.16× – 6.78× faster sorting** |
| **AVX2 `String.indexOf` / `arrays_hashcode` 8–31 / `MergeStores` BE** | 420–830 ns / 4.5–15.1 ns / 3.34 GB/s | **135–267 ns / 3.05–7.04 ns / 4.70 GB/s** | **3.1× indexOf / 2.4× short hash / +41% BE writes** |
| **VEX-256 `VPCLMULQDQ` CRC32 (`UseAVX=2`) & Poly C2 `checkcast`** | 12.6–13.6 GB/s / 3.50 ns | **23.8–36.5 GB/s (Zen 4 / Win11) / 1.31 ns** | **2.0×–2.8× AVX2 CRC32 / 2.67× multi-iface cast** |
| **C2 `Reference.clear` / 8T Secondary Supers / `Unsafe.setMemory`** | 15.1–17.8 ns / 8.48 ns / 11.75 ns | **0.49–1.72 ns / 2.68 ns / 3.13 ns** | **10–31× clear / 3.16× 8T supers / 3.75× setMem** |
| **Isolated GCP Zen 4 Paper 1.21.4 8G Tier D1+D2 (`--lto --pgo`)** | 8.50 s / 1.49 s save / 61.0 MB CC / 588 ms GC | **8.09 s (`7.04 s` Done) / 1.03 s save / 49.5 MB CC / `2.45 ms` GenShen GC** | **-30.6% CodeCache vs v0.3, -30.9% save, -99.58% GC** |
| **Staged `libdeflate` 32 KB Anvil / 64 KB NBT Streams** (Win & GCP) | 60.8–74.4 / 48.1–59.0 MB/s | **157.4–167.2 / 141.0–161.5 MB/s** | **2.12× – 3.36× faster chunk/NBT writes** |
| **Netty `DirectByteBuffer` SWAR UTF-8 Decode / Encode** (Win & GCP) | 0.48–0.50 / 0.22–0.29 GB/s | **3.72–4.70 / 3.72–4.55 GB/s** | **7.75× – 16.9× faster Direct UTF-8** |
| **16T Shared-JAR `STORED` / Win `OVERLAPPED` `DEFLATED`** | 969.5 (Lin) / 366.2 MB/s (Win) | **5,388.5 (Lin) / 1,785.8–7,735.1 MB/s (Win)** | **5.56× `STORED` / 4.88× Win `OVERLAPPED`** |
| **NBT `DataInputStream` Direct Fast Paths & C2 `If-MinMax` Clamp** | 18.76–19.26 ns / 252.1 ms | **8.31–8.58 ns / 40.09 ms** | **2.25× NBT reads / 6.29× clamp SIMD** |
| **Isolated GCP Zen 4 Paper 1.21.4 8G Tier C (`--lto --pgo`)** | 7.91 mspt / 583 ms GC / 34.1 KB/s C2 | **7.14 mspt (G1) / `64 µs` avg (GenShen+COH) / 58.8 KB/s C2** | **-9.7% MSPT, -99.65% GC, +72.7% C2** |
| **Isolated GCP Zen 4 Paper 1.21.4 8G GenShenandoah (JEP 404)** | 7.08 mspt / 195.9 ms max GC | **6.79 mspt (`5.3 ms` 10s) / 0.79 ms max** | **Fastest MSPT (-11.7% 10s), -99.5% GC time** |
| **JEP 450 Compact Object Headers (`+UseCompactObjectHeaders`)** | 66.6 MB (2M objs) / 19–25 G1 GCs | **56.9–59.5 MB / 15–20 G1 GCs / `0.32 ms` GenShen max** | **-10–18% heap, -21% GCs, +50% locked idHash** |
| **Isolated GCP Zen 4 Paper 1.21.4 8G G1 (JEP 475 Late Barriers)** | 7.30 mspt / 184.5 ms max GC | **6.86 mspt / 39.4 ms max GC** | **-6.0% MSPT (-29.4% tail), +12.8% C2 speed** |
| **JEP 475 G1 Late-Barrier C2 Warmup & Ref-Store Throughput** | 60.6 ms / 761–872 M/s | **36.9–45.9 ms / 938–1,276 M/s** | **-26–36% warmup, +32–34% C2, +24–46% stores** |
| **Isolated GCP Zen 4 (`c3d-standard-8`) Paper 1.21.4 8G G1 (`--lto --pgo`)** | 7.79 mspt / 200.8 ms max GC | **7.18 mspt / 45.9 ms max GC** | **-7.8% MSPT, -65.1% GC sum (<50 ms!)** |
| **Isolated GCP Zen 4 Paper 1.21.4 8G GenZGC (`--lto --pgo`)** | 9.09 mspt / 1.52 s chunk save | **8.29 mspt (11 µs max) / 1.08 s** | **-8.8% MSPT (-24.7% 10s), -28.9% save** |
| **Isolated GCP Zen 4 8T Anvil Chunk / AES-CFB8 Decrypt** | 48.0 / 323.1 MB/s | **326.0 / 2,451.7 MB/s** | **6.79× Chunk / 7.59× AES Dec** |
| **500-Entry Shared Mod JAR 16T Loading** (Lock-Free `ZipFile` + POSIX `pread64`) | 747.1 MB/s | **11,109.9 MB/s (Lin) / 11,756.5 (Win Multi)** | **14.87× faster (7.63× scaling)** |
| **Post-Loop / PhaseCCP C2 Escape Analysis** (`-XX:+PostLoopEscapeAnalysis`) | 80–1,536 B/op (33–150 ns) | **`0.00 B/op` (0.86–58.4 ns)** | **-100% alloc, up to 38.7× faster** |
| **GZIP 64 KB NBT Streaming** (8 KB default buffers + batched header/trailer) | 196.4 MB/s (512 B) | **425.1 MB/s (Win) / 710.7 (Lin)** | **1.94×+ faster `.dat`/`.mca` streams** |
| **Windows `WaitOnAddress` Safepoint Storm p99 / Mutator Work** | 3,026.9 µs / 13.97M loops | **1,510.1 µs / 24.55M loops** | **-50.1% p99 tail, +75.7% work** |
| **16T Contended `ObjectMonitor` (`TrySpin` SMT Backoff, Win)** | 32.77 M ops/s | **49.69 M ops/s** | **+51.6% contended throughput** |
| **AVX2 `Arrays.fill` (`OptimizeFill=true` default)** | 7.95–17.6 GB/s | **32.4–121.3 GB/s** | **3.4× – 6.9× faster chunk clears** |
| **G1 JNI Critical Pinning Torture (`-Xmx256m`)** (JEP 423) | **OOM crash** (21–66 `GCLocker` GCs) | **100% PASS (`0` `GCLocker` GCs)** | **Eliminates GCLocker OOMs** |
| **`-XX:+DisableExplicitGC` Direct Memory Reclaim** (`32m` limit, `160m` alloc) | **OOM crash** (`exit 1`) | **100% PASS** (`9 ms` Win / `85 ms` Lin) | **Prevents spurious Direct OOMs** |

See **[docs/BENCHMARKS.md](docs/BENCHMARKS.md)** for full tables across 2G / 4G / 8G heaps, Windows & Linux side-by-side results, trade-off notes, and reproduction steps.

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
