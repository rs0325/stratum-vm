# Stratum VM 25 — ベンチマーク＆検証レポート

[English (docs/BENCHMARKS.md)](BENCHMARKS.md) | **日本語**

本ドキュメントは、**Stratum VM 25 `v25.0.0`**（OpenJDK `25.0.6` LTS ベース、`stratum-25` ブランチ、JVM 統合コミット `e61da13906` にて計測）と標準 **Eclipse Temurin `25.0.5.1+2-LTS`** の再現可能なベンチマークおよび CI 検証結果をまとめたものです。

サーバー・マルチスレッドストレス・マイクロベンチマークおよび AOTCache 計測はすべて背景負荷ノイズを排除するため **Google Cloud 隔離環境（`c3d-standard-8` Spot）** で実施し、あわせて **GitHub Actions** による **Linux x64 / Windows x64** 両プラットフォームの 9 段階フルスモーク検証結果を記録しています。

---

## 1. 計測環境・ビルド時間・バイナリサイズ

### 1.1 ハードウェア＆ソフトウェア環境（Google Cloud 隔離環境）

| 項目 | 内容 |
| :--- | :--- |
| **インスタンス / CPU** | Google Cloud `c3d-standard-8` Spot — AMD EPYC 9B14（Genoa Zen 4, 8 vCPU, 4C / 8T, 32 MiB L3, AVX-512） |
| **メモリ / ディスク** | 31 GiB RAM, ルートボリューム 145 GB（Swap 0 B） |
| **OS / カーネル** | Ubuntu 24.04.5 LTS (Noble Numbat), Linux `7.0.0-1021-gcp` (amd64) |
| **比較ベースライン** | Eclipse Temurin `25.0.5.1+2-LTS`（`OpenJDK 64-Bit Server VM Temurin-25.0.5.1+2-LTS`） |
| **Stratum VM 25** | `25.0.6+-stratum`（`Stratum VM 64-Bit Server VM`, `stratum-25` ブランチ, コミット `e61da13906`） |
| **Minecraft サーバー** | PaperMC `1.21.4` build `#232`（`paper-1.21.4-232.jar`, `8G` ヒープ） |

### 1.2 ビルド時間および `libjvm.so` バイナリサイズ（GCP Zen 4, 8 vCPU）

| ビルド構成 | ビルド時間 | `libjvm.so` サイズ | 備考 |
| :--- | ---: | ---: | :--- |
| **Eclipse Temurin `25.0.5.1+2-LTS`** | *（配布バイナリ）* | `29M` | 上流リファレンスバイナリ |
| **Stratum VM 25 Standard**（`-O3`） | `505 s` | `28M` | 標準 GCC リリースビルド |
| **Stratum VM 25 `--lto`** | `491 s` | **`24M`** | HotSpot `--enable-jvm-feature-link-time-opt` |
| **Stratum VM 25 `--lto --pgo`** | `1,266 s` *（A/B）* / `1,269 s` *（スケーリング）* | `25M` | Minecraft ワークロード訓練 2 段階 GCC PGO + LTO |

---

## 2. 5 段階漸進負荷 PaperMC 1.21.4 スケーリング＆JEP 514/515 `AOTCache`（GCP Zen 4）

[scripts/gcp-paper-scaling-bench.sh](../scripts/gcp-paper-scaling-bench.sh) により、使い捨て隔離 VM 上で **5 段階の負荷 × 6 JVM/GC 構成 = 計 30 本** および JEP 514/515 `AOTCache` 起動計測 4 本を自動実行しました（`Stratum VM 25 --lto --pgo`, `8G` ヒープ, `seed=424242`, `spigot.yml` `max-entity-collisions: 16`, `timeout-time: 600`）。

### 2.1 5 段階の負荷定義（`L1` → `L5`）

各段階ともバイト単位で同一の決定的事前生成ワールドから開始しています：

