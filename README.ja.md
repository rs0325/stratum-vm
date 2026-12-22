# Stratum VM 25

[English (README.md)](README.md) | **日本語**

**Stratum VM 25** は、Java 25 仕様への 100% 互換性を維持しながら、**Minecraft クライアント / 大型 MOD 環境**（Vanilla / Fabric / NeoForge）および **専用サーバー**（Paper / Purpur / Folia / Fabric）向けに特化させた **OpenJDK 25 LTS（`jdk-25.0.6`, `stratum-25` ブランチ）** フォークです（**Windows x64 / Linux x64** 両対応）。

脆弱で長大な 30 個以上の JVM 起動フラグに頼る代わりに、OpenJDK 25 標準機能（JEP 514/515 AOTCache、JEP 519 Compact Object Headers、JEP 521 Generational Shenandoah、Generational ZGC）と、Stratum 独自の HotSpot C2 JIT・OpenJDK 26 JEP 522 G1 デュアルカードテーブルバックポート・ロック・OS タイマー / スケジューラ・SIMD 圧縮・AES-NI 暗号化・NBT シリアライズ・NIO DirectByteBuffer の各最適化を、たった 1 つのエルゴノミクスフラグ **`-XX:StratumProfile=client`** / **`-XX:StratumProfile=server`** に統合しています。

