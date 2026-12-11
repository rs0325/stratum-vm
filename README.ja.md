# Stratum VM

[English (README.md)](README.md) | **日本語**

**Stratum VM** は、Java 21 仕様への 100% 互換性を維持しながら、**Minecraft クライアント / 大型 MOD 環境**（Vanilla / Fabric / NeoForge）および **専用サーバー**（Paper / Purpur / Folia / Fabric）向けに特化させた **OpenJDK 21 LTS (`jdk-21.0.14`)** フォークです（**Windows x64 / Linux x64** 両対応）。

脆弱で長大な 30 個以上の JVM 起動フラグに頼る代わりに、HotSpot C2 JIT・G1 / Generational ZGC・ロック・OS タイマー / スケジューラ・SIMD 圧縮・AES-NI 暗号化・NBT シリアライズ・NIO DirectByteBuffer の各最適化と、たった 1 つのエルゴノミクスフラグ **`-XX:StratumProfile=client`** / **`-XX:StratumProfile=server`** を統合しています。

> マルチ環境・高負荷ベンチマーク＆耐性テスト全記録: **[docs/BENCHMARKS.md](docs/BENCHMARKS.md)**
> 上流 OpenJDK README・ライセンス: **[README.openjdk.md](README.openjdk.md)** · **[LICENSE](LICENSE)**

---

## 主なベンチマーク結果ハイライト

**AMD Ryzen 7 5700X (8C/16T)** 上の **Windows 11 x64**（vs Eclipse Temurin `21.0.12`）および **Ubuntu 24.04 Linux x64**（vs Ubuntu OpenJDK `21.0.13`）での実測結果：

| ワークロード | 標準 OpenJDK 21 | Stratum VM | 改善効果 |
| :--- | ---: | ---: | ---: |
| **高負荷 Paper 1.21.4 サーバー**（1,024 チャンク＋320 AI Mob＋`randomTickSpeed=60`, 2G〜8G） | 4.60〜5.91 mspt | **3.95〜4.53 mspt** | **MSPT 最大 -23.4%（TPS +30.2%）** |
| **Paper 1.21.4 G1GC 累計 / 最大 STW 停止**（2G〜8G, Win & Linux） | 487〜754 ms / 最大 60.6 ms | **286〜445 ms / 24.2〜36.1 ms** | **GC 時間 -34〜-43%・`GCLocker` 0 回** |
| **Paper 1.21.4 GenZGC STW 停止**（2G〜8G） | — | **p95 0.017〜0.025 ms** | **サブミリ秒停止・Allocation Stall 0 回** |
| **16 スレッド Anvil 32KB チャンク圧縮＋展開**（`zlib-ng` + `libdeflate`） | 85.8 MB/s (Win) / 108.8 (Lin) | **512.5 MB/s (Win) / 452.5 (Lin)** | **4.16×〜5.97× 高速化** |
| **16 スレッド Netty `AES/CFB8` 4KB 復号 / 暗号化**（8-way AES-NI Intrinsic） | 512.8 / 580.5 MB/s (Win) | **5,602.3 / 1,267.0 MB/s** | **復号 10.92× / 暗号化 2.18×** |
| **16 スレッド MC Tick 模擬**（4-Way 多態＋`ReduceAllocationMerges`＋`atan2`＋AVX2 可変シフト） | 226.1 Mops/s (`64 B/op`) | **549.3 Mops/s (`24 B/op`)** | **2.43× 高速化・ヒープ割当 -62.5%** |
| **16 スレッド `DirectByteBuffer` オフヒープ確保**（`@Contended`＋遅延 `calloc`） | 105.9 K/s (Win) / 98.3 K/s (Lin) | **467.8 K/s (Win) / 249.4 K/s (Lin)** | **2.54×〜4.42× 高速化** |
| **CPU 飽和負荷下 144Hz / 240Hz `parkNanos` ジッタ**（Windows 11） | 平均 +8.25 / +11.19 ms | **平均 +0.18 / +0.33 ms** | **フレーム遅延 34×〜46× 低減** |
| **G1 JNI Critical ピン留め耐性（`-Xmx256m`）**（JEP 423） | **OOM 墜落**（`GCLocker` 21〜66 回） | **100% 完走（`GCLocker` 0 回）** | **`GCLocker` 起因 OOM を根絶** |
| **`-XX:+DisableExplicitGC` Direct メモリ回収**（上限 32m で 160m 確保） | **OOM 墜落**（`exit 1`） | **100% 完走**（Win 9 ms / Lin 85 ms） | **Direct OOM 墜落を防止** |

