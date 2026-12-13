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
| **GCP 隔離 Zen 4 Paper 1.21.4 8G Tier D4（JEP 522, `--lto --pgo`）** | 9.08 mspt / 最大 GC 188.8 ms / Merge 0.119 ms / SP 115回 | **8.11〜8.50 mspt / 最大 GC `36.8〜38.3 ms` / Merge `0.036 ms` / SP `19`回（`+COH`）** | **最大 GC -80.5%・`Merge Heap Roots` -70%・SP -83.5%・起動 `7.99 s`** |
| **5 段階 Paper 1.21.4 負荷スケーリング（L1 1k→L5 6.4k チャンク・5.7k エンティティ・1.5k ホッパー）** | L3 G1 最大 `459 ms` / L5 ZGC 停滞 `62回 (13.8s)` / L5 保存 `6.52 s` | **L3 G1 `148 ms (-68%)` / GenShen 停滞 `0回 (最大 0.54 ms)` / L5 保存 `3.94 s`** | **G1 `Merge Roots` -66〜82%・ZGC 停滞 -85.5%・保存 -40%・`ICBufferFull` 0 回** |
| **JEP 522 8T クロスリージョン G1 書込バリア（`Field` / `Array` / `ArrayCopy`）** | 1,744 / 2,006 / 15,742 M/s | **2,758 / 3,360 / 32,648 M/s（COH）** | **Temurin 比 +58% / +68% / 2.07×（D3 比 +40〜73%）** |
| **JEP 475 + 522 C2 コンパイル速度＆生成コードサイズ（`-XX:+CITime`）** | 36.0 KB/s / 69.2 KB（D3） | **61.1 KB/s / 55.7〜56.1 KB** | **C2 速度 +69.6%・C2 機械語サイズ -19.0〜-19.4%** |
| **JDK 25 G1 Old 共有 `G1CardSet` リージョン RSet RAM（`-Xmx1G`）** | 定常 344 KB（ピーク 347 KB） | **定常 1.6 KB（ピーク 20 KB・Free `0 B`）** | **RSet メモリ ピーク -94.3% / 定常 -99.5%・実行 -14.3%** |
| **Windows 11 x64 ネイティブ `simdsort.dll`（`int`/`float[100k]`・`parallelSort`）** | 5.83 / 5.32 / 3.72 ms | **0.88〜1.14 / 1.11 / 1.63 ms** | **Windows でも `int` 5.1×〜6.6×・`float` 4.79×・並列 2.28×** |
| **GCP 隔離 Zen 4 Paper 1.21.4 8G Tier D3（`--lto --pgo`）** | SP 121回（`ICBufferFull` 52回）/ 保存 1.50 s / GC 567 ms | **SP 21回（`ICBufferFull` 0回）/ 保存 `0.99 s` / GenZGC+COH `0.31 ms`** | **セーフポイント -82.6%・保存 -34〜36%・GC -99.95%** |
| **Zen 4 AVX-512 SIMD `Arrays.sort`（`int`/`long`/`double[100k]`）** | 5.63 / 5.37 / 6.83 ms | **0.83 / 1.29 / 1.34 ms** | **ソート 4.16×〜6.78× 高速化** |
| **AVX2 `String.indexOf` / `arrays_hashcode` 8–31 / `MergeStores` BE** | 420〜830 ns / 4.5〜15.1 ns / 3.34 GB/s | **135〜267 ns / 3.05〜7.04 ns / 4.70 GB/s** | **indexOf 3.1× / 短配列ハッシュ 2.4× / BE書込 +41%** |
| **VEX-256 `VPCLMULQDQ` CRC32 (`UseAVX=2`)＆C2 多態 `checkcast`** | 12.6〜13.6 GB/s / 3.50 ns | **23.8〜36.5 GB/s（Zen 4 / Win11）/ 1.31 ns** | **AVX2 CRC32 2.0×〜2.8× / 多態 IF cast 2.67×** |
| **C2 `Reference.clear` / 8T Secondary Supers / `Unsafe.setMemory`** | 15.1〜17.8 ns / 8.48 ns / 11.75 ns | **0.49〜1.72 ns / 2.68 ns / 3.13 ns** | **clear 10〜31× / 8T supers 3.16× / setMem 3.75×** |
| **GCP 隔離 Zen 4 Paper 1.21.4 8G Tier D1+D2（`--lto --pgo`）** | 8.50 s / 保存 1.49 s / CC 61.0 MB / GC 588 ms | **8.09 s (`7.04 s` Done) / 保存 1.03 s / CC 49.5 MB / GenShen GC `2.45 ms`** | **CodeCache -30.6% vs v0.3・保存 -30.9%・GC -99.58%** |
| **ステージング `libdeflate` 32 KB Anvil / 64 KB NBT 圧縮**（Win & GCP） | 60.8〜74.4 / 48.1〜59.0 MB/s | **157.4〜167.2 / 141.0〜161.5 MB/s** | **チャンク/NBT 書出 2.12×〜3.36× 高速化** |
| **Netty `DirectByteBuffer` SWAR UTF-8 復号 / 符号化**（Win & GCP） | 0.48〜0.50 / 0.22〜0.29 GB/s | **3.72〜4.70 / 3.72〜4.55 GB/s** | **Direct UTF-8 7.75×〜16.9× 高速化** |
| **16T 共有 JAR `STORED` / Win `OVERLAPPED` `DEFLATED`** | 969.5 (Lin) / 366.2 MB/s (Win) | **5,388.5 (Lin) / 1,785.8〜7,735.1 MB/s (Win)** | **`STORED` 5.56× / Win `OVERLAPPED` 4.88×** |
| **NBT `DataInputStream` 直接高速パス＆C2 `If-MinMax` クランプ** | 18.76〜19.26 ns / 252.1 ms | **8.31〜8.58 ns / 40.09 ms** | **NBT 読込 2.25× / クランプ SIMD 6.29×** |
| **GCP 隔離 Zen 4 Paper 1.21.4 8G Tier C（`--lto --pgo`）** | 7.91 mspt / GC 583 ms / C2 34.1 KB/s | **7.14 mspt (G1) / 平均 `64 µs` (GenShen+COH) / C2 58.8 KB/s** | **MSPT -9.7%・GC -99.65%・C2 +72.7%** |
| **GCP 隔離 Zen 4 Paper 1.21.4 8G GenShenandoah（JEP 404）** | 7.08 mspt / 最大 GC 195.9 ms | **6.79 mspt（10s 5.3 ms）/ 最大 0.79 ms** | **最速 MSPT（10s -11.7%）・GC 累計 -99.5%** |
| **JEP 450 Compact Object Headers（`+UseCompactObjectHeaders`）** | 66.6 MB（200万個）/ G1 19〜25回 | **56.9〜59.5 MB / G1 15〜20回 / GenShen 最大 0.32 ms** | **ヒープ -10〜18%・GC回数 -21%・ロック idHash +50%** |
| **GCP 隔離 Zen 4 Paper 1.21.4 8G G1（JEP 475 遅延バリア）** | 7.30 mspt / 最大 GC 184.5 ms | **6.86 mspt / 最大 GC 39.4 ms** | **MSPT -6.0%（最大 -29.4%）・C2 速度 +12.8%** |
| **JEP 475 G1 遅延バリア C2 ウォームアップ＆参照書込性能** | 60.6 ms / 761〜872 M/s | **36.9〜45.9 ms / 938〜1,276 M/s** | **起動 -26〜36%・C2 +32〜34%・書込 +24〜46%** |
| **GCP 隔離 Zen 4 (`c3d-standard-8`) Paper 1.21.4 8G G1（`--lto --pgo`）** | 7.79 mspt / 最大 GC 200.8 ms | **7.18 mspt / 最大 GC 45.9 ms** | **MSPT -7.8%・GC累計 -65.1%（50 ms 未満！）** |
| **GCP 隔離 Zen 4 Paper 1.21.4 8G GenZGC（`--lto --pgo`）** | 9.09 mspt / チャンク保存 1.52 s | **8.29 mspt（最大 11 µs）/ 1.08 s** | **MSPT -8.8%（直近10s -24.7%）・保存 -28.9%** |
| **GCP 隔離 Zen 4 8T チャンク圧縮 / AES-CFB8 復号** | 48.0 / 323.1 MB/s | **326.0 / 2,451.7 MB/s** | **チャンク 6.79× / AES 復号 7.59×** |
| **500 エントリ共有 Mod JAR 16T 読込**（ロックフリー `ZipFile`＋POSIX `pread64`） | 747.1 MB/s | **11,109.9 MB/s (Lin) / 11,756.5 (Win Multi)** | **14.87× 高速化（7.63× スケーリング）** |
| **Post-Loop / PhaseCCP C2 Escape Analysis**（`-XX:+PostLoopEscapeAnalysis`） | 80〜1,536 B/op（33〜150 ns） | **`0.00 B/op`（0.86〜58.4 ns）** | **ヒープ割当 -100%・最大 38.7× 高速化** |
| **GZIP 64 KB NBT ストリーミング**（8 KB 既定バッファ＋バッチ化） | 196.4 MB/s（512 B） | **425.1 MB/s (Win) / 710.7 (Lin)** | **`.dat`/`.mca` ストリーム 1.94× 以上高速化** |
| **Windows `WaitOnAddress` セーフポイント嵐 p99 / 処理量** | 3,026.9 µs / 13.97M loops | **1,510.1 µs / 24.55M loops** | **p99 遅延 -50.1%、処理量 +75.7%** |
| **16 スレッド競合 `ObjectMonitor`（`TrySpin` SMT バックオフ）** | 32.77 M ops/s | **49.69 M ops/s** | **競合スループット +51.6%** |
| **AVX2 `Arrays.fill`（`OptimizeFill=true` 既定有効化）** | 7.95〜17.6 GB/s | **32.4〜121.3 GB/s** | **3.4×〜6.9× 高速化** |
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
- **Generational Shenandoah（4〜12 GB ヒープ、JEP 404/521 プロダクトフラグ — サブミリ秒停止＆PaperMC 最速 MSPT）:**
  ```bash
  java -Xms8G -Xmx8G -XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:StratumProfile=server -Xlog:stratum -jar paper.jar --nogui
  ```