| 段階 | 位置づけ | 強制読込チャンク | 召喚エンティティ | アクティブホッパー | 走行トロッコ | `randomTickSpeed`・Tick データパック負荷 | 無制限 Sprint |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- | ---: |
| **L1** | **標準高負荷** | 1,024 (`32×32`) | 320 | 0 | 0 | `rts=60`; ArmorStand 200 `tp`+NBT + Villager 120 パーティクル | 300 ticks |
| **L2** | **混雑 SMP** | 2,304 (`48×48`) | 800 | 256 (128 ペア) | 0 | `rts=120`; +AS 250 / Villager 300 / Zombie 150 / Cow 100 + セレクタ集計 | 200 ticks |
| **L3** | **ピーク SMP** | 4,096 (`64×64`) | 1,600 | 512 (256 ペア) | 48 | `rts=240`; +AS 350 / Villager 650 / Zombie 350 / Cow 250 + 近接走査 + パワードレール | 150 ticks |
| **L4** | **過負荷 / レイド** | 4,096 (`64×64`) | 2,800 | 1,024 (512 ペア) | 96 | `rts=400`; +AS 500 / Villager 1,100 NBT 書換 / Zombie 700 / Cow 500 セレクタ走査 | 100 ticks |
| **L5** | **極限耐久** | 6,400 (`80×80`) | 4,500 | 1,536 (768 ペア) | 128 | `rts=600`; +AS 800 / Villager 1,700 / Zombie 1,100 NBT 書換 / Cow 700 / 永続 Item 200 | 80 ticks |

各ランは「起動 → 10 秒ウォームアップ → **28 秒の実時間 `/mspt` + `/tps` 計測** → **無制限 `/tick sprint`** → **`save-all flush`** → `stop`」で実行し、**全 30/30 本が正常終了（`rc=0`）** しました。

### 2.2 全 5 段階 × 6 構成 計測マトリクス（`8G` ヒープ, GCP Zen 4）

#### Tier L1 — 標準高負荷（`1,024` チャンク, 召喚 `320` エンティティ, ホッパー `0`）

| 構成 | `rc` | 起動 (s) | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | `1m` TPS | Sprint `300t` (`ms/t` / 最大 TPS) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 停滞 | 最終ヒープ |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.17 | 7.89 ms | `6.6 / 5.8 / 8.2` | 20.00 | 6.72 ms (`148.0`) | 1.48 s | 17 / `80.714` / `308.74 ms` | 0.070 ms | 20 (`0`) | 0 | 415.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.15 | 11.27 ms | `7.4 / 6.4 / 13.7` | 20.00 | 5.44 ms (`183.0`) | 1.47 s | 36 / `0.015` / `0.37 ms` | — | 43 (`0`) | 0 | 636.0 MB |
| **Stratum 25 G1GC** | 0 | 8.21 | 7.89 ms | **`6.4 / 5.4 / 8.1`** | 20.00 | 4.78 ms (`209.0`) | 1.60 s | 21 / `31.063` / `180.63 ms` | 0.046 ms | 36 (`0`) | 0 | 425.0 MB |
| **Stratum 25 G1GC + COH** | 0 | **8.17** | 7.91 ms | `6.4 / 5.3 / 25.4` | 20.00 | **4.42 ms (`226.0`, -34.2%)** | **1.18 s** | 20 / **`30.850`** / **`168.12 ms`** | **`0.038 ms`** | 37 (`0`) | 0 | **396.0 MB** |
| **Stratum 25 GenZGC + COH** | 0 | 11.07 | 9.33 ms | `7.2 / 6.2 / 10.0` | 19.22 | 5.58 ms (`179.0`) | 1.35 s | 39 / `0.022` / **`0.35 ms`** | — | 46 (`0`) | 0 | 524.0 MB |
| **Stratum 25 GenShen + COH** | 0 | 8.84 | 8.54 ms | `6.7 / 5.4 / 14.4` | 20.00 | 6.01 ms (`166.0`) | 1.40 s | 24 / `0.919` / `3.63 ms` | — | 29 (`0`) | 0 | 491.0 MB |

#### Tier L2 — 混雑 SMP（`2,304` チャンク, 召喚 `800` エンティティ, ホッパー `256`）