> **ブランチ・リリース方針:** 本ブランチ `stratum-25` は **OpenJDK 25.0.6 LTS** ベースとして、デフォルトブランチ `stratum-21`（OpenJDK 21 LTS）と並列共存します。本ブランチのリリースには SemVer **`v25.x.y`** タグを使用しています — 最新リリース: **[`v25.0.0`](https://github.com/rs0325/stratum-vm/releases/tag/v25.0.0)**。
>
> Stratum VM 25 ベンチマーク＆検証全記録: **[docs/BENCHMARKS.ja.md](docs/BENCHMARKS.ja.md)** · [English (docs/BENCHMARKS.md)](docs/BENCHMARKS.md)
> 上流 OpenJDK README・ライセンス: **[README.openjdk.md](README.openjdk.md)** · **[LICENSE](LICENSE)**

---

## Stratum VM 25 ベンチマーク結果ハイライト

**Stratum VM 25**（`stratum-25` 統合コミット `e61da13906`, GCC `--lto --pgo` / `--lto`）と **Eclipse Temurin `25.0.5.1+2-LTS`** を、Google Cloud 隔離環境（`c3d-standard-8` Spot, AMD EPYC 9B14 Genoa Zen 4, 8 vCPU, 31 GiB RAM, Ubuntu 24.04.5 LTS, Linux `7.0.0-1021-gcp`）で計測した結果：

| ワークロード（`stratum-25`, GCP Zen 4） | Temurin `25.0.5.1+2-LTS` | **Stratum VM 25** | 改善効果 |
| :--- | ---: | ---: | ---: |
| **Paper 1.21.4 L1 標準高負荷**（`1,024` ch・`8G`） | Sprint `6.72 ms` (`148 TPS`) / 最大 GC `80.71 ms` | **Sprint `4.42 ms` (`226 TPS`, `G1+COH`) / 最大 GC `30.85 ms`** | **Sprint MSPT -34.2%・最大 GC -61.8%・GC 累計 -45.5%** |
| **Paper 1.21.4 L2 混雑 SMP**（`2,304` ch・ホッパー `256`） | Sprint `18.31 ms` (`54 TPS`) / 保存 `2.76 s` | **Sprint `13.33 ms` (`75 TPS`, `G1`) / 保存 `1.83 s`** | **Sprint MSPT -27.2%・保存 -33.7%・GC 累計 -47.0%（`G1+COH`）** |
| **Paper 1.21.4 L3 ピーク SMP**（`4,096` ch・ホッパー `512`） | Sprint `33.80 ms` / 保存 `4.14 s` / GC 累計 `984.29 ms` | **Sprint `30.64 ms` (`G1+COH`) / 保存 `2.67 s` / GC 累計 `579.53 ms` (`G1`)** | **Sprint MSPT -9.3%・保存 -35.5%・GC 累計 -41.1%** |
| **Paper 1.21.4 L5 極限**（`6,400` ch・ホッパー `1,536`） | 保存 `6.22 s` / ZGC 停滞 `91` 回 (`14.42 s`) / ヒープ `2,966 MB` | **保存 `4.01 s` (`G1`) / ZGC 停滞 `7` 回 (`GenZGC+COH`) / `0` 回 (`GenShen+COH`)** | **保存 -35.5%・ZGC 停滞 -92.3%（ヒープ -45.1%）・GenShen 停滞 -100%** |
| **Paper 1.21.4 G1 `Merge Heap Roots`（`L1` → `L5`）** | `0.070` → `0.302 ms` | **`0.038` → `0.051 ms`**（`G1+COH`, JEP 522） | **-45.7%〜-83.1%（最大 5.92× 高速化）** |
| **Paper 1.21.4 JEP 514/515 `AOTCache` 起動（`L1`, `8G`）** | 訓練 `8.50 s` (`G1`) / `8.24 s` (`G1+COH`) | **適用後 `5.94 s` (`G1`) / `5.91 s` (`G1+COH`)** | **起動時間 -30.1%（`G1`）/ -28.3%（`G1+COH`）** |
| **8T Anvil 32KB チャンク圧縮＋展開**（`HighLoadStressBench` G1） | `47.8 MB/s` | **`324.1 MB/s` (`std`) / `320.1 MB/s` (`--lto`)** | **6.78× 高速化** |
| **8T Netty `AES/CFB8` 4KB 暗号化 / 復号**（`G1` / `ZGC`） | `315.3 / 322.2` (`G1`) · `237.2 / 321.9 MB/s` (`ZGC`) | **`493.6 / 2,442.2` (`G1 --lto`) · `487.1 / 2,466.0 MB/s` (`ZGC --lto --pgo`)** | **暗号化 1.57×〜2.05× / 復号 7.58×〜7.66×** |
| **8T MC Tick 模擬（`Poly+RAM+atan2`）＆`DirectByteBuffer` Churn** | `180.74 Mops/s` (`64 B/op`) / `210.3 K/s` (`G1`) | **`294.59 Mops/s` (`24 B/op`) / `520.7 K/s` (`G1 --lto`)** | **Tick 1.63×（割当 -62.5%）/ DBB 2.48×** |
| **1T `StratumBench` `libzip` 圧縮/展開＆NBT `readUTF`** | `68.7 / 622.4 MB/s` · `17.09 M/s` | **`166.5 / 1,340.3 MB/s` · `45.41 M/s` (`std`)** | **圧縮 2.42× / 展開 2.15× / NBT 2.66×** |
| **8T 負荷下タイマージッタ（`20TPS` / `144Hz` / `240Hz`）** | `+0.10 / +0.08 / +0.07 ms` (`G1`) | **`+0.04 / +0.03 / +0.02 ms`** | **2.5×〜3.5× 安定化** |

5 段階スケーリング全表、Standard vs `--lto` vs `--lto --pgo` A/B 比較、トレードオフの整理、GitHub Actions CI（Linux x64 / Windows x64）検証結果および再現手順の詳細は **[docs/BENCHMARKS.ja.md](docs/BENCHMARKS.ja.md)** を参照してください。

---

## クイックスタート＆推奨起動フラグ

Unified Logging（`-Xlog:stratum`）を使うと、有効になったプロファイル設定を起動時に確認できます：

```bash
java -Xms4G -Xmx4G -XX:StratumProfile=server -Xlog:stratum -version
```

```text
[0.003s][info][stratum] Stratum VM profile 'server' active: GC=G1GC MaxHeap=4096M CodeCache=512M CompactHeaders=off SystemMemoryBarrier=on
```

> **ユーザー指定オプションが常に優先されます:** `-XX:StratumProfile` の全設定は `FLAG_SET_ERGO_IF_DEFAULT`（または未設定 `-D` プロパティ判定）で適用されます。コマンドラインで明示的に指定した `-XX:` / `-D` オプションは一切上書きされません。

### Minecraft サーバー（Paper / Purpur / Folia / Fabric）

- **G1GC（4〜12 GB ヒープ、総合スループット・保存速度重視、JEP 522 デュアルカードテーブル搭載）:**
  ```bash
  java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Generational ZGC（8+ GB ヒープ、マイクロ秒級 GC 停止 — JDK 25 では世代別 ZGC が標準・唯一のモード）:**
  ```bash
  java -Xms12G -Xmx12G -XX:+UseZGC -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **Generational Shenandoah（4〜12 GB ヒープ、JEP 521 プロダクトフラグ — サブミリ秒停止＆極限過負荷でも Allocation Stall ゼロ）:**
  ```bash
  java -Xms8G -Xmx8G -XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **オプション: Compact Object Headers（JEP 519 プロダクトフラグ、G1 / GenZGC / GenShenandoah いずれにも併用可）:**
  ```bash
  # 上記コマンドに追加（-XX:+UnlockExperimentalVMOptions 不要）:
  -XX:+UseCompactObjectHeaders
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

### JDK 21 → JDK 25 移行時の注意点

Stratum VM 21（または OpenJDK 21）の起動スクリプトから移行する際は以下を確認してください：
- **`-XX:+ZGenerational` は JDK 25 で廃止済み（obsolete）:** OpenJDK 25 では世代別 ZGC が唯一の ZGC 実装です。起動オプションから `-XX:+ZGenerational` を削除し、`-XX:+UseZGC` を直接指定してください。
- **`-XX:+UseCompactObjectHeaders`（JEP 519）・`-XX:ShenandoahGCMode=generational`（JEP 521）の product 化:** いずれも `-XX:+UnlockExperimentalVMOptions` なしで指定できます。
- **`-XX:G1UpdateBufferSize`・`-XX:+DeferInitialCardMark` の JEP 522 廃止互換:** OpenJDK 26 JEP 522 のバックポートにより旧ダーティカードキュー系フラグは廃止されていますが、既存スクリプト互換のため警告を出力して無視する動作（起動失敗しない）を維持しています。

---

## JEP 514/515 `AOTCache` 利用ガイド

OpenJDK 25 の **JEP 514（AOT コマンドラインエルゴノミクス）** および **JEP 515（AOT メソッドプロファイリング）** により、1 ステップの訓練実行で Minecraft サーバーのコールド起動を大幅に短縮できます：

1. **ステップ 1 — 1 ステップ訓練実行（`-XX:AOTCacheOutput=...`）:**
   `-XX:AOTCacheOutput=paper.aot` を付けて起動し、`Done (...)!` 後に `stop` で正常終了します：
   ```bash
   java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server \
     -XX:AOTCacheOutput=paper.aot -jar paper.jar --nogui
   ```
2. **ステップ 2 — 本番適用（`-XX:AOTCache=...`）:**
   生成した `paper.aot` を同じ GC・フラグ構成で読み込みます：
   ```bash
   java -Xms8G -Xmx8G -XX:+UseG1GC -XX:StratumProfile=server \
     -XX:AOTCache=paper.aot -jar paper.jar --nogui
   ```

> **利用上の制約と検証済み範囲:**
> - **JAR クラスパス必須（非空ディレクトリ不可）:** JEP 514/515 `AOTCache` は `-jar paper.jar` または `-cp app.jar` のような JAR クラスパスが必須です。クラスファイルを含む非空ディレクトリを `-cp` に指定するとキャッシュ生成・読込が拒否されます。
> - **通常 / COH 両対応（フラグ一致必須）:** 訓練時と本番時で GC および `-XX:+UseCompactObjectHeaders` の有無を一致させてください（通常用と COH 用で別ファイルを作成します）。
> - **検証済み範囲:** GitHub Actions CI（`StratumProfile=server`, Linux x64 / Windows x64, 通常・COH）および GCP Zen 4 実測 PaperMC 1.21.4（`8G` ヒープ, `L1` ワールド）で動作確認済みです：
>   - `Stratum G1`: **`8.50 s` → `5.94 s`（`-30.1%`）**
>   - `Stratum G1 + COH`: **`8.24 s` → `5.91 s`（`-28.3%`）**
>   - 上記以外の GC・フラグ組み合わせ（GenZGC / GenShenandoah と AOTCache の併用など）は本レポートでは未計測のため動作保証の対象外としています。

---

## 主な最適化内容（OpenJDK 25.0.6 LTS 上の Waves 0〜3）

Stratum VM 25 は、上流で標準実装済みの **JEP 514/515（`AOTCache`）**・**JEP 519（`UseCompactObjectHeaders`）**・**JEP 521（Generational Shenandoah）**・**JEP 475（G1 遅延バリア展開）**・**JEP 423（G1 Region Pinning）**・**ICStubs 撤廃**・**`MergeStores`（Big-Endian `ReverseBytes` 含む）**・**`JDK-8360271`** を土台とし、Waves 0〜3 の Minecraft 特化最適化を統合しています：

### 1. エルゴノミクス・OS レイヤ・ロック（Wave 0〜1）
- **`-XX:StratumProfile=client|server`＆`-Xlog:stratum`:** G1 / GenZGC / GenShenandoah・TLAB・CodeCache・C2 JIT・Symbol/String テーブル・OS タイマー・NIO / MethodHandle プロパティを一括最適化するプロファイル（`FLAG_SET_ERGO_IF_DEFAULT` により明示フラグが常に優先）。
- **Windows ネイティブ `WaitOnAddress` `WaitBarrier`:** 従来のストライプカーネルセマフォをハンドル不要の `WaitOnAddress` / `WakeByAddressAll` へ置換し、セーフポイント末尾遅延を抑制。
- **Hybrid P コア / E コア検出:** Windows (`GetSystemCpuSetInformation`) および Linux 5.18+ (`/sys/devices/cpu_core/cpus`) で P コア数を自動検出し、`StratumProfile` 有効時の `ParallelGCThreads`（および Shenandoah `ConcGCThreads`）を P コア基準でサイジング。Windows 11 向け `-XX:+DisableWindowsEcoQoS` および `UseAllWindowsProcessorGroups` 自動有効化も搭載。
- **`ObjectMonitor::TrySpin` SMT バックオフ＆`UseSystemMemoryBarrier=true`:** `TrySpin` 内の `SpinPause()` を調整して SMT 競合を緩和し、Linux (`membarrier`) / Windows (`FlushProcessWriteBuffers`) の非対称セーフポイントバリアを既定有効化して JNI 遷移時の `lock addl` フェンスを除去。

### 2. 圧縮・暗号化・NBT・NIO・数学（Wave 1〜2）
- **`libzip` SIMD エンジン（`zlib-ng 2.3.3`＋`libdeflate v1.27`）・ロックフリー `ZipFile`＆8 KB ストリーム:** Linux/Windows ともに `--with-zlib=bundled` でビルド。遅延 `zlib-ng` 初期化、レベル別 `libdeflate` プール、`<= 256 KB` ステージング `libdeflate` ストリーム圧縮、8 KB 既定ストリームバッファ（`DeflaterOutputStream`/`GZIPOutputStream`/`ZipOutputStream`）を統合。さらに Linux (`pread64`) / Windows (`FILE_FLAG_OVERLAPPED` + `FlsAlloc`) 両対応のロックフリー `ZipFile` を実装。
- **両 OS 対応 `libsimdsort`（Linux x64 / Windows x64）:** `src/java.base/share/native/libsimdsort/` に統合し、`libsimdsort.so`（Linux）および `simdsort.dll`（Windows, TU 単位 `-arch:AVX2`/`-arch:AVX512`）の両方を同梱。AMD Zen 3/4/5 有効化・レジスタ間 AVX-512 圧縮命令対応に加え、CI で AVX2 オブジェクトへの EVEX 命令混入ゼロを検証。
- **VEX-256 `VPCLMULQDQ` CRC32 / CRC32C:** Intel 12〜15 世代 / Core Ultra 等の AVX2 専用 CPU 向け 8×YMM VEX-256 `VPCLMULQDQ` パスを追加（`-XX:UseAVX=2` で CI 検証済み）。
- **x86_64 AES-NI 8-Way パイプライン `AES/CFB8/NoPadding` C2 Intrinsic:** Minecraft オンラインモードの Netty パケット暗号化（**1.46×〜2.05×**）および復号（**7.58×〜14.17×**）を高速化（`-XX:-UseAESIntrinsics` とのビット一致を CI 検証済み）。
- **DirectByteBuffer 最適化:** `@Contended` ストライプ `RESERVED_MEMORY`/`COUNT` カウンタ、`>= 128 KB` 確保時の遅延ゼロページ `calloc`（`Unsafe.allocateMemoryZeroed`）、および `-XX:+DisableExplicitGC` 指定時のダイレクトメモリ回収フォールバックを搭載。
- **`UTF_8` Direct SWAR・NBT `DataIO`・Estrin `Math`:** `UTF_8.java` の `DirectByteBuffer`/`StringCharBuffer` 向け 8-byte SWAR ASCII 高速パス、`DataInputStream`/`DataOutputStream` の直接 `ByteArray` プリミティブ＆Modified UTF-8 高速パス（1T `readUTF` **2.66×**）、C2 自動インライン化対応（`< 325` バイト）の Estrin ミニマックス `Math.atan2`/`atan`/`asin`/`acos` を実装。

### 3. C2 JIT＆OpenJDK 26 JEP 522 G1 バックポート（Wave 2〜3）
- **C2 3〜4 Way 多相インライン化（`TypeProfileWidth=4`）・多相 Subtype 検査・SuperWord AVX2 可変シフト:** `TypeProfileWidth` の既定値を `2` → `4` に引き上げ `ciMethod*` 重複排除を適用。デ最適化ループなしの `-XX:+UsePolymorphicSubtypeCheck`、およびチャンク `PalettedContainer` 向け SuperWord AVX2 可変シフト（`vpsllvd`/`vpsrlvd`/`vpsravd`）自動ベクトル化を搭載。
- **x86_64 2× アンロール Itable 探索＆16 MB 非テンポラル `arraycopy`:** `L_scan_holder` の安全な 2× アンロール、L3 常駐帯域を維持する `16 MB` 非テンポラル `arraycopy` 閾値調整、および AVX2 以上での `-XX:+OptimizeFill` 既定有効化を統合。
- **C2 `PostLoopEscapeAnalysis`（`-XX:+PostLoopEscapeAnalysis`, 既定 ON）:** `optimize_loops()` および `PhaseCCP` 後に条件付き有界第 2 回 Escape Analysis パスを実行し、ループ展開・Unswitch・CCP 後に確定する一時配列確保をスカラー置換。
- **OpenJDK 26 JEP 522 バックポート＋CardSet / G1 修正 6 件:** デュアルカードテーブル（`_card_table`＋`_refinement_table`）とロックフリー事後書込バリアを G1GC へ移植し、CardSet / G1 安定化・メモリ修正 6 件を統合。Mutator の同期 Refinement ストールを排除し、PaperMC G1 `Merge Heap Roots` を **-45.7%〜-83.1%**、STW GC 累計停止時間を `L1`〜`L5` 全域で **-31.8%〜-47.0%** 削減。

---

## フラグ一覧（JDK 25）

### Stratum VM 25 新規・既定値変更・主要プロダクトフラグ

HotSpot 実装（`globals.hpp`, `c2_globals.hpp`, `globals_windows.hpp`, `shenandoah_globals.hpp`, `vm_version_x86.cpp`, `arguments.cpp`）と 100% 照合済み：

| フラグ | Stratum 25 既定値 | 上流 JDK 25 既定値 | 対象 OS | 説明 |
| :--- | :--- | :--- | :--- | :--- |
| `-XX:StratumProfile=<mode>` | `"off"` *（product）* | *（新規）* | 全 OS | ワークロード別プロファイル（`"off"`, `"client"`, `"server"`） |
| `-Xlog:stratum` | *（off）* | *（新規タグ）* | 全 OS | 起動時に有効な Stratum プロファイル情報を出力 |
| `-XX:+PostLoopEscapeAnalysis` | `true` *（product）* | *（新規）* | 全 OS (C2) | `optimize_loops()`・`PhaseCCP` 後に条件付き有界第 2 回 EA パスを実行 |
| `-XX:+UsePolymorphicSubtypeCheck` | `true` *（product）* | *（新規）* | 全 OS (C2) | 多態 `instanceof`/`checkcast` に 2〜3 way 型ガードカスケードを展開 |
| `-XX:TypeProfileWidth` | `4` *（product）* | `2` | 全 OS | 呼出地点あたりの記録型数（3〜4 way 多相インライン化と連動） |
| `-XX:+UseSystemMemoryBarrier` | `true` *（product）* | `false` | Linux / Win | OS 支援の非対称セーフポイントバリアを有効化 |
| `-XX:+DisableWindowsEcoQoS` | `true` *（product）* | *（新規）* | Windows | Windows 11 EcoQoS による E コアスロットリングを無効化 |
| `-XX:+OptimizeFill` | `true` *（AVX2+）* | `false` *（AVX-512 未満）* | x86_64 (C2) | AVX-512 なしの AVX2 CPU でも `Arrays.fill` 最適化を有効化 |
| `-XX:+UseAllWindowsProcessorGroups` | `true` *（Win11+ 自動）* | `false` | Windows | 対応 Windows 環境で 64 論理 CPU 超のマルチプロセッサグループを利用 |
| `-XX:+UseCompactObjectHeaders` | `false` *（product, JEP 519）* | `false` *（product）* | 全 OS (64-bit) | 64-bit オブジェクトヘッダ（有効化時は `UseObjectMonitorTable` も自動 ON） |
| `-XX:ShenandoahGCMode=generational` | `"satb"` *（product, JEP 521）* | `"satb"` *（product）* | 全 OS | `-XX:+UseShenandoahGC` 時に Generational Shenandoah を有効化 |
| `-XX:AOTCacheOutput=<file>` / `-XX:AOTCache=<file>` | *（なし, JEP 514/515）* | *（なし, product）* | 全 OS | 1 ステップ AOT キャッシュ訓練および本番適用（JAR クラスパス必須） |
| `-XX:+ReduceAllocationMerges` / `-XX:+MergeStores` | `true` *（diagnostic）* | `true` *（diagnostic）* | 全 OS (C2) | 上流 JDK 25 既定 ON（JDK 25.0.6 で BE `MergeStores` 含む） |
| `-XX:GuaranteedSafepointInterval` / `-XX:LockingMode` | `0` / `2` (`LM_LIGHTWEIGHT`) | `0` / `2` | 全 OS | 上流 JDK 25 既定値（`LockingMode` は JDK 24 非推奨・26 廃止予定） |
| `-XX:G1UpdateBufferSize` / `-XX:+DeferInitialCardMark` | *（25 で廃止互換, JEP 522）* | *（25 で有効）* | 全 OS (G1) | JEP 522 下では警告を出力して無視（既存スクリプト互換維持） |
| `-XX:+ZGenerational` | *（24/25 で廃止）* | *（24/25 で廃止）* | 全 OS (ZGC) | 上流で廃止済み。代わりに `-XX:+UseZGC` を直接指定 |

### `-XX:StratumProfile` エルゴノミクス設定表

[stratumProfile.cpp](src/hotspot/share/runtime/stratumProfile.cpp) にて**未指定（デフォルト値）の項目のみ**へ適用されます：

| カテゴリ | フラグ / プロパティ | `client` | `server` | 備考 |
| :--- | :--- | :--- | :--- | :--- |
| **GC** | `ExplicitGCInvokesConcurrent` | `true` | `true` | 明示的 `System.gc()` による STW Full GC を防止 |
| **GC** | `AlwaysPreTouch` | `true` *(`-Xms==-Xmx >= 2G` 時)* | `true` | ヒープページを事前確保（`-XX:-AlwaysPreTouch` で解除可） |
| **G1GC** | `MaxGCPauseMillis` / `G1ReservePercent` | `35` / `15` | `50` / `20` | フレーム間隔 / 20 TPS 予算とチャンク生成余裕の確保 |
| **G1GC** | `G1NewSizePercent` / `Max` / `IHOP` | `25` / `50` / `30` | `30` / `50` / `25` | Young 安定化＋早期並行マーク開始（`G1AdaptiveIHOPNumInitialSamples=1`） |
| **G1GC** | `G1HeapRegionSize` | `4M` (`≥2G`), `8M` (`≥6G`), `16M` (`≥16G`) | 左に同じ | チャンク/Netty 配列の Humongous 化を防止 |
| **G1GC** | `MaxTenuringThreshold` / `SurvivorRatio` | `2` / `32` | `1` / `32` | Survivor コピー往復を削減（`TargetSurvivorRatio=90`） |
| **G1GC** | `G1MixedGCLiveThresholdPercent` / `CountTarget` | `90` / `4` | `90` / `4` | `G1RSetUpdatingPauseTimePercent=5`（同期 mutator refinement は JEP 522 で撤廃） |
| **GenZGC** | `ZAllocationSpikeTolerance` / `SoftMaxHeapSize` | `3.0` / `90%` | `3.0` / `90%` | `ZUncommit=false` (`server`) / `ZUncommitDelay=1800` (`client`) |
| **GenShen** | `ShenandoahUncommit` / `Pacing` / `Spike` / `MinYoung` | `Delay=1800s` / `MaxDelay=2` / `10` / `30%` | `Uncommit=off` / `Pacing=off` / `10` / `30%` | Hybrid P コア基準 `ConcGCThreads`＆`CompactHeaders=on/off` ログ出力 |
| **TLAB** | `TLABWasteTargetPercent` / `RefillWasteFraction` / `Inc` | `2` / `24` / `16` | `2` / `24` / `16` | 16〜64 KB チャンク/光配列を TLAB 内に収める |
| **CodeCache** | `ReservedCodeCacheSize` / `NonNMethod` | `512M` / `16M` | `512M` / `16M` | `SweeperThreshold=25.0`, `IncreaseFirstTierCompileThresholdAt=75`, `DontCompileHugeMethods=false` |
| **C2 JIT** | `InlineSmallCode` / `MaxInlineLevel` / `FreqInlineSize` | `4000` / `20` / `450` | `4000` / `20` / `450` | Mixin / Codec ラッパー層を貫通（`LoopUnrollLimit=100`） |
| **C2 JIT** | `LoopStripMiningIter` / `ShortLoop` / `AutoBoxCacheMax` | `4096` / `256` / `2048` | `4096` / `256` / `4096` | `16×16×16` チャンク断面・`16×16` 列ループに整合（`EliminateAllocationArraySizeLimit=128`） |
| **Compiler** | `CICompilerCount` | `clamp(cpus/3, 4, 6)` *(`≥8` CPU 時)* | *(default)* | クライアント描画スレッドと JIT の CPU 競合を抑制 |
| **Runtime** | `SymbolTableSize` / `StringTableSize` | `131072` / `131072` | `131072` / `262144` | 大規模 MOD・プラグイン群と NBT キーに最適化 |
| **OS & Props** | `ForceTimeHighResolution` (Win) / `TimerSlack` (Lin) | `true` / `1000` ns | `true` / `1000` ns | Linux 非 ZGC `server` では静かに `UseTransparentHugePages` 要求 |
| **OS & Props** | `jdk.nio.maxCachedBufferSize` / `MH.COMPILE_THRESHOLD` | `262144` / `20` | `262144` / `20` | オフヒープキャッシュ肥大防止＆DFU/Codec 起動負荷低減 |

---

## ソースからのビルド

再現ビルドスクリプトは [scripts/](scripts/)、GitHub Actions CI およびタグリリースワークフロー（`v25.*`）は [.github/workflows/stratum-release.yml](.github/workflows/stratum-release.yml) にあります。Stratum VM 25 のビルドには **Boot JDK 24 または 25**（例: Eclipse Temurin 25）が必要です。

> **ビルド時の重要ポイント:**
> - **Linux の `--with-zlib=bundled`:** Linux でシステム `zlib1g-dev` ではなく同梱 `zlib-ng 2.3.3`＋`libdeflate v1.27` を組み込むため、必ず `--with-zlib=bundled` を指定します（[scripts/build-linux.sh](scripts/build-linux.sh) と CI で自動強制・検証）。
> - **PaperMC / Purpur / Folia 互換（`--without-version-pre`）:** 両ビルドスクリプトと CI は既定で `--without-version-pre` を付与し、PaperMC が起動拒否する `-internal` なしの GA 形式バージョン（`25.0.6`）を生成します。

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
  libx11-dev libxext-dev libxrandr-dev libxrender-dev libxt-dev libxtst-dev

# JDK 24/25 が PATH / JAVA_HOME にない場合は --boot-jdk /path/to/jdk-25 を指定
bash scripts/build-linux.sh
```

出力: `build/linux-x86_64-server-release/images/jdk/` および `dist/stratum-vm-<version>-linux-x64.tar.gz`（+ `.sha256`）

### オプション: HotSpot LTO＆2 段階 Minecraft PGO ビルド

両プラットフォームのビルドスクリプトは、オプトインの HotSpot LTO（`--lto`）および [scripts/pgo-train.sh](scripts/pgo-train.sh) による 2 段階 PGO（`--pgo`）に対応しています：

```bash
# Linux x64: LTO + 2 段階 GCC PGO（Paper JAR を使ったトレーニングも可）
bash scripts/build-linux.sh --lto --pgo --pgo-paper-jar /path/to/paper-1.21.4.jar

# Windows x64: MSVC WPO/LTCG または 2 段階 MSVC PGO
bash scripts/build-windows.sh --lto
bash scripts/build-windows.sh --pgo
```

### 同梱ベンチマークの実行（ローカル＆Google Cloud 隔離環境）

```bash
# ローカルベンチマーク
javac benchmarks/StratumBench.java benchmarks/HighLoadStressBench.java
java -XX:StratumProfile=server -cp benchmarks StratumBench
java -Xms4G -Xmx4G -XX:+UseG1GC -XX:StratumProfile=server -cp benchmarks HighLoadStressBench

# Google Cloud 使い捨て隔離 VM でのクリーンベンチマーク（完了後に VM を自動削除）
bash scripts/gcp-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --suite all --heaps "4G 8G"

# 5 段階漸進負荷 PaperMC 1.21.4 スケーリングテスト＋JEP 514/515 AOTCache 起動比較
bash scripts/gcp-paper-scaling-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --aot-boot

# Standard vs --lto vs --lto --pgo A/B ベンチマーク
bash scripts/gcp-lto-pgo-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --paper-heap 8G
```