- **オプション: Compact Object Headers（JEP 450/519 プロダクトフラグ、実ヒープ 10〜18% 削減 — G1 / GenZGC / GenShenandoah いずれにも併用可）:**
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

---

## 主な最適化内容

### 1. C2 JIT コンパイラ
- **JEP 475: G1 向け遅延バリア展開（OpenJDK 24u バックポート）:** 共有 C2 遅延バリア基盤（`JDK-8330153`, `8330685`, `8331418`, `8332527`）と本体（`JDK-8334060`, `8330262`, `8341525`, `8339303`, `8343067`＋x86_64 `g1_x86_64.ad`）を移植。G1 の SATB 事前バリアおよびカードテーブル事後バリアの展開をレジスタ割付後まで遅延させることで、PaperMC 1.21.4 の C2 コンパイル速度 **+12.8%**（Regalloc `-11.1%`、EA `-16.3%`）、56 クラスウォームアップ **-26〜36%**、参照ストア性能 **+24〜46%**、実サーバー MSPT **-5.9%**（最大スパイク **-29.4%**）を達成。
- **`ReduceAllocationMerges`（既定 ON）＆`PostLoopEscapeAnalysis`（既定 ON）:** OpenJDK 23u（`JDK-8287061`, `JDK-8316991`＋修正 18 件）のバックポートに加え、`optimize_loops()`・`PhaseCCP` 後に条件付き有界第 2 回 EA パスを実行（`StratumProfile` 下で `EliminateAllocationArraySizeLimit=128`）。`Phi` 合流オブジェクトおよびループ展開・Unswitch・CCP 後に確定する配列確保を `0.00 B/op` へスカラー置換（最大 **38.7× 高速化**）。
- **3〜4 Way 多態インライン化＋`ciMethod*` 重複排除:** `TypeProfileWidth` のデフォルトを `2` → `4` へ引き上げ、同一 `ciMethod*` を継承する複数 `Klass*` を統合（`Block` / `BlockState` / `Entity` 階層でのメガモーフィック化を回避）。
- **SuperWord AVX2 可変ベクタシフト:** チャンクの `PalettedContainer` / `SimpleBitStorage` ビットアンパック等で使われる可変シフトループ（`vpsllvd`/`vpsrlvd`/`vpsravd`）を自動ベクトル化。
- **x86_64 メガモーフィック Itable 探索の 2× アンロール:** `macroAssembler_x86.cpp` の `L_scan_holder` ループを 2× アンロール（スロット 1 アクセス前の NULL 番兵チェックと `vtableStubs` サイズ予算を厳守）。
- **AMD Zen 4/5 AVX-512 閾値 0＆AVX2 `OptimizeFill` 既定有効化:** AMD Zen 4/5・Intel Sapphire Rapids+ で `AVX3Threshold=0` を既定化（`ArrayOperationPartialInlineSize=64` および `byte_array_inflate` ゼロ閾値バグ修正含む）し、さらに AVX2 以上（`UseAVX >= 2 && UseUnalignedLoadStores`）で `-XX:+OptimizeFill` を既定有効化。チャンク光量・パレット初期化等の `Arrays.fill` を **3.4×〜6.9× 高速化**。
- **x86_64 AVX パイプライン・`Unsafe::arrayCopy`・`If-MinMax`・Long 並列 IV・`VPMULDQ`（Tier D1-A, JDK 24u）:** `JDK-8323116`（AVX `cvt*` 偽依存解消）、`JDK-8327147`（`roundsd` `Math.floor/ceil/rint` 偽依存解消）、`JDK-8310159`+`8330185`+`8344068`（AVX-512 大容量 `Unsafe.copyMemory`/`arraycopy` を Zen 4 32 MB L3 に最適化し非テンポラル閾値 `16 MB` 調整）、`JDK-8324655`+`8331090`+`8329797`+`8343944`（分岐レス/SIMD `if`-`min`/`max` クランプ **6.29×**）、`JDK-8328528`（`long` 並列 IV 除去 **41.6×**）、`JDK-8341137`（`VPMUL[U]DQ`）、`JDK-8347718`（`ReduceAllocationMerges` C2 NPE 修正）を統合。
- **CodeCache・CDS・ランタイムメモリ圧縮（Tier D1-B, JDK 24u）:** `JDK-8331087`+`8329433`+`8341708`（不変 nmethod メタデータの CodeCache 外退避＋ヘッダ/セーフポイント縮小により実 PaperMC CodeCache **-24〜-31.7%**）、`JDK-8325872`（`GuaranteedSafepointInterval=0` 既定化で 1 秒定期 STW 排除）、`JDK-8338011`（64-bit Windows CDS アーカイブヒープ＆Full Module Graph 対応）、`JDK-8344831`（CDS 並列再配置）、`JDK-8293650`+`8341913`（Shenandoah CDS ヒープ）、`JDK-8332139`/`8334220`/`8334231`（`SymbolTable`/`Klass`/`MethodData` 圧縮）を統合。
- **C2 `MergeStores`（+ Big-Endian `bswap`）・`arrays_hashcode` 8–31 SIMD・AVX2 `String.indexOf`・両 OS 対応 SIMD `Arrays.sort`（Tier D2-D＋D4-A, JDK 24u）:** `JDK-8318446`+`8335392`＋後続修正群に Big-Endian `ReverseBytes` ストア統合を拡張（Netty/NBT 向け `putLongBE` **+40.7%**）、8〜31 要素向け AVX2/AVX-512 `arrays_hashcode`（`ResourceLocation`/NBT キー **1.48×〜2.41×**）、`JDK-8320448` AVX2 `String.indexOf`（UTF-16/COH 修正込み **3.10×〜3.15×**）、さらに `JDK-8309130`+`8319577` を `src/java.base/share/native/libsimdsort/` に統合して **Linux x64 (`libsimdsort.so`) と Windows x64 (`simdsort.dll`, MSVC `-arch:AVX2`/`-arch:AVX512`) の両方で有効化**（AMD Zen 3/4/5 有効化＋レジスタ間 `_mm512_maskz_compress_*` 置換込みで Zen 4 Linux **4.16×〜6.78×**、Windows 11 **`int[100k]` 5.1×〜6.6×**・**`float[100k]` 4.79×** 高速化）。
- **C2 例外ハンドラ枝刈り・C1/Interpreter ハッシュ化 Secondary Supers・`Unsafe.setMemory`・C1 `clone`・`Reference.clear`（Tier D2-E, JDK 24u）:** `JDK-8267532`+`8320310`（未実行例外ハンドラ枝刈りにより `try/finally` 内 EA 解放）、`JDK-8331341`+`8344355`（C1/Interpreter ハッシュ化 secondary supers・8T **3.16×〜3.21×**）、`JDK-8329331`+`8331033`+`8339627`（`Unsafe::setMemory` Intrinsic・64B **3.75×** / 4KB **102 GB/s**）、`JDK-8302850`+`8332462`+`8332670`（COH 12B アライメント対応 C1 プリミティブ配列 `Object.clone`・`byte[64]` **2.27×〜2.38×**）、`JDK-8329597`（G1 JEP 475 / GenZGC / GenShen 全対応 C2 `Reference.clear`・**10.3×〜30.8×**）を統合。
- **ICStubs 撤廃・Intel VEX-256 `VPCLMULQDQ` CRC32・C2 多態 `instanceof`/`checkcast`（Tier D3-C, JDK 24u＋Stratum）:** `JDK-8322630`+`8333264`+`8333005`+`8341168`（JEP 450 COH `ic_check` および ZGC `_ic_lock` 修正込み）により `ICStubs`/`InlineCacheBuffer` と **`VM_ICBufferFull` STW セーフポイントを 100% 根絶**（PaperMC 総セーフポイント **-59%〜-83%**）；Intel 12〜15 世代 / Core Ultra など AVX2 専用 CPU 向け VEX-256 `VPCLMULQDQ` 8×YMM CRC32/CRC32C パスを追加（`UseAVX=2` で **2.0×〜2.8×**・**27.3〜36.5 GB/s**）；さらにデ最適化ループなしの `-XX:+UsePolymorphicSubtypeCheck` 多態型ガードカスケードにより多態インターフェース `checkcast` を **2.67× 高速化**。