2G / 4G / 8G ヒープ別の全計測表、Windows・Linux 横並び比較、トレードオフの解説、再現コマンドの詳細は **[docs/BENCHMARKS.md](docs/BENCHMARKS.md)** を参照してください。

---

## クイックスタート＆推奨起動フラグ

Unified Logging（`-Xlog:stratum`）を使うと、有効になったプロファイル設定を起動時に確認できます：

```bash
java -Xms4G -Xmx4G -XX:StratumProfile=server -Xlog:stratum -version
```

```text
[0.003s][info][stratum] Stratum VM profile 'server' active: GC=G1GC MaxHeap=4096M CodeCache=512M SystemMemoryBarrier=on
```

> **ユーザー指定オプションが常に優先されます:** `-XX:StratumProfile` の全設定は `FLAG_SET_ERGO_IF_DEFAULT`（または未設定 `-D` プロパティ判定）で適用されます。コマンドラインで明示的に指定した `-XX:` / `-D` オプションは一切上書きされません。

### Minecraft サーバー（Paper / Purpur / Folia / Fabric）

- **G1GC（4〜12 GB ヒープ、スループットと低停止時間のバランス重視）:**
  ```bash
  java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Generational ZGC（8+ GB ヒープ、サブミリ秒 GC 停止 — `-XX:+ZGenerational` は既定 ON）:**
  ```bash
  java -Xms12G -Xmx12G -XX:+UseZGC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
*(ヒント: 定常運転時のページフォルト回避よりもコールド起動時間を最優先したい場合は `-XX:-AlwaysPreTouch` を追加してください。)*

### Minecraft クライアント（Vanilla / Fabric / NeoForge / Modpack）

- **G1GC（4〜8 GB RAM、標準推奨）:**
  ```bash
  java -Xms4G -Xmx4G -XX:+UseG1GC -XX:StratumProfile=client ...
  ```
- **Generational ZGC（8+ GB RAM、大型 MOD 環境でのフレームタイム安定化）:**
  ```bash
  java -Xms6G -Xmx8G -XX:+UseZGC -XX:StratumProfile=client ...
  ```

---

## 主な最適化内容

### 1. C2 JIT コンパイラ
- **`ReduceAllocationMerges`（`-XX:+ReduceAllocationMerges`、既定 ON）:** OpenJDK 23u（`JDK-8287061`, `JDK-8316991`＋追従クラッシュ/正確性修正 16 件）をバックポート。`if/else`・nullable `Optional`・多段 `switch` の `Phi` ノードで合流する `BlockPos` / `Vec3` 等のオブジェクトをスカラー置換し、ヒープ確保を `0.00 B/op` へ削減。
- **3〜4 Way 多態インライン化＋`ciMethod*` 重複排除:** `TypeProfileWidth` のデフォルトを `2` → `4` へ引き上げ、同一 `ciMethod*` を継承する複数 `Klass*` を統合（`Block` / `BlockState` / `Entity` 階層でのメガモーフィック化を回避）。
- **SuperWord AVX2 可変ベクタシフト:** チャンクの `PalettedContainer` / `SimpleBitStorage` ビットアンパック等で使われる可変シフトループ（`vpsllvd`/`vpsrlvd`/`vpsravd`）を自動ベクトル化。
- **x86_64 メガモーフィック Itable 探索の 2× アンロール:** `macroAssembler_x86.cpp` の `L_scan_holder` ループを 2× アンロール（スロット 1 アクセス前の NULL 番兵チェックと `vtableStubs` サイズ予算を厳守）。
- **AMD Zen 4/5 AVX-512 閾値 0:** EVEX 対応 AMD CPU で `avx3_threshold() = 0` を設定（Intel Sapphire Rapids+ と同等化）。