| 構成 | `rc` | 起動 (s) | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | `1m` TPS | Sprint `200t` (`ms/t` / 最大 TPS) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 停滞 | 最終ヒープ |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.45 | 22.78 ms | `16.0 / 13.2 / 20.4` | 19.20 | 18.31 ms (`54.0`) | 2.76 s | 21 / `195.914` / `695.23 ms` | 0.176 ms | 25 (`0`) | 0 | 1,760.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.19 | 27.29 ms | `17.5 / 15.1 / 32.3` | 19.16 | 15.76 ms (`63.0`) | 2.94 s | 42 / `0.021` / `0.43 ms` | — | 49 (`0`) | 0 | 1,246.0 MB |
| **Stratum 25 G1GC** | 0 | **8.40** | 23.01 ms | **`15.7 / 13.6 / 21.2`** | 19.20 | **13.33 ms (`75.0`, -27.2%)** | **1.83 s (-33.7%)** | 24 / `162.194` / `380.10 ms` | **`0.044 ms`** | 41 (`0`) | 0 | 1,347.0 MB |
| **Stratum 25 G1GC + COH** | 0 | 8.53 | 23.51 ms | `16.1 / 13.9 / 19.1` | 19.20 | 14.44 ms (`69.0`) | 1.92 s | 23 / **`157.361`** / **`368.54 ms (-47.0%)`** | `0.047 ms` | 41 (`0`) | 0 | 1,248.0 MB |
| **Stratum 25 GenZGC + COH** | 0 | 11.16 | 24.02 ms | `16.8 / 14.0 / 20.9` | 19.22 | 14.22 ms (`70.0`) | 1.91 s | 48 / `0.022` / **`0.42 ms`** | — | 55 (`0`) | 0 | **718.0 MB (-42.4%)** |
| **Stratum 25 GenShen + COH** | 0 | 8.83 | 27.09 ms | `17.0 / 14.2 / 22.3` | 19.19 | 14.54 ms (`68.0`) | 1.96 s | 30 / `1.075` / `4.78 ms` | — | 35 (`0`) | 0 | 828.0 MB |

#### Tier L3 — ピーク SMP（`4,096` チャンク, 召喚 `1,600` エンティティ, ホッパー `512`, トロッコ `48`）

| 構成 | `rc` | 起動 (s) | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | `1m` TPS | Sprint `150t` (`ms/t` / 最大 TPS) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 停滞 | 最終ヒープ |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.48 | 52.92 ms | `33.1 / 29.4 / 52.3` | 19.17 | 33.80 ms (`29.0`) | 4.14 s | 25 / `197.551` / `984.29 ms` | 0.219 ms | 29 (`0`) | 0 | 1,158.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.45 | 62.49 ms | `38.4 / 32.0 / 65.5` | 17.78 | 34.05 ms (`29.0`) | 4.37 s | 61 / `0.020` / `0.64 ms` | — | 69 (`0`) | 0 | 1,248.0 MB |
| **Stratum 25 G1GC** | 0 | 8.51 | 52.94 ms | `33.3 / 29.2 / 42.3` | 18.41 | 30.67 ms (`32.0`) | 3.06 s | 27 / **`176.398`** / **`579.53 ms (-41.1%)`** | **`0.047 ms (-78.5%)`** | 43 (`0`) | 0 | 2,397.0 MB |
| **Stratum 25 G1GC + COH** | 0 | 8.67 | 55.51 ms | `33.6 / 29.7 / 43.0` | 18.31 | **30.64 ms (`32.0`, -9.3%)** | **2.67 s (-35.5%)** | 26 / `194.934` / `609.11 ms` | **`0.047 ms (-78.5%)`** | 42 (`0`) | 0 | 2,183.0 MB |
| **Stratum 25 GenZGC + COH** | 0 | 11.58 | 63.73 ms | `36.5 / 30.8 / 43.9` | 17.77 | 33.28 ms (`30.0`) | 3.00 s | 62 / `0.020` / **`0.57 ms`** | — | 70 (`0`) | 0 | 1,516.0 MB |
| **Stratum 25 GenShen + COH** | 0 | 9.19 | 67.81 ms | `41.0 / 35.2 / 54.6` | 17.47 | 36.46 ms (`27.0`) | 2.86 s | 33 / `0.451` / `4.71 ms` | — | 38 (`0`) | 0 | 1,268.0 MB |

#### Tier L4 — 過負荷 / レイドイベント（`4,096` チャンク, 召喚 `2,800` エンティティ, ホッパー `1,024`, トロッコ `96`）