### 2. ガベージコレクション・オブジェクトヘッダ＆ロック
- **JEP 450 / 519: Compact Object Headers（プロダクトフラグ `-XX:+UseCompactObjectHeaders`、OpenJDK 24u バックポート）:** 前提チェーンおよび最適化修正一式（`JDK-8305895`, `8315884` `UseObjectMonitorTable`, `8338526` 抽象/IF 非クラス Metaspace 化, `FullGCForwarding`, `8342826` 高速 `ObjLayout`, `8340453` C2 `LoadNKlass`, `8341553`）を移植。`-XX:+UnlockExperimentalVMOptions` 不要で全 5 GC のオブジェクトヘッダを 128 bit → 64 bit 化し、実ヒープ **-10〜18%**、PaperMC G1 回数 **-20〜21%**、ロック中 `identityHashCode` **+49〜50%** を達成。
- **JEP 404 / 521: Generational Shenandoah（プロダクトフラグ `-XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational`、OpenJDK 24u バックポート）:** `JDK-8337511`＋JDK 24u 安定化修正全 9 件（`8345293`, `8349002`, `8343607`, `8346737`, JFR `ShenandoahEvacuationInformation`）＋専用 `StratumProfile` GenShen エルゴノミクスを統合。`-XX:+UnlockExperimentalVMOptions` 不要で 8G PaperMC 1.21.4 最速 MSPT と **サブミリ秒 STW 停止（平均 `64〜80 µs` / 最大 `0.35 ms`・GC 累計 `-99.57%`）** を両立。
- **JEP 423: G1 Region Pinning（OpenJDK 23u バックポート＋`JDK-8352508`）:** `JDK-8318706`、`JDK-8322484`（`G1RegionPinCache`）、`JDK-8323610`/`8329528`/`8325857`、および `JDK-8352508`（JNI のみ参照時のクラッシュ修正＋Remark 前ピンキャッシュフラッシュ）を移植。JNI クリティカル配列による `GCLocker` ストールと OOM を根絶。
- **JEP 522: G1 GC デュアルカードテーブル＆ロックフリー事後書込バリア（Tier D4-C、OpenJDK 26 バックポート＋後続修正 15 件）:** `JDK-8342382` に加え後続の最適化・安定化修正 15 件（`8372285` x86 バリア最適化、`8369814` relaxed カードマーク、`8375541` `write_ref_field_post` 競合修正、`8372747` ヒープ整列、`8390930`/`8392731` 大ヒープ対策、`8394809`、`8392820` STW ハング修正ほか・HotSpot G1 純減 `-1,069` 行）を統合。スレッド別ダーティカードキュー（`g1DirtyCardQueue`, `G1UpdateBufferSize` 廃止）とグローバル同期をデュアルカードテーブル（`_card_table`＋`_refinement_table`）および約 12 命令のロックフリー事後バリアへ置換することで、Mutator の同期 Refinement ストールを完全根絶。8T クロスリージョン参照ストア **+40〜73%**（バルク `arraycopy` Temurin 比 **2.07×**）、C2 生成コードサイズ **-19.0〜-19.4%**、C2 コンパイル速度 **61.1 KB/s (+69.6%)**、実 PaperMC の `Merge Heap Roots` **-60〜-70%（`0.036〜0.045 ms`）**、最大 G1 停止 **`<= 38.3 ms`（Temurin 比 -80.5%）** を達成。
- **JDK 25 G1 Old 共有 `G1CardSet`＆Mixed GC 早期枝刈り（Tier D4-B、OpenJDK 25 バックポート＋修正 7 件）:** `JDK-8341238`・`JDK-8343782`（Old 世代候補グループの共有 `G1CardSet`）・`JDK-8351405`（Mixed GC 候補の早期枝刈り）および上流修正 7 件（`JDK-8394730` Humongous Full GC リーク修正含む）を統合。未使用・非候補リージョンの RSet 確保を排除し、リージョン単位のネイティブ RSet RAM を **ピーク -94.3% / 定常 -99.5%** 削減。
- **G1GC Young 共有 CardSet・バランス化コードルート整理・起動予測改善（Tier D3-A, JDK 24u）:** `JDK-8336086`+`8339369`+`8345397`（全 Young リージョン単一共有 `G1CardSet`）、`JDK-8349213`+`8341643`（コードルート/CardSet バランス整理）、`JDK-8343189`（起動予測高速化）、`JDK-8337815`（`G1EvacStats` relaxed atomic）、`JDK-8342182`/`8330847` を統合。G1 ストレス STW 停止を **-11.7〜-15.6%** 削減、ピン留め zlib スループットを Temurin 比 **1.98×** へ向上。
- **Recursive Lightweight Locking（`-XX:LockingMode=2`、既定 ON）＆`TrySpin` SMT バックオフ:** OpenJDK 23u（`JDK-8319797`, `8319799`, `8315880`, `8329757`, `8323724`）のバックポートに加え、`ObjectMonitor::TrySpin` の `SpinPause()` を 4 反復ごとに実行して SMT 兄弟スレッドのパイプライン飢餓を解消（競合 4-lock スループット **+51.6%**、ロック中 `identityHashCode` **3.04× 高速化**）。
- **Generational ZGC デフォルト化＆JDK 23u/24u 堅牢化（Tier D3-B）:** `-XX:+ZGenerational` を既定 `true` とし、`JDK-8330000` / `8329998`（プリミティブ配列ゼロ初期化高速化）、`JDK-8322692`（ZGC バリアループの C2 アンロール許可）、`JDK-8330626` / `8339648` / `8332717` に加え、Tier D3-B 堅牢化群（`JDK-8340426` デフラグ割当パス分離、`JDK-8339161` 未使用 remset 削除、`JDK-8339399` ページ分割リセット省略、`JDK-8342102`/`8343460`/`8339163`）を統合。`GenZGC+COH` で PaperMC MSPT **-17.4%**・STW 停止 **平均 `8 µs` / 最大 `15 µs` / 累計 `0.31 ms`（Temurin G1 比 -99.95%）** を達成。
- **`UseSystemMemoryBarrier=true` 既定有効化:** Linux (`membarrier`) / Windows (`FlushProcessWriteBuffers`) の非対称セーフポイントバリアを有効化し、毎回の JNI 遷移に入る `lock addl` フェンスを除去。