### 2. ガベージコレクション＆ロック
- **JEP 423: G1 Region Pinning（OpenJDK 23u バックポート）:** `JDK-8318706`、スレッド別キャッシュ `JDK-8322484`（`G1RegionPinCache`）、`JDK-8323610` / `8329528` / `8325857` を移植。LWJGL / OpenGL / Netty / 大型 `Deflater` の JNI クリティカル配列（`GetPrimitiveArrayCritical`）でヒープ全体を止める `GCLocker` ストールと OOM を撤廃。
- **G1 Mutator Refinement 緩和（`StratumProfile` 有効時）:** ゲーム Tick / レンダースレッドが同期カード Refinement に乗っ取られるのを防ぐため、mutator 閾値を 4× 緊急上限へ緩和しつつ並行 Refinement スレッドを即座に起床。
- **Recursive Lightweight Locking（`-XX:LockingMode=2`、既定 ON）:** OpenJDK 23u（`JDK-8319797`, `8319799`, `8315880`, `8329757`, `8323724`）をバックポート。再帰 `synchronized` やロック中 `System.identityHashCode` での重い `ObjectMonitor` インフレートを回避（ロック中 `identityHashCode` **3.04× 高速化**）。
- **Generational ZGC デフォルト化＆バグ修正:** `-XX:+ZGenerational` を既定 `true` にし、`zDirector.cpp` の `0.0, 0.0` ハードコード不具合および `ZCollectedHeap::max_tlab_size()` の単位不整合を修正。
- **`UseSystemMemoryBarrier=true` 既定有効化:** Linux (`membarrier`) / Windows (`FlushProcessWriteBuffers`) の非対称セーフポイントバリアを有効化し、毎回の JNI 遷移に入る `lock addl` フェンスを除去。

### 3. 圧縮・暗号化・NBT・NIO・数学
- **`libzip` SIMD エンジン（`zlib-ng` 2.3.3＋`libdeflate` v1.27）:** `OPTIMIZATION := HIGHEST` でビルドし、AVX2 / AVX-512 実行時ディスパッチ・一括パケット/チャンク用の `libdeflate` ワンショット高速パス・`<= 128 KB` 配列のスタック/再利用スクラッチコピー（G1 ピン留め回避）を実装。`libjli` / `libsplashscreen` 用の既存 `libzip/zlib` は無変更で維持。
- **x86_64 AES-NI 8-Way パイプライン `AES/CFB8/NoPadding` C2 Intrinsic:** Minecraft オンラインモードの Netty パケット暗号化（~1.8×）および復号（**~11〜16×**）を高速化。
- **NBT `DataInputStream.readUTF` / `DataOutputStream.writeUTF` 高速化:** Modified UTF-8 仕様と `String` 不変性を完全維持した SIMD/SWAR Latin1 高速パス。
- **DirectByteBuffer 刷新（`Bits.java`, `DirectByteBuffer`, `unsafe.cpp`）:**
  - `RESERVED_MEMORY` / `COUNT` をブートストラップ安全な `@Contended` ストライプカウンタ化。
  - `>= 128 KB` の確保で NMT 追跡対応 `::calloc`（`Unsafe.allocateMemoryZeroed`）を使用し、事前の全ページゼロ化フォールトを省略（Windows で 16 MB 確保が **193× 高速化**）。
  - `-XX:+DisableExplicitGC` 指定時に Direct メモリ枯渇直前のみ内部回収を実行するフォールバックを追加し、擬似的な `OutOfMemoryError: Direct buffer memory` を防止。
- **C2 自動インライン化対応 Estrin `Math.atan2`:** デフォルト `FreqInlineSize=325` 未満に収まる単一除算・12 項 Estrin ミニマックス版を `Math.java` に実装（`StrictMath.atan2` 比 **1.35〜1.38× 高速化**、2 ULP 仕様準拠・半単調性検証済・非 FMA 環境でも劣化なし）。

### 4. Windows / Linux OS レイヤ
- **Windows 高分解能タイマー＆`PlatformParker` 刷新:** `ForceTimeHighResolution` 初期化タイミング修正（`DllMain` → `os::init_2()`）、`HighResolutionInterval` の `StackObj` 化と `Thread.sleep(50)` を壊す `ms % 10` バグ修正、3 状態アトミックユーザー空間 `PlatformParker` 高速パス＋遅延 0.5 ms `CREATE_WAITABLE_TIMER_HIGH_RESOLUTION`、`os::javaTimeNanos()` 10 MHz 整数 QPC 高速パス、Windows 11 EcoQoS 無効化（`-XX:+DisableWindowsEcoQoS` 既定 `true`）、Win11 / Server 2022+ での `UseAllWindowsProcessorGroups` 自動有効化。
- **Linux エルゴノミクス:** `StratumProfile` 有効時に `TimerSlack=1000` (1 µs) へ精密化、非 ZGC サーバーで警告なしの `UseTransparentHugePages` 要求、大型 Modpack 向けにカスタム ClassLoader 辞書サイズを `107` → `2048` へ拡張。