| 構成 | `rc` | 起動 (s) | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | `1m` TPS | Sprint `100t` (`ms/t` / 最大 TPS) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 停滞 | 最終ヒープ |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.57 | 149.92 ms | `160.5 / 26.9 / 474.5` | 14.50 | **115.93 ms (`8.0`)** | 4.20 s | 35 / `192.296` / `1,362.61 ms` | 0.236 ms | 38 (`0`) | 0 | 1,188.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.68 | 158.50 ms | `158.4 / 27.0 / 615.7` | 14.47 | 140.15 ms (`7.0`) | 4.54 s | 92 / `0.016` / `0.95 ms` | — | 100 (`0`) | **4** *(1,275.19 ms)* | 1,676.0 MB |
| **Stratum 25 G1GC** | 0 | 8.50 | 147.74 ms | `163.7 / 39.3 / 532.3` | 14.31 | 116.30 ms (`8.0`) | 3.10 s | 41 / `182.225` / `950.38 ms` | `0.055 ms` | 59 (`0`) | 0 | 1,193.0 MB |
| **Stratum 25 G1GC + COH** | 0 | **8.42** | **147.68 ms** | `163.3 / 39.7 / 552.2` | 14.40 | 117.05 ms (`8.0`) | **3.09 s (-26.4%)** | 39 / **`173.880`** / **`883.07 ms (-35.2%)`** | **`0.052 ms (-78.0%)`** | 54 (`0`) | 0 | **1,137.0 MB** |
| **Stratum 25 GenZGC + COH** | 0 | 11.45 | 166.37 ms | `175.2 / 51.3 / 1131.9` | 13.94 | 133.80 ms (`7.0`, -4.5%) | 3.22 s | 92 / **`0.014`** / **`0.77 ms`** | — | 100 (`0`) | **0 (-100%)** | 1,794.0 MB |
| **Stratum 25 GenShen + COH** | 0 | 9.27 | 166.56 ms | `175.6 / 54.1 / 762.4` | 14.23 | 135.16 ms (`7.0`) | **3.09 s** | 50 / `0.898` / `7.67 ms` | — | 55 (`0`) | **0** | 1,880.0 MB |

#### Tier L5 — 極限ストレステスト（`6,400` チャンク, 召喚 `4,500` エンティティ, ホッパー `1,536`, トロッコ `128`）

| 構成 | `rc` | 起動 (s) | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | `1m` TPS | Sprint `80t` (`ms/t` / 最大 TPS) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 停滞 | 最終ヒープ |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 25 G1GC** | 0 | 8.84 | 189.18 ms | `175.5 / 16.7 / 672.5` | 14.34 | 220.89 ms (`4.0`) | 6.22 s | 39 / `208.692` / `2,110.94 ms` | 0.302 ms | 43 (`0`) | 0 | 1,508.0 MB |
| **Temurin 25 GenZGC** | 0 | 10.82 | 188.61 ms | `170.6 / 24.6 / 2272.2` | 13.93 | 247.10 ms (`4.0`) | 6.45 s | 119 / `0.024` / `1.32 ms` | — | 127 (`0`) | **91** *(14,415.45 ms)* | 2,966.0 MB |
| **Stratum 25 G1GC** | 0 | 9.10 | 208.53 ms | `176.0 / 49.3 / 861.1` | 13.69 | 214.61 ms (`4.0`) | **4.01 s (-35.5%)** | 48 / `256.259` / `1,548.73 ms` | `0.057 ms` | 61 (`0`) | 0 | **1,450.0 MB** |
| **Stratum 25 G1GC + COH** | 0 | 8.93 | 201.28 ms | `175.5 / 29.8 / 984.7` | 13.83 | **210.60 ms (`4.0`, -4.7%)** | 4.69 s | 44 / `247.394` / **`1,440.18 ms (-31.8%)`** | **`0.051 ms (-83.1%)`** | 59 (`0`) | 0 | 1,539.0 MB |
| **Stratum 25 GenZGC + COH** | 0 | 11.85 | 215.71 ms | `175.1 / 49.0 / 1944.6` | 13.58 | 245.60 ms (`4.0`) | 4.30 s | 109 / **`0.017`** / **`0.92 ms`** | — | 116 (`0`) | **7 (-92.3%)** *(7,476.16 ms)* | 1,628.0 MB (-45.1%) |
| **Stratum 25 GenShen + COH** | 0 | 9.57 | 213.04 ms | `175.0 / 61.0 / 1000.8` | 13.38 | 246.80 ms (`4.0`) | 4.43 s | 70 / `0.496` / `10.10 ms` | — | 75 (`0`) | **0 (-100%)** | 2,264.0 MB |

### 2.3 JEP 514/515 `AOTCache` 起動時間比較（PaperMC 1.21.4 `L1`, `8G` ヒープ）