### 3. 圧縮・暗号化・NBT・NIO・数学
- **`libzip` SIMD エンジン（`zlib-ng` 2.3.3＋`libdeflate` v1.27）・ステージング `libdeflate` ストリーム＆両 OS ロックフリー `ZipFile`:** 遅延 `zlib-ng` 初期化（未使用ストリームあたり ~300 KB 削減）、レベル別 `libdeflate` コンプレッサプール、および `<= 256 KB` ステージング `libdeflate` ストリーム圧縮により `DeflaterOutputStream`/`GZIPOutputStream`/`ZipOutputStream` を **2.1〜3.4× 高速化**（実 PaperMC `save-all flush` **-30.9%**）。さらに UTF-8 `ZipFile.getEntry()` ロックフリー化・`STORED`（`<= 256 KB`・Linux **6.56×**）＆`DEFLATED` 高速パスを Linux（POSIX `pread64`）および Windows（`FILE_FLAG_OVERLAPPED`＋`FlsAlloc`、Windows 11 16T 共有 JAR **4.88×**）両方で実装。`libjli` / `libsplashscreen` 用の既存 `libzip/zlib` は無変更で維持。
- **x86_64 AES-NI 8-Way パイプライン `AES/CFB8/NoPadding` C2 Intrinsic:** Minecraft オンラインモードの Netty パケット暗号化（~1.8×）および復号（**~11〜16×**）を高速化。
- **Netty Direct UTF-8・NBT `DataInput`/`DataOutput` 直接高速パス＆CoreLib 最適化（`JDK-8310502`, `8310929`, `8312164`, `8322149`）:** `UTF_8.java` の `DirectByteBuffer` / `StringCharBuffer` 向け 8-byte SWAR ASCII 高速パス（Netty 文字列コーデック **7.75×〜16.9×**）、`DataInputStream`/`DataOutputStream` の厳密クラス判定直接 `ByteArray` プリミティブパス（NBT 読込 **2.26×**）＋Modified UTF-8 高速パス、`UUID.toString()`（**+35%**）、`Long.toString()`（**+29%**）、`ConcurrentHashMap` コピー/プリサイズ（**1.87×**）を統合。
- **DirectByteBuffer 刷新（`Bits.java`, `DirectByteBuffer`, `unsafe.cpp`）:**
  - `RESERVED_MEMORY` / `COUNT` をブートストラップ安全な `@Contended` ストライプカウンタ化。
  - `>= 128 KB` の確保で NMT 追跡対応 `::calloc`（`Unsafe.allocateMemoryZeroed`）を使用し、事前の全ページゼロ化フォールトを省略（Windows で 16 MB 確保が **193× 高速化**）。
  - `-XX:+DisableExplicitGC` 指定時に Direct メモリ枯渇直前のみ内部回収を実行するフォールバックを追加し、擬似的な `OutOfMemoryError: Direct buffer memory` を防止。