---

## フラグ一覧

### 新規・既定値変更された JVM フラグ

| フラグ | Stratum 既定値 | 上流 JDK 21 既定値 | 対象 OS | 説明 |
| :--- | :--- | :--- | :--- | :--- |
| `-XX:StratumProfile=<mode>` | `"off"` | *(新規)* | 全 OS | ワークロード別プロファイル（`"off"`, `"client"`, `"server"`） |
| `-Xlog:stratum` | *(off)* | *(新規タグ)* | 全 OS | 起動時に有効な Stratum プロファイル情報を出力 |
| `-XX:+ReduceAllocationMerges` | `true` | *(JDK 22+)* | 全 OS (C2) | `Phi` 合流オブジェクト（`BlockPos`/`Vec3`/`Optional`）のスカラー置換 |
| `-XX:LockingMode` | `2` (`LM_LIGHTWEIGHT`) | `1` (`LM_LEGACY`) | 全 OS | 再帰対応軽量ロックを既定有効化（product フラグ化） |
| `-XX:TypeProfileWidth` | `4` | `2` | 全 OS | 呼出地点あたりの記録型数（3〜4 way 多態インライン化と連動） |
| `-XX:+UseSystemMemoryBarrier` | `true` | `false` | Linux / Win | OS 支援の非対称セーフポイントバリアを有効化 |
| `-XX:+ZGenerational` | `true` | `false` | 全 OS | `-XX:+UseZGC` 指定時に Generational ZGC を自動選択 |
| `-XX:+DisableWindowsEcoQoS` | `true` | *(新規)* | Windows | Windows 11 EcoQoS による E コアスロットリングを無効化 |
| `-XX:+UseAllWindowsProcessorGroups` | `true` *(Win11+ 自動)* | `false` | Windows | 64 論理 CPU 超のマルチプロセッサグループを利用 |

### `-XX:StratumProfile` エルゴノミクス設定表

[stratumProfile.cpp](src/hotspot/share/runtime/stratumProfile.cpp) にて**未指定（デフォルト値）の項目のみ**へ適用されます：