| 構成 | フェーズ | フラグ | 起動時間 (s) | `rc` | 訓練実行比 |
| :--- | :--- | :--- | ---: | ---: | ---: |
| **Stratum 25 G1GC (`stratum-g1-aot`)** | 訓練（Train） | `-XX:AOTCacheOutput=...` | `8.50 s` | 0 | — |
| **Stratum 25 G1GC (`stratum-g1-aot`)** | 適用（Cached） | `-XX:AOTCache=...` | **`5.94 s`** | 0 | **`-2.56 s`（`-30.1%`）** |
| **Stratum 25 G1GC + COH (`stratum-g1-coh-aot`)** | 訓練（Train） | `-XX:AOTCacheOutput=...` | `8.24 s` | 0 | — |
| **Stratum 25 G1GC + COH (`stratum-g1-coh-aot`)** | 適用（Cached） | `-XX:AOTCache=...` | **`5.91 s`** | 0 | **`-2.33 s`（`-28.3%`）** |

### 2.4 スケーリング結果の考察とトレードオフ

- **JEP 522 `Merge Heap Roots` は `L1`〜`L5` 全域でフラット維持:** Temurin 25 G1 が `0.070 → 0.302 ms`（`+331%`）へ膨張する一方、Stratum 25 `G1+COH` は **`0.038〜0.052 ms`**（**`-45.7%〜-83.1%`、最大 `5.92×` 高速**）を維持し、全段階で G1 STW GC 累計停止時間を **`-31.8%〜-47.0%`** 削減しました。
- **ワールド大型化に伴う `save-all flush` 短縮:** ステージング `libdeflate`＋`zlib-ng` により `L2`〜`L5` で **`-26.4%〜-35.5%`** 短縮（`L5`: `6.22 s → 4.01 s`, 1 回あたり `2.21 秒` 削減）。
- **極限過負荷下での ZGC 停滞削減と GenShen のゼロ停滞:** `8G` ヒープでは Temurin 25 GenZGC が `L4` で `4` 回（`1,275.19 ms`）、`L5` で **`91` 回（`14,415.45 ms`）** の Allocation Stall を起こしました。Stratum 25 `GenZGC+COH` は `L4` で `0` 回、`L5` で **`-92.3%`（`91 → 7` 回, `7,476.16 ms`）**・最終ヒープ **`-45.1%`（`2,966 → 1,628 MB`）** へ改善し、`GenShen+COH` は **全 5 段階で Stall `0` 回**（最大 STW `1.075 ms` 以下）を達成しました。
- **`L4`/`L5` で確認されたトレードオフ:**
  - `L1`〜`L3` では Stratum G1/G1+COH が無制限 Sprint MSPT で **`-9.3%〜-34.2%`** 優位でした。一方、単一スレッドのエンティティ・ホッパー処理が 100 ms/tick を大きく超過する `L4`/`L5` では、Stratum G1/G1+COH は `L5` Sprint MSPT（`210.60` vs `220.89 ms`）・STW 累計（`-31.8%〜-35.2%`）・`Merge Roots`・`save-all` で大きく上回る反面、`L5` 実時間 `5s` 平均（`201.28〜208.53 ms` vs `189.18 ms`）および `L5` 単発最大 GC 停止（`247.394〜256.259 ms` vs `208.692 ms`）では Temurin G1 が下回る場面がありました。
  - `GenShen+COH` はサブミリ秒停止（最大 `0.451〜1.075 ms`）と停滞ゼロを引き換えに、`L3`〜`L5` の定常/Sprint MSPT が G1+COH より高め（例: `L3` Sprint `36.46 ms` vs `30.64 ms`）になります。
  - OpenJDK 25 上流で ICStubs 撤廃が取り込み済みのため、Temurin 25・Stratum 25 ともに全 30 本で `ICBufferFull` セーフポイントは `0` 回でした。

---

## 3. Standard vs `--lto` vs `--lto --pgo` A/B ベンチマーク（GCP Zen 4）

[scripts/gcp-lto-pgo-bench.sh](../scripts/gcp-lto-pgo-bench.sh) により、隔離 `c3d-standard-8` Spot VM 上で **Eclipse Temurin `25.0.5.1+2-LTS`** と **Stratum VM 25 Standard (`std`)**・**`--lto`**・**`--lto --pgo`** を直接比較しました。

### 3.1 シングルスレッドマイクロベンチマーク（`StratumBench`, `2G` ヒープ）