- **C2 自動インライン化対応 Estrin `Math.atan2` / `atan` / `asin` / `acos`:** デフォルト `FreqInlineSize=325` 未満に収まるコンパクトな Estrin ミニマックス実装（`StrictMath` 比 **1.2〜1.4× 高速化**、`atan2` ≤ 2 ULP・`atan`/`asin`/`acos` ≤ 0.88 真値 ULP・単調性違反 0 件）。

### 4. Windows / Linux OS レイヤ
- **Windows ネイティブ `WaitOnAddress` `WaitBarrier`・高分解能タイマー＆`PlatformParker`:** 従来のストライプセマフォをカーネルハンドル不要の `WaitOnAddress` / `WakeByAddressAll` へ置換（セーフポイント p99 遅延 **-50.1%**、Mutator 仕事量 **+75.7%**）。`ForceTimeHighResolution` 初期化修正、`HighResolutionInterval` の `ms % 10` バグ修正、3 状態アトミック `PlatformParker`＋0.5 ms 高分解能タイマー、10 MHz 整数 QPC、`DisableWindowsEcoQoS`、`UseAllWindowsProcessorGroups` を統合。
- **Hybrid P コア / E コア GC エルゴノミクス＆Linux 調整:** Windows (`GetSystemCpuSetInformation`) および Linux 5.18+ (`/sys/devices/cpu_core/cpus`) で P コア数を自動検出し、`StratumProfile` 有効時の `ParallelGCThreads` を P コア基準でサイジング。Linux `TimerSlack=1000` (1 µs)、非 ZGC サーバー向けサイレント THP、カスタム ClassLoader 辞書 `2048` 化も搭載。