| カテゴリ | フラグ / プロパティ | `client` | `server` | 備考 |
| :--- | :--- | :--- | :--- | :--- |
| **GC** | `ExplicitGCInvokesConcurrent` | `true` | `true` | 明示的 `System.gc()` による STW Full GC を防止 |
| **GC** | `AlwaysPreTouch` | `true` *(`-Xms==-Xmx >= 2G` 時)* | `true` | ヒープページを事前確保（`-XX:-AlwaysPreTouch` で解除可） |
| **G1GC** | `MaxGCPauseMillis` / `G1ReservePercent` | `35` / `15` | `50` / `20` | フレーム間隔 / 20 TPS 予算とチャンク生成余裕の確保 |
| **G1GC** | `G1NewSizePercent` / `Max` / `IHOP` | `25` / `50` / `30` | `30` / `50` / `25` | Young 安定化＋早期並行マーク開始（`AdaptiveIHOPInitialSamples=1`） |
| **G1GC** | `G1HeapRegionSize` | `4M` (`≥2G`), `8M` (`≥6G`), `16M` (`≥16G`) | 左に同じ | チャンク/Netty 配列の Humongous 化を防止 |
| **G1GC** | `MaxTenuringThreshold` / `SurvivorRatio` | `2` / `32` | `1` / `32` | Survivor コピー往復を削減（`TargetSurvivorRatio=90`） |
| **G1GC** | `G1MixedGCLiveThresholdPercent` / `CountTarget` | `90` / `4` | `90` / `4` | `G1RSetUpdatingPauseTimePercent=5` および 4× mutator refinement 緩和 |
| **GenZGC** | `ZAllocationSpikeTolerance` / `SoftMaxHeapSize` | `3.0` / `90%` | `3.0` / `90%` | `ZUncommit=false` (`server`) / `ZUncommitDelay=1800` (`client`) |
| **TLAB** | `TLABWasteTargetPercent` / `RefillWasteFraction` / `Inc` | `2` / `24` / `16` | `2` / `24` / `16` | 16〜64 KB チャンク/光配列を TLAB 内に収める |
| **CodeCache** | `ReservedCodeCacheSize` / `NonNMethod` / `ICBuffer` | `512M` / `16M` / `256K` | `512M` / `16M` / `256K` | `SweeperThreshold=25.0`, `DontCompileHugeMethods=false` |
| **C2 JIT** | `InlineSmallCode` / `MaxInlineLevel` / `FreqInlineSize` | `4000` / `20` / `450` | `4000` / `20` / `450` | Mixin / Codec ラッパー層を貫通（`LoopUnrollLimit=100`） |
| **C2 JIT** | `LoopStripMiningIter` / `ShortLoop` / `AutoBoxCacheMax` | `4096` / `256` / `2048` | `4096` / `256` / `4096` | `16×16×16` チャンク断面・`16×16` 列ループに整合 |
| **Compiler** | `CICompilerCount` | `clamp(cpus/3, 4, 6)` *(`≥8` CPU 時)* | *(default)* | クライアント描画スレッドと JIT の CPU 競合を抑制 |
| **Runtime** | `SymbolTableSize` / `StringTableSize` / `CLD Dict` | `131072` / `131072` / `2048` | `131072` / `262144` / `2048` | 大規模 MOD・プラグイン群と NBT キーに最適化 |
| **OS & Props** | `ForceTimeHighResolution` (Win) / `TimerSlack` (Lin) | `true` / `1000` ns | `true` / `1000` ns | Linux 非 ZGC `server` では静かに `UseTransparentHugePages` 要求 |
| **OS & Props** | `jdk.nio.maxCachedBufferSize` / `MH.COMPILE_THRESHOLD` | `262144` / `20` | `262144` / `20` | オフヒープキャッシュ肥大防止＆DFU/Codec 起動負荷低減 |

---

## ソースからのビルド

再現ビルドスクリプトは [scripts/](scripts/)、GitHub Actions CI およびタグリリースワークフローは [.github/workflows/stratum-release.yml](.github/workflows/stratum-release.yml) にあります。

> **ビルド時の重要ポイント:**
> - **Linux の `--with-zlib=bundled`:** Linux でシステム `zlib1g-dev` ではなく同梱 `zlib-ng 2.3.3`＋`libdeflate v1.27` を組み込むため、必ず `--with-zlib=bundled` を指定します（`scripts/build-linux.sh` と CI で自動強制・検証）。
> - **PaperMC / Purpur / Folia 互換 (`--without-version-pre`):** 両ビルドスクリプトと CI は既定で `--without-version-pre` を付与し、PaperMC が起動拒否する `-internal` なしの GA 形式バージョン（例: `21.0.14`）を生成します。

### Windows x64（Visual Studio 2022＋WSL2 / MSYS2 / Git Bash）

```bash
bash scripts/build-windows.sh
```

出力: `build/windows-x86_64-server-release/images/jdk/` および `dist/stratum-vm-<version>-windows-x64.zip`（+ `.sha256`）

### Linux x64（Ubuntu 24.04 / ネイティブ Linux または WSL2）

```bash
sudo apt-get update && sudo apt-get install -y \
  autoconf build-essential ccache file zip unzip \
  libasound2-dev libcups2-dev libfontconfig1-dev \
  libx11-dev libxext-dev libxrandr-dev libxrender-dev libxt-dev libxtst-dev \
  openjdk-21-jdk

bash scripts/build-linux.sh
```

出力: `build/linux-x86_64-server-release/images/jdk/` および `dist/stratum-vm-<version>-linux-x64.tar.gz`（+ `.sha256`）

### 同梱ベンチマークの実行

```bash
javac benchmarks/StratumBench.java benchmarks/HighLoadStressBench.java
java -XX:StratumProfile=server -cp benchmarks StratumBench
java -Xms2G -Xmx2G -XX:+UseG1GC -XX:StratumProfile=server -cp benchmarks HighLoadStressBench
```