| 項目（`StratumBench`, 1T） | Temurin 25 | Stratum `std` | Stratum `--lto` | Stratum `--lto --pgo` | Stratum 最良 vs Temurin |
| :--- | ---: | ---: | ---: | ---: | ---: |
| `Thread.sleep(50)` avg / p95 / max | `0.09 / 0.10 / 0.10 ms` | `0.05 / 0.07 / 0.07 ms` | **`0.04 / 0.04 / 0.04 ms`** | `0.05 / 0.07 / 0.07 ms` | **超過遅延 -55.6%** |
| `Thread.sleep(10)` avg / p95 / max | `0.08 / 0.09 / 0.10 ms` | `0.03 / 0.06 / 0.07 ms` | **`0.03 / 0.04 / 0.04 ms`** | `0.03 / 0.04 / 0.06 ms` | **超過遅延 -62.5%** |
| `Thread.sleep(5)` avg / p95 / max | `0.07 / 0.08 / 0.11 ms` | **`0.02 / 0.03 / 0.05 ms`** | `0.02 / 0.05 / 0.06 ms` | `0.03 / 0.05 / 0.05 ms` | **超過遅延 -71.4%** |
| `LockSupport.parkNanos(5ms)` avg / p95 / max | `0.07 / 0.08 / 0.09 ms` | **`0.02 / 0.03 / 0.03 ms`** | **`0.02 / 0.03 / 0.03 ms`** | `0.03 / 0.04 / 0.04 ms` | **超過遅延 -71.4%** |
| `System.nanoTime()` | `25.86 ns` (`38.7 M/s`) | `25.87 ns` (`38.6 M/s`) | **`25.85 ns` (`38.7 M/s`)** | `26.51 ns` (`37.7 M/s`) | 同等 |
| JNI 遷移（`Runtime.maxMemory`） | `11.31 ns` (`88.4 M/s`) | `10.86 ns` (`92.0 M/s`) | **`10.42 ns` (`96.0 M/s`)** | `10.59 ns` (`94.4 M/s`) | **遅延 -7.9%（+8.6%）** |
| `libzip` 32KB **Deflate** | `68.7 MB/s` | **`166.5 MB/s`** | `166.3 MB/s` | `152.2 MB/s` | **2.42× 高速化** |
| `libzip` 32KB **Inflate** | `622.4 MB/s` | **`1,340.3 MB/s`** | `1,340.2 MB/s` | `1,251.7 MB/s` | **2.15× 高速化** |
| `AES/CFB8` 4KB **暗号化** | `43.9 MB/s` | `64.2 MB/s` | **`64.4 MB/s`** | `64.2 MB/s` | **1.47× 高速化** |
| `AES/CFB8` 4KB **復号** | `44.5 MB/s` | `630.1 MB/s` | **`630.6 MB/s`** | `625.5 MB/s` | **14.17× 高速化** |
| `DataInputStream.readUTF`（NBT） | `17.09 M/s` | **`45.41 M/s`** | `45.15 M/s` | `44.88 M/s` | **2.66× 高速化** |
| MC Alloc Churn（`128 MB` live） | `11.0 ms` (`0` GCs) | **`10.7 ms`** (`0` GCs) | **`10.7 ms`** (`0` GCs) | `17.6 ms` (`0` GCs) | **-2.7%（`std`/`--lto`）** |

### 3.2 8 スレッド全コア飽和ストレスベンチマーク（`HighLoadStressBench`, `4G` ヒープ）

#### G1GC（`-XX:+UseG1GC`）