---

## フラグ一覧

### 新規・既定値変更された JVM フラグ

| フラグ | Stratum 既定値 | 上流 JDK 21 既定値 | 対象 OS | 説明 |
| :--- | :--- | :--- | :--- | :--- |
| `-XX:StratumProfile=<mode>` | `"off"` | *(新規)* | 全 OS | ワークロード別プロファイル（`"off"`, `"client"`, `"server"`） |
| `-Xlog:stratum` | *(off)* | *(新規タグ)* | 全 OS | 起動時に有効な Stratum プロファイル情報を出力 |
| `-XX:+ReduceAllocationMerges` | `true` | *(JDK 22+)* | 全 OS (C2) | `Phi` 合流オブジェクト（`BlockPos`/`Vec3`/`Optional`）のスカラー置換 |
| `-XX:+PostLoopEscapeAnalysis` | `true` | *(新規)* | 全 OS (C2) | `optimize_loops()`・`PhaseCCP` 後に条件付き有界第 2 回 EA パスを実行 |
| `-XX:+MergeStores` | `true` *(diagnostic)* | *(JDK 23/24)* | 全 OS (C2) | 連続スカラー書込を広幅ネイティブ＆Big-Endian `bswap` ストアへ統合 |
| `-XX:+UsePolymorphicSubtypeCheck` | `true` | *(新規)* | 全 OS (C2) | 多態 `instanceof`/`checkcast` に 2〜3 way 型ガードカスケードを展開（デ最適化ループなし） |
| `-XX:+UseCompactObjectHeaders` | `false` *（product, JEP 519）* | *（JDK 24/25）* | 全 OS (64-bit) | オブジェクトヘッダを 128 bit → 64 bit 化（実ヒープ -10〜18%） |
| `-XX:+UseObjectMonitorTable` | `false` *（COH 時は自動 ON）* | *（JDK 24）* | 全 OS | 並行 `oop -> ObjectMonitor*` マッピングテーブル（`JDK-8315884`） |
| `-XX:ShenandoahGCMode=generational` | `satb` *（product, JEP 521）* | *（JDK 24/25）* | 全 OS | `-XX:+UseShenandoahGC` 時に Generational Shenandoah を有効化 |
| `-XX:GuaranteedSafepointInterval` | `0` *（JDK-8325872）* | `1000` ms | 全 OS | 1 秒ごとの定期ハウスキーピング STW セーフポイントを無効化 |
| `-XX:LockingMode` | `2` (`LM_LIGHTWEIGHT`) | `1` (`LM_LEGACY`) | 全 OS | 再帰対応軽量ロックを既定有効化（product フラグ化） |
| `-XX:TypeProfileWidth` | `4` | `2` | 全 OS | 呼出地点あたりの記録型数（3〜4 way 多態インライン化と連動） |
| `-XX:+UseSystemMemoryBarrier` | `true` | `false` | Linux / Win | OS 支援の非対称セーフポイントバリアを有効化 |
| `-XX:+ZGenerational` | `true` | `false` | 全 OS | `-XX:+UseZGC` 指定時に Generational ZGC を自動選択 |
| `-XX:+DisableWindowsEcoQoS` | `true` | *(新規)* | Windows | Windows 11 EcoQoS による E コアスロットリングを無効化 |
| `-XX:+OptimizeFill` | `true` *(AVX2+)* | `false` *(AVX-512 未満)* | x86_64 (C2) | AVX-512 なしの AVX2 CPU でも `Arrays.fill` 最適化を有効化 |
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
| **G1GC** | `G1MixedGCLiveThresholdPercent` / `CountTarget` | `90` / `4` | `90` / `4` | `G1RSetUpdatingPauseTimePercent=5`（同期 mutator refinement は JEP 522 で完全撤廃） |
| **GenZGC** | `ZAllocationSpikeTolerance` / `SoftMaxHeapSize` | `3.0` / `90%` | `3.0` / `90%` | `ZUncommit=false` (`server`) / `ZUncommitDelay=1800` (`client`) |
| **GenShen** | `ShenandoahUncommit` / `Pacing` / `Spike` / `MinYoung` | `Delay=1800s` / `MaxDelay=2` / `10` / `30%` | `Uncommit=off` / `Pacing=off` / `10` / `30%` | Hybrid P コア基準 `ConcGCThreads`＆`CompactHeaders=on/off` ログ出力 |
| **TLAB** | `TLABWasteTargetPercent` / `RefillWasteFraction` / `Inc` | `2` / `24` / `16` | `2` / `24` / `16` | 16〜64 KB チャンク/光配列を TLAB 内に収める |
| **CodeCache** | `ReservedCodeCacheSize` / `NonNMethod` | `512M` / `16M` | `512M` / `16M` | `SweeperThreshold=25.0`, `DontCompileHugeMethods=false`（`InlineCacheBuffer` は `JDK-8322630` で完全撤廃） |
| **C2 JIT** | `InlineSmallCode` / `MaxInlineLevel` / `FreqInlineSize` | `4000` / `20` / `450` | `4000` / `20` / `450` | Mixin / Codec ラッパー層を貫通（`LoopUnrollLimit=100`） |
| **C2 JIT** | `LoopStripMiningIter` / `ShortLoop` / `AutoBoxCacheMax` | `4096` / `256` / `2048` | `4096` / `256` / `4096` | `16×16×16` チャンク断面・`16×16` 列ループに整合（`EliminateAllocationArraySizeLimit=128`） |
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
java -Xms2G -Xmx2G -XX:+UseG1GC -XX:StratumProfile=server -cp benchmarks HighLoadStressBench

# Google Cloud 使い捨て隔離 VM でのクリーンベンチマーク（完了後に VM を自動削除）
bash scripts/gcp-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --suite all --heaps "4G 8G"

# 5 段階漸進負荷 PaperMC 1.21.4 スケーリングテスト（L1〜L5 × 6 JVM/GC 構成・計 30 本）
bash scripts/gcp-paper-scaling-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot
bash scripts/gcp-lto-pgo-bench.sh --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a --machine-type c3d-standard-8 --spot --paper-heap 8G
```