| 8 スレッド飽和ワークロード（`4G`, G1GC） | Temurin 25 | Stratum `std` | Stratum `--lto` | Stratum `--lto --pgo` | Stratum 最良 vs Temurin |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **[1] 8T Anvil 32KB 往復圧縮展開** | `47.8 MB/s` | **`324.1 MB/s`** | `320.1 MB/s` | `297.0 MB/s` | **6.78× 高速化** |
| **[2] 8T Netty `AES/CFB8` 4KB 暗号化 / 復号** | `315.3 / 322.2 MB/s` | **`497.1` / `2,370.6 MB/s`** | `493.6` / **`2,442.2 MB/s`** | `495.3 / 2,349.1 MB/s` | **暗号化 1.58× / 復号 7.58×** |
| **[3] 8T NBT `writeUTF+readUTF`** | `38.18 M pairs/s` | `54.86 M pairs/s` | **`58.02 M pairs/s`** | `57.22 M pairs/s` | **1.52× 高速化** |
| **[4] 8T MC Tick 模擬（`Poly+RAM+atan2`）** | `180.74 Mops/s` (`64 B/op`) | `292.18 Mops/s` (`24 B/op`) | **`294.59 Mops/s` (`24 B/op`)** | `292.71 Mops/s` (`24 B/op`) | **1.63× 高速化（割当 -62.5%）** |
| **[5] 8T `RecursiveLock(d=8)+idHash`** | `44.12 Mops/s` | `30.60 Mops/s` | **`50.99 Mops/s`** | `31.17 Mops/s` | **+15.6%（`--lto`）** *（トレードオフ注記あり）* |
| **[6] 8T `DirectByteBuffer` 確保 Churn** | `210.3 K allocs/s` | `507.2 K allocs/s` | **`520.7 K allocs/s`** | `514.7 K allocs/s` | **2.48× 高速化** |
| **[7] 負荷下ジッタ（`20TPS` / `144Hz` / `240Hz`）** | `+0.10 / +0.08 / +0.07 ms` | **`+0.04 / +0.03 / +0.02 ms`** | **`+0.04 / +0.03 / +0.02 ms`** | **`+0.04 / +0.03 / +0.02 ms`** | **2.5×〜3.5× 安定化** |

#### Generational ZGC（`-XX:+UseZGC`）

| 8 スレッド飽和ワークロード（`4G`, ZGC） | Temurin 25 | Stratum `std` | Stratum `--lto` | Stratum `--lto --pgo` | Stratum 最良 vs Temurin |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **[1] 8T Anvil 32KB 往復圧縮展開** | `48.2 MB/s` | `322.3 MB/s` | **`323.0 MB/s`** | `294.6 MB/s` | **6.70× 高速化** |
| **[2] 8T Netty `AES/CFB8` 4KB 暗号化 / 復号** | `237.2 / 321.9 MB/s` | `473.7 / 2,418.7 MB/s` | `481.1 / 2,447.4 MB/s` | **`487.1 / 2,466.0 MB/s`** | **暗号化 2.05× / 復号 7.66×** |
| **[3] 8T NBT `writeUTF+readUTF`** | `43.67 M pairs/s` | `51.98 M pairs/s` | `52.42 M pairs/s` | **`59.15 M pairs/s`** | **1.35× 高速化** |
| **[4] 8T MC Tick 模擬（`Poly+RAM+atan2`）** | `163.58 Mops/s` (`64 B/op`) | `283.11 Mops/s` (`24 B/op`) | `288.57 Mops/s` (`24 B/op`) | **`290.18 Mops/s` (`24 B/op`)** | **1.77× 高速化（割当 -62.5%）** |
| **[5] 8T `RecursiveLock(d=8)+idHash`** | `31.15 Mops/s` | `28.69 Mops/s` | `34.81 Mops/s` | **`38.06 Mops/s`** | **+22.2%（`--lto --pgo`）** |
| **[6] 8T `DirectByteBuffer` 確保 Churn** | `164.3 K allocs/s` | **`502.5 K allocs/s`** | `480.4 K allocs/s` | `480.5 K allocs/s` | **3.06× 高速化** |
| **[7] 負荷下ジッタ（`20TPS` / `144Hz` / `240Hz`）** | `+0.08 / +0.08 / +0.07 ms` | `+0.04 / +0.03 / +0.02 ms` | `+0.04 / +0.03 / +0.03 ms` | **`+0.03 / +0.04 / +0.03 ms`** | **2.0×〜3.5× 安定化** |

> **A/B ストレス計測におけるトレードオフ注記:**
> - **8T `RecursiveLock(d=8)+idHash`（非 COH 時）:** `-XX:+UseCompactObjectHeaders` なしの条件では、`std`（G1 `30.60` / ZGC `28.69`）および `--lto --pgo` G1（`31.17`）が Temurin（G1 `44.12` / ZGC `31.15`）を下回りました。一方、`--lto` G1（`50.99 Mops/s`）および `--lto --pgo` ZGC（`38.06 Mops/s`）は Temurin を上回っています。
> - **`--lto` と `--lto --pgo` の比較:** `--lto` 単体はビルド時間 `491 s`（2 段階 PGO の `1,266 s` より大幅に高速）かつ最小 `libjvm.so`（`24M`）で、G1 や `StratumBench` の複数項目で `--lto --pgo` と同等以上の結果を示しました。`--lto --pgo` は ZGC 側（`HighLoadStressBench` ZGC の NBT/Tick/Lock および PaperMC ZGC MSPT）で明確な優位が見られました。

### 3.3 PaperMC 1.21.4 LTO/PGO A/B 結果（`8G` ヒープ, `1,024` チャンク, `320` エンティティ, `rts=60`, 30 サンプル）

| 構成 | 起動 (s) | MSPT `5s` 平均 | MSPT 最小 | MSPT ピーク最大 | GC 回数 | GC 平均 | GC p99 | GC 最大 |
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

## 4. GitHub Actions クラウド CI 検証結果（Linux x64 / Windows x64）

[.github/workflows/stratum-release.yml](../.github/workflows/stratum-release.yml) にて定義されたビルドおよび 9 段階フルスモーク検証は、**GitHub Actions Run `51055054108`**（統合コミット `e61da13906`）において **Linux x64 (`ubuntu-24.04`)** および **Windows x64 (`windows-2022`)** の両プラットフォームで全項目 PASS しています：

| 段階 | 検証内容 | Linux x64 (`ubuntu-24.04`) | Windows x64 (`windows-2022`) |
| :--- | :--- | :--- | :--- |
| **[1/9]** | バージョン（`25.0.6`, `-internal` なし）、`java.vendor = Stratum VM`、`USE_EXTERNAL_LIBZ := false`、`libsimdsort.so`（`avx2_sort`/`avx2_partition` エクスポート＆`avx2-x86_64-qsort.o` の EVEX 混入 0）/ `simdsort.dll` 存在確認 | PASS | PASS |
| **[2/9]** | ビルド済み JDK 25 `javac` による `StratumSmokeTest`・`StratumBench`・`HighLoadStressBench` コンパイル | PASS | PASS |
| **[3/9]** | `StratumProfile` 18 通りマトリクス（`off`/`client`/`server` × `G1`/`ZGC`/`GenShen` × `std`/`COH`）および明示フラグ優先確認（`-XX:MaxGCPauseMillis=123`） | PASS | PASS |
| **[4/9]** | コア機能フルスモーク（`StratumSmokeTest --mode=core`）＋NMT サマリ出力＋`-Xlog:library` による `simdsort` ロード確認 | PASS | PASS |
| **[5/9]** | `-XX:UseAVX=2` 環境下での VEX-256 `VPCLMULQDQ` CRC32 / CRC32C 正当性検証 | PASS | PASS |
| **[6/9]** | `-XX:+DisableExplicitGC -XX:MaxDirectMemorySize=64M` 下での `DirectByteBuffer` 回収検証（G1 / ZGC / GenShen） | PASS | PASS |
| **[7/9]** | x86_64 AES-NI 8-way `AES/CFB8` と `-XX:-UseAESIntrinsics` 参照実装のビット完全一致検証 | PASS | PASS |
| **[8/9]** | JEP 522 G1 `VerifyBeforeGC` / `VerifyAfterGC`（通常＆COH）＋廃止互換フラグ許容確認（`-XX:G1UpdateBufferSize=256 -XX:+DeferInitialCardMark`） | PASS | PASS |
| **[9/9]** | JEP 514/515 `AOTCache` JAR 往復検証（`-XX:AOTCacheOutput` → `-XX:AOTCache`、`StratumProfile=server`, 通常＆COH） | PASS | PASS |

---

## 5. ベンチマークの再現方法

```bash
# 1. Google Cloud 隔離環境 5 段階 PaperMC 1.21.4 スケーリング＋JEP 514/515 AOTCache（VM 自動削除）
bash scripts/gcp-paper-scaling-bench.sh \
  --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a \
  --machine-type c3d-standard-8 --spot --aot-boot

# 2. Google Cloud 隔離環境 Standard vs --lto vs --lto --pgo A/B 計測（VM 自動削除）
bash scripts/gcp-lto-pgo-bench.sh \
  --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a \
  --machine-type c3d-standard-8 --spot --paper-heap 8G

# 3. ローカル 8 スレッド高負荷ストレスベンチマーク
javac benchmarks/HighLoadStressBench.java
java -Xms4G -Xmx4G -XX:+UseG1GC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
  -cp benchmarks HighLoadStressBench

# 4. ローカル シングルスレッドマイクロベンチマーク
javac benchmarks/StratumBench.java
java -Xms2G -Xmx2G -XX:+UseZGC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
  -cp benchmarks StratumBench
```
