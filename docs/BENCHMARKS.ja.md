# Stratum VM `v1.0.0` — ベンチマーク＆検証レポート

[English (docs/BENCHMARKS.md)](BENCHMARKS.md) | **日本語**

本ドキュメントは、最新正式リリース **Stratum VM `v1.0.0`**（`stratum-21`, OpenJDK `21.0.14` LTS ベース）と標準 **Eclipse Temurin `21.0.13.1+2-LTS`** の再現可能なベンチマーク・検証結果をまとめたものです。

サーバーおよびマルチスレッド計測はすべて他作業による負荷ノイズを排除するため **Google Cloud 隔離環境（`c3d-standard-8`）** で実施し、あわせて **Windows 11 x64 ネイティブ** での動作検証および SIMD ベンチマークを記録しています。

---

## 1. 計測環境と `v1.0.0` ビルド情報

| 項目 | 環境 A: Google Cloud 隔離環境（Linux x64） | 環境 B: ネイティブ Windows 11 x64 |
| :--- | :--- | :--- |
| **インスタンス / CPU** | `c3d-standard-8` Spot — AMD EPYC 9B14（Genoa Zen 4, 8 vCPU, 32 MiB L3, AVX-512） | AMD Ryzen 7 5700X（Zen 3, 8C / 16T, AVX2 + FMA + AES-NI） |
| **メモリ** | 31 GiB RAM | 64 GB DDR4 |
| **OS / カーネル** | Ubuntu 24.04 LTS, Linux `7.0.0-1021-gcp` (amd64) | Windows 11 (amd64), ネイティブ NTFS |
| **比較ベースライン** | Eclipse Temurin `21.0.13.1+2-LTS`（`libjvm.so` `27.06 MB`） | 同一ビルド比較（`UseSIMDForArraySort=false`）/ 標準 Temurin 21 |
| **Stratum VM `v1.0.0`** | GCC `--lto --pgo`（`.gcda` `1,551` 個、`libjvm.so` **`24.05 MB` `-11.1%`**、`libsimdsort.so` `299.8 KB`） | MSVC 19.44（`jvm.dll` `15 MB`、**`simdsort.dll` `266 KB`**、64-bit CDS `classes.jsa` `15 MB`） |

---

## 2. 5 段階漸進負荷 PaperMC 1.21.4 サーバースケーリング（`L1`〜`L5`, GCP Zen 4）

[scripts/gcp-paper-scaling-bench.sh](../scripts/gcp-paper-scaling-bench.sh) により、使い捨て隔離 VM（`c3d-standard-8` Spot）上で **5 段階の負荷 × 6 JVM/GC 構成 = 計 30 本** を自動連続計測しました（PaperMC `1.21.4` build `#232`, `8G` ヒープ, `seed=424242`, `spigot.yml` `max-entity-collisions: 16`, `timeout-time: 600`）。

### 2.1 5 段階の負荷定義（`L1` 標準高負荷 → `L5` 極限ストレステスト）

各段階とも事前生成したバイト単位で同一の決定的ワールドから開始し、強制読込チャンク数・エンティティ総数を実測確認しています：

| 段階 | 位置づけ | 強制読込チャンク | 召喚 / 検証済総エンティティ | アクティブホッパー | 走行トロッコ | `randomTickSpeed`・Tick データパック負荷 | 無制限 Sprint |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- | ---: |
| **L1** | **標準高負荷** | 1,024 (`32×32`) | 320 / 772 | 0 | 0 | `rts=60`; ArmorStand 200 `tp`+NBT + Villager 120 パーティクル | 300 ticks |
| **L2** | **混雑 SMP** | 2,304 (`48×48`) | 800 / 1,396 | 256 (128 ペア) | 0 | `rts=120`; +Zombie/Cow 水流アリーナ衝突 + Villager セレクタ集計 | 200 ticks |
| **L3** | **ピーク SMP（50 ms 境界付近）** | 4,096 (`64×64`) | 1,600 / 2,349 | 512 (256 ペア) | 48 | `rts=240`; +Villager 650 + Zombie 近接走査 + パワードレール走行 | 150 ticks |
| **L4** | **過負荷 / レイド（予算 2 倍超）** | 4,096 (`64×64`) | 2,800 / 3,583 | 1,024 (512 ペア) | 96 | `rts=400`; +Villager 1,100 NBT 連続書換 + Cow セレクタ走査 | 100 ticks |
| **L5** | **極限耐久（予算 4 倍超）** | 6,400 (`80×80`) | 4,500 / 5,706 | 1,536 (768 ペア) | 128 | `rts=600`; +水流 Item 200 + Zombie NBT 書換 + 6,400 チャンク保存 | 80 ticks |

全 30 本とも同一手順（起動 → 10 秒ウォームアップ → **28 秒の実時間 `/mspt` + `/tps` 計測** → **無制限 `/tick sprint`**（スリープなし 100% 飽和）→ **`save-all flush`** → `stop`）で完走（全 30 本 `rc=0`）。

### 2.2 全 5 段階 × 6 JVM/GC 計測マトリクス（`8G` ヒープ, GCP Zen 4）

#### Tier L1 — 標準高負荷（`1,024` チャンク, `772` エンティティ, ホッパー `0`）

| 構成 | 起動 | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | Sprint `300t` (`ms/t`) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 最終ヒープ | 停滞 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.40 s | 7.90 ms | `6.9 / 5.7 / 22.9` | 4.79 ms (`208.8 TPS`) | 1.49 s | 26 / `96.62` / `372.7 ms` | 0.114 ms | 112 (**42**) | 707 MB | 0 |
| **Temurin 21 GenZGC** | 10.42 s | 9.37 ms | `9.5 / 8.5 / 11.1` | 5.59 ms (`178.9 TPS`) | 1.46 s | 33 / `0.013` / `0.34 ms` | — | 111 (**39**) | 1,000 MB | 0 |
| **Stratum G1GC (JEP 522)** | 8.09 s | 7.84 ms | `6.6 / 5.1 / 24.2` | 4.94 ms (`202.4 TPS`) | 1.18 s | 19 / **`38.74`** / `176.9 ms` | **`0.039 ms`** | 30 (`0`) | 429 MB | 0 |
| **Stratum G1GC + COH** | **7.70 s** | **7.30 ms** | `6.7 / 5.1 / 28.5` | **4.62 ms (`216.5 TPS`)** | 1.10 s | **15** / `54.79` / **`172.7 ms`** | **`0.043 ms`** | **22 (`0`, -80%)** | **406 MB** | 0 |
| **Stratum GenZGC + COH** | 11.34 s | 8.31 ms | `6.6 / 5.8 / 8.8` | 5.61 ms (`178.3 TPS`) | 1.13 s | 36 / **`0.011`** / **`0.29 ms`** | — | 43 (`0`) | 666 MB | 0 |
| **Stratum GenShen + COH** | 8.29 s | 7.56 ms | **`6.0 / 5.1 / 7.5`** | 4.85 ms (`206.2 TPS`) | **1.06 s** | 32 / `0.312` / `2.22 ms` | — | 37 (`0`) | 707 MB | 0 |

#### Tier L2 — 混雑 SMP（`2,304` チャンク, `1,396` エンティティ, ホッパー `256`）

| 構成 | 起動 | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | Sprint `200t` (`ms/t`) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 最終ヒープ | 停滞 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.56 s | 15.79 ms | `13.5 / 12.0 / 20.2` | 11.31 ms (`88.4 TPS`) | 2.64 s | 28 / `249.93` / `720.7 ms` | 0.146 ms | 118 (**50**) | 1,477 MB | 0 |
| **Temurin 21 GenZGC** | 10.65 s | 18.89 ms | `18.6 / 13.7 / 24.0` | 13.83 ms (`72.3 TPS`) | 2.75 s | 47 / `0.014` / `0.46 ms` | — | 134 (**49**) | 2,290 MB | 0 |
| **Stratum G1GC (JEP 522)** | 8.17 s | 15.71 ms | `13.4 / 11.9 / 18.6` | 11.61 ms (`86.1 TPS`) | 1.91 s | 24 / **`121.25`** / `321.3 ms` | **`0.042 ms`** | 39 (`0`) | 1,110 MB | 0 |
| **Stratum G1GC + COH** | **8.12 s** | **15.44 ms** | **`13.0 / 11.8 / 17.7`** | **11.09 ms (`90.2 TPS`)** | **1.79 s (-32%)** | **18** / `133.94` / **`300.9 ms`** | **`0.043 ms`** | **23 (`0`, -81%)** | 1,027 MB | 0 |
| **Stratum GenZGC + COH** | 11.12 s | 17.26 ms | `14.2 / 12.8 / 17.3` | 12.77 ms (`78.3 TPS`) | 1.83 s | 50 / **`0.013`** / **`0.42 ms`** | — | 57 (`0`) | 826 MB | 0 |
| **Stratum GenShen + COH** | 8.46 s | 19.45 ms | `14.1 / 12.1 / 29.0` | 12.55 ms (`79.7 TPS`) | 1.89 s | 40 / `0.819` / `4.25 ms` | — | 45 (`0`) | **787 MB** | 0 |

#### Tier L3 — ピーク SMP・50 ms 境界付近（`4,096` チャンク, `2,349` エンティティ, ホッパー `512`, トロッコ `48`）

| 構成 | 起動 | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | Sprint `150t` (`ms/t`) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 最終ヒープ | 停滞 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.72 s | 43.31 ms | `31.6 / 28.8 / 35.6` | 29.97 ms (`33.4 TPS`) | 4.15 s | 35 / `458.97` / `1,027.7 ms` | 0.231 ms | 132 (**57**) | 1,157 MB | 0 |
| **Temurin 21 GenZGC** | 10.96 s | 44.79 ms | `30.9 / 28.3 / 35.0` | 28.99 ms (`34.5 TPS`) | 4.43 s | 62 / `0.014` / `0.57 ms` | — | 147 (**48**) | 1,184 MB | 0 |
| **Stratum G1GC (JEP 522)** | **8.29 s** | **41.45 ms** | `31.1 / 28.8 / 35.5` | 29.40 ms (`34.0 TPS`) | 2.71 s | 29 / **`148.29 (-68%)`** / **`505.3 ms`** | **`0.041 ms (-82%)`** | 47 (`0`) | 2,050 MB | 0 |
| **Stratum G1GC + COH** | 8.41 s | 41.91 ms | `29.6 / 27.0 / 34.1` | 28.47 ms (`35.1 TPS`) | 2.75 s | **22** / `193.52` / `511.7 ms` | **`0.051 ms`** | **29 (`0`, -78%)** | 2,041 MB | 0 |
| **Stratum GenZGC + COH** | 11.35 s | 52.39 ms | `33.0 / 30.1 / 37.4` | 31.41 ms (`31.8 TPS`) | **2.68 s (-40%)** | 63 / **`0.013`** / **`0.52 ms`** | — | 71 (`0`) | 1,260 MB | 0 |
| **Stratum GenShen + COH** | 8.93 s | 48.49 ms | **`28.5 / 25.2 / 54.2`** | **27.23 ms (`36.7 TPS`, -9.1%)** | 3.01 s | 47 / `0.552` / `4.95 ms` | — | 52 (`0`) | 2,019 MB | 0 |

#### Tier L4 — 過負荷 / レイドイベント（`4,096` チャンク, `3,583` エンティティ, ホッパー `1,024`, トロッコ `96`）

| 構成 | 起動 | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | Sprint `100t` (`ms/t`) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 最終ヒープ | 停滞 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.90 s | 132.84 ms | `121.3 / 96.5 / 166.2` | 107.80 ms (`9.3 TPS`) | 4.29 s | 52 / `367.80` / `1,312.9 ms` | 0.215 ms | 145 (**53**) | 994 MB | 0 |
| **Temurin 21 GenZGC** | 11.00 s | 148.74 ms | `163.0 / 122.9 / 573.6` | 117.33 ms (`8.5 TPS`) | 4.30 s | 98 / `0.021` / `0.95 ms` | — | 182 (**45**) | 1,622 MB | **2** *(288 ms)* |
| **Stratum G1GC (JEP 522)** | 8.72 s | **129.08 ms** | **`114.9 / 94.0 / 150.7`** | **102.53 ms (`9.8 TPS`, -4.9%)** | 3.15 s | 45 / **`181.09 (-51%)`** / `1,003.2 ms` | **`0.055 ms (-74%)`** | 55 (`0`) | 2,303 MB | 0 |
| **Stratum G1GC + COH** | **8.49 s** | 130.11 ms | `116.9 / 100.3 / 141.9` | 104.14 ms (`9.6 TPS`) | **2.63 s (-39%)** | **39** / `211.16` / **`963.3 ms`** | **`0.059 ms`** | **45 (`0`, -69%)** | 2,171 MB | 0 |
| **Stratum GenZGC + COH** | 11.59 s | 144.80 ms | `156.2 / 116.6 / 646.8` | 113.18 ms (`8.8 TPS`) | 2.90 s | 94 / **`0.013`** / **`0.77 ms`** | — | 101 (`0`) | 1,828 MB | **0 (-100%)** |
| **Stratum GenShen + COH** | 9.19 s | 141.44 ms | `136.8 / 98.4 / 367.5` | 106.46 ms (`9.4 TPS`) | 2.98 s | 77 / `0.457` / `8.75 ms` | — | 82 (`0`) | **1,011 MB** | **0** |

#### Tier L5 — 極限ストレステスト（`6,400` チャンク, `5,706` エンティティ, ホッパー `1,536`, トロッコ `128`）

| 構成 | 起動 | 実時間 `5s` 平均 | 実時間 `10s` (`avg/min/max`) | Sprint `80t` (`ms/t`) | `save-all` | STW GC (`回数` / 最大 / 累計) | G1 `Merge Roots` | セーフポイント (`IC`) | 最終ヒープ | 停滞 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Temurin 21 G1GC** | 8.94 s | 210.79 ms | `177.1 / 133.5 / 1393.2` | 210.09 ms (`4.8 TPS`) | 6.52 s | 61 / `339.57` / `2,002.5 ms` | 0.246 ms | 167 (**50**) | 1,269 MB | 0 |
| **Temurin 21 GenZGC** | 11.55 s | 222.29 ms | `176.2 / 143.2 / 2309.6` | 235.38 ms (`4.2 TPS`) | 6.43 s | 120 / `0.023` / `1.20 ms` | — | 200 (**42**) | 2,678 MB | **62** *(13.84 s!)* |
| **Stratum G1GC (JEP 522)** | **8.63 s** | **209.28 ms** | `177.4 / 200.6 / 1388.5` | **205.44 ms (`4.9 TPS`)** | 4.25 s | 50 / **`248.50 (-27%)`** / `1,666.0 ms` | **`0.058 ms (-76%)`** | 59 (`0`) | 1,974 MB | 0 |
| **Stratum G1GC + COH** | 8.85 s | 210.59 ms | `176.9 / 199.1 / 1311.5` | 206.22 ms (`4.8 TPS`) | **3.94 s (-40%)** | **45** / `268.18` / **`1,580.4 ms`** | **`0.067 ms`** | **47 (`0`, -72%)** | 1,442 MB | 0 |
| **Stratum GenZGC + COH** | 11.83 s | 222.12 ms | `175.6 / 170.5 / 1939.0` | 218.97 ms (`4.6 TPS`, **-7.0%**) | 4.53 s | 107 / **`0.025`** / **`0.95 ms`** | — | 114 (`0`) | **1,430 MB (-47%)** | **9 (-85.5%)** *(5.50 s)* |
| **Stratum GenShen + COH** | 9.31 s | 220.79 ms | `176.6 / 208.1 / 2023.0` | 213.74 ms (`4.7 TPS`) | 4.47 s | 93 / **`0.541`** / **`11.88 ms (-99.4%)`** | — | 98 (`0`) | 1,815 MB | **0 (-100%)** |

### 2.3 5 段階横断 MSPT・実効 TPS / 理論最大 TPS 比較サマリ（`L1`〜`L5`）

Paper の `/tps` 1 分値は初期値 `20.0` からの指数移動平均で減衰が遅れるため、下表の実効 TPS は実測 MSPT から算出した瞬時値（`min(20.0, 1000 / MSPT)`）、最大 TPS は無制限 `tick sprint` からの算出値（`1000 / sprint_mspt`）を示します：

| 段階 | 指標 | Temurin G1 | Temurin GenZGC | Stratum 最速構成 | 同 GC Temurin 比 |
| :--- | :--- | ---: | ---: | :--- | :--- |
| **L1** *(1k ch / 772 ent)* | 定常 `10s` MSPT / 実効 TPS | `6.9 ms` (`20.0 TPS`) | `9.5 ms` (`20.0 TPS`) | **GenShen+COH `6.0 ms`** (`G1` / `ZGC+COH` `6.6 ms`) | **-13.0%** vs G1 / **-30.5%** vs GenZGC |
| | Sprint MSPT / 最大 TPS | `4.79 ms` (`208.8 TPS`) | `5.59 ms` (`178.9 TPS`) | **G1+COH `4.62 ms` (`216.5 TPS`)** | **最大 TPS +3.7%**（`ZGC+COH` `-0.4%` 同等） |
| **L2** *(2.3k ch / 1.4k ent)* | 定常 `10s` MSPT / 実効 TPS | `13.5 ms` (`20.0 TPS`) | `18.6 ms` (`20.0 TPS`) | **G1+COH `13.0 ms`** (`ZGC+COH` `14.2 ms`) | **-3.7%** vs G1 / **-23.7%** vs GenZGC |
| | Sprint MSPT / 最大 TPS | `11.31 ms` (`88.4 TPS`) | `13.83 ms` (`72.3 TPS`) | **G1+COH `11.09 ms` (`90.2 TPS`)** | **最大 TPS +2.0%** / **ZGC +8.3%** (`78.3 TPS`) |
| **L3** *(4.1k ch / 2.3k ent)* | 定常 `10s` MSPT / 実効 TPS | `31.6 ms` (`20.0 TPS`) | `30.9 ms` (`20.0 TPS`) | **GenShen+COH `28.5 ms`** (`G1+COH` `29.6 ms`) | **-9.8%** vs G1（`G1+COH` `-6.3%`） |
| | Sprint MSPT / 最大 TPS | `29.97 ms` (`33.4 TPS`) | `28.99 ms` (`34.5 TPS`) | **GenShen+COH `27.23 ms` (`36.7 TPS`)** | **最大 TPS +10.1%**（`G1+COH` `+5.3%`・`ZGC+COH` `-7.7%`） |
| **L4** *(4.1k ch / 3.6k ent)* | 定常 `10s` MSPT / 実効 TPS | `121.3 ms` (`8.2 TPS`) | `163.0 ms` (`6.1 TPS`) | **G1 `114.9 ms` (`8.7 TPS`)** (`G1+COH` `116.9 ms`) | **実効 TPS +5.6%** / **-4.2%** vs GenZGC (`156.2 ms`) |
| | Sprint MSPT / 実効 TPS | `107.80 ms` (`9.3 TPS`) | `117.33 ms` (`8.5 TPS`) | **G1 `102.53 ms` (`9.8 TPS`)** (`G1+COH` `9.6 TPS`) | **過負荷 TPS +5.1%** / **ZGC +3.7%** (`8.8 TPS`) |
| **L5** *(6.4k ch / 5.7k ent)* | 定常 `10s` MSPT / 実効 TPS | `177.1 ms` (`5.6 TPS`) | `176.2 ms` (`5.7 TPS`) | 全構成 `175.6〜177.4 ms` (`5.6〜5.7 TPS`) | 定常平均は同等・最大スパイク縮小（`1,393→1,311 ms`, ZGC `2,310→1,939 ms`） |
| | Sprint MSPT / 実効 TPS | `210.09 ms` (`4.8 TPS`) | `235.38 ms` (`4.2 TPS`) | **G1 `205.44 ms` (`4.9 TPS`)** (`ZGC+COH` `218.97 ms`) | **過負荷 TPS +2.3%** / **ZGC +7.5%**（`GenShen` は Temurin ZGC 比 `+10.1%`） |

### 2.4 高負荷スケーリングの知見と用途別推奨 GC

> - **JEP 522 `Merge Heap Roots` は 6.25 倍チャンク・7.4 倍エンティティでもフラット維持:** Temurin G1 が `0.114 → 0.246 ms`（`+116%`）へ膨張するのに対し、Stratum G1（JEP 522）は全段階で **`0.039〜0.058 ms`** に張り付きます（**`2.9×`〜`5.6×` 高速・`-66〜-82%`**）。
> - **G1 最大フリーズを 51〜68% 圧縮（`L1`〜`L4`）:** Temurin G1 が `250 ms`（L2）・**`459 ms`（L3）**・`368 ms`（L4）の単発フリーズを起こしたのに対し、Stratum G1 は `121 ms`・**`148 ms`（-68%）**・`181 ms`（-51%）へ大幅短縮し、L1〜L3 の累計 GC 時間も `-51〜-58%` 削減。
> - **L4〜L5 で露呈した ZGC Allocation Stall 差と GenShen+COH のゼロ停滞:** `8G` ヒープでは Temurin GenZGC が L4 で `2 回（288 ms）`、**L5 で `62 回（計 13.84 秒・最大 2.06 秒）`** の Allocation Stall を起こしました。Stratum GenZGC+COH は L4 で停滞 `0`・L5 で **`-85.5%`（`62 → 9` 回）**・実ヒープ **`-46.6%`（`2,678 → 1,430 MB`）** を達成。さらに **Stratum GenShen+COH は L1〜L5 全段階で Stall / Degenerated / Full GC 完全ゼロ**（最大停止 `0.82 ms` 以下）を達成しました。
> - **ワールド大型化ほど広がる `save-all flush` 高速化（最大 -40%）:** ステージング `libdeflate`＋`zlib-ng` により、L5（6,400 チャンク）の保存が `6.52 s → 3.94 s`（**`-39.6%`、1 回あたり `2.58 秒` 短縮**）。
> - **全 20 本で `VM_ICBufferFull` 0 回＆CodeCache スラッシングなし:** Temurin は毎回 `39〜57 回` の `ICBufferFull` セーフポイントと L4〜L5 での約 `22.5 MB` CodeCache 追い出しを起こしましたが、Stratum は全本 `0` 回（`G1+COH` 総セーフポイント `22〜47 回`, **`-69〜-81%`**）で安定動作。
> - **用途別推奨 GC:**
>   - **総合スループット・保存速度・セーフポイント最小重視（`L1`〜`L5`）:** `-XX:+UseG1GC -XX:+UseCompactObjectHeaders`
>   - **8G ヒープ＆極限過負荷下でのサブミリ秒停止＆Stall ゼロ重視（`L3`〜`L5`）:** `-XX:+UseShenandoahGC -XX:ShenandoahGCMode=generational -XX:+UseCompactObjectHeaders`
>   - **マイクロ秒級（`11〜25 µs`）極小停止重視（`L1`〜`L4` または `12G+` ヒープ）:** `-XX:+UseZGC -XX:+UseCompactObjectHeaders`

---

## 3. 8 スレッド全コア飽和ストレスベンチマーク（`HighLoadStressBench`, GCP Zen 4）

`HighLoadStressBench --threads=8`（`4G` ヒープ・8 vCPU 全飽和）における **Temurin `21.0.13.1` G1GC** と **Stratum `v1.0.0`（`--lto --pgo`）G1GC / G1GC+COH** の比較：

| 8 スレッド飽和ワークロード（`4G` ヒープ, GCP Zen 4） | Temurin `21.0.13.1` G1 | **Stratum `v1.0.0` G1** | **Stratum `v1.0.0` G1 + COH** | 改善効果 |
| :--- | ---: | ---: | ---: | ---: |
| **[1] 8T Anvil 32KB チャンク圧縮＋展開**（`zlib-ng` + `libdeflate`） | 47.8 MB/s | 319.3 MB/s | **325.7 MB/s** | **6.81× 高速化** |
| **[2] 8T Netty `AES/CFB8` 4KB 暗号化 / 復号**（8-way AES-NI） | 322.0 / 332.3 MB/s | **502.8 / 2,467.9 MB/s** | **503.2 / 2,444.1 MB/s** | **暗号化 1.56× / 復号 7.43×** |
| **[3] 8T NBT `writeUTF+readUTF`** | 28.78 M pairs/s | 49.01 M pairs/s | **51.52 M pairs/s** | **1.79× 高速化** |
| **[4] 8T MC Tick 模擬**（`Poly+RAM+atan2`） | 190.28 Mops/s (`64 B/op`) | **296.20 Mops/s (`24 B/op`)** | 291.75 Mops/s (`24 B/op`) | **1.56× 高速化・割当 -62.5%** |
| **[5] 8T `RecursiveLock(d=8)+idHash`** | 33.10 Mops/s | 25.61 Mops/s | **61.98 Mops/s** | **1.87× 高速化（COH）** |
| **[6] 8T `DirectByteBuffer` 確保 Churn** | 195.8 K allocs/s | 498.4 K allocs/s | **537.3 K allocs/s** | **2.74× 高速化** |
| **[7] 負荷下タイマージッタ（`20TPS` / `144Hz` / `240Hz`）** | +0.10 / +0.08 / +0.07 ms | **+0.03 / +0.03 / +0.02 ms** | **+0.03 / +0.03 / +0.02 ms** | **3.0×〜3.5× 安定化** |

---

## 4. G1GC アーキテクチャ計測（`v1.0.0` JEP 522 + JEP 475 + 共有 Old `G1CardSet`, GCP Zen 4）

### 4.1 JEP 522 8 スレッド・クロスリージョン書込バリア性能（`TierD4CJep522Test --bench`）

`8 スレッド × 8,000,000 クロスリージョン参照ストア × 5 反復`, `-Xms2G -Xmx2G -XX:+UseG1GC -XX:G1HeapRegionSize=2m`:

| クロスリージョン書込ワークロード（8T 合計） | Temurin `21.0.13.1` | **Stratum `v1.0.0` G1** | **Stratum `v1.0.0` G1 + COH** | Temurin 比改善 |
| :--- | ---: | ---: | ---: | ---: |
| **`FieldStore_CrossRegion`**（通常参照書込） | 1,743.6 M/s | **2,758.2 M/s** | **2,748.0 M/s** | **+58.2%** |
| **`ArrayStore_CrossRegion`**（`Object[]` 要素書込） | 2,006.0 M/s | **3,360.1 M/s** | **3,341.3 M/s** | **+67.5%** |
| **`VolatileStore_CrossRegion`**（`volatile` 参照書込） | 1,159.3 M/s | **1,845.3 M/s** | 1,724.5 M/s *(最高 1,850.8)* | **+59.2%** |
| **`VarHandleGetAndSet_CrossRegion`**（アトミック交換） | 1,016.4 M/s | **1,696.7 M/s** | **1,698.3 M/s** | **+67.1%** |
| **`ArrayCopy_ObjectToObject_64`**（64 参照一括コピー） | 15,741.5 M/s | 29,908.1 M/s | **32,648.1 M/s** *(最高 36.1B/s)* | **2.07× 高速化** |
| **`ArrayCopy_Checkcast_64`**（型検査付き配列コピー） | 5,105.4 M/s | **5,545.9 M/s** | 5,032.4 M/s | **+8.6%** |

### 4.2 JEP 475 + JEP 522 相乗効果（`Jep475G1BarrierTest -XX:+CITime`）

| 指標（GCP Zen 4） | Temurin `21.0.13.1` | **Stratum `v1.0.0` G1** | **Stratum `v1.0.0` G1 + COH** | 改善効果 |
| :--- | ---: | ---: | ---: | ---: |
| **C2 コンパイル速度（`-XX:+CITime`）** | 36,002 B/s (`0.202 s`) | **61,056 B/s (`0.120 s`)** | 52,369 B/s (`0.139 s`) | **C2 速度 +69.6%** |
| **C2 生成機械語サイズ（`nmethods_code_size`）** | 57,184 B | **56,080 B** | **55,720 B** | **積極インライン下でも標準未満（JEP 522 前比 -19%）** |
| **56 クラス C2 ウォームアップ時間（JIT Δ）** | 60.4 ms (`44 ms`) | **46.3 ms (`22 ms`)** | **46.6 ms (`21 ms`)** | **ウォームアップ -23.3%（JIT -52%）** |
| **シングルスレッド参照ストア性能** | 762.0 M/s | 928.7 M/s | **936.2 M/s** | **+22.9% 高速化** |

### 4.3 JDK 25 Old 共有 `G1CardSet` ＆マルチリージョン耐性（`TierD4BG1CardSetTest` / `TierD3AG1Test`）

| G1 ストレス計測（GCP Zen 4） | Temurin `21.0.13.1` | **Stratum `v1.0.0`（G1 / G1+COH）** | 改善効果 |
| :--- | ---: | ---: | ---: |
| **`TierD4BG1CardSetTest` リージョン RSet RAM**（`-Xmx1G`, 2M） | 344.1〜346.9 KB *(定常 344 KB)* | **0.3〜20.3 KB *(定常 1.6 KB・Free 0 B)*** | **ピーク -94.3% / 定常 -99.5% 削減** |
| **`TierD4BG1CardSetTest` 実行時間 / GC 累計** | 813 ms (`18` 回, `113.55 ms`) | **706 / 697 ms (`8` 回, `105.71 ms`)** | **実行時間 -14.3%** |
| **`TierD3AG1Test` `Merge Heap Roots` 平均**（`-Xmx512m`） | 0.049 ms (`92` 回) | **0.029 ms (`87` 回)** | **-40.8% 高速化** |
| **`TierD3AG1Test` STW 平均 / 最大 / 累計 / ピン留め zlib** | 6.56 / 17.05 / 603.35 ms (`34,700`) | **6.12 / 15.25 / 532.81 ms (`68,667`)** | **ピン留め zlib 1.98×・GC 累計 -11.7%** |

---

## 5. C2 ＆ AVX-512 / AVX2 SIMD マイクロベンチマーク（`TierD2DC2SimdTest`, GCP Zen 4）

`v1.0.0`（`--lto --pgo`, 統合版 `libsimdsort.so`）と Temurin `21.0.13.1` の比較：

| C2 / SIMD マイクロベンチマーク（GCP Zen 4） | Temurin `21.0.13.1` | **Stratum `v1.0.0`** | 改善効果 |
| :--- | ---: | ---: | ---: |
| **Zen 4 AVX-512 SIMD `Arrays.sort` `int[100k]`** | 5.63 ms | **0.84 ms** | **6.70× 高速化** |
| **Zen 4 AVX-512 SIMD `Arrays.sort` `long[100k]` / `double[100k]`** | 5.37 / 6.83 ms | **1.29 / 1.34 ms** | **4.16× / 5.10× 高速化** |
| **AVX2 `String.indexOf` LL / UL / UU**（約 4.4 KB） | 420.0 / 830.1 / 826.1 ns | **135.3 / 266.2 / 277.7 ns** | **2.97×〜3.12× 高速化** |
| **`arrays_hashcode` 8–31 SIMD（`byte[8]` / `[16]` / `[24]` / `[31]`）** | 4.52 / 7.79 / 11.70 / 15.13 ns | **3.06 / 3.24 / 5.00 / 7.04 ns** | **1.48×〜2.40× 高速化** |
| **C2 `MergeStores` Big-Endian `putLongBE` / `putIntBE`** | 3.34 GB/s *(putLongBE)* | **4.67 / 3.57 GB/s** | **BE 書込 +39.8%** |

---

## 6. ネイティブ Windows 11 x64 `v1.0.0` 検証＆ベンチマーク（Ryzen 7 5700X）

MSVC 19.44 でビルドした `v1.0.0` フル JDK（`images/jdk/bin/simdsort.dll` `266 KB`, TU 単位 `-arch:AVX2`/`-arch:AVX512`・AVX2 TU の EVEX 混入 `0`・Zen 4 メモリ先 `vpcompress` `0`）を用い、ネイティブ Windows 11 x64 の **全 23 スイート** で検証済み：

| Windows 11 x64 ネイティブ `v1.0.0` ワークロード | ベースライン（`UseSIMDForArraySort=false`） | **Stratum `v1.0.0`（Windows x64）** | 改善効果 / 検証結果 |
| :--- | ---: | ---: | ---: |
| **`Arrays.sort(int[100k])`**（`simdsort.dll` AVX2） | 5.83 ms/sort | **0.88〜1.14 ms/sort** | **Windows で 5.1×〜6.6× 高速化** |
| **`Arrays.sort(float[100k])`**（`FloatDoubleOrder` 24/24） | 5.32 ms/sort | **1.11 ms/sort** | **Windows で 4.79× 高速化** |
| **`Arrays.parallelSort(int[500k])`**（Win64 `avx2_partition`） | 3.72 ms/sort | **1.63 ms/sort** | **並列ソート 2.28× 高速化** |
| **8T JEP 522 クロスリージョン `Field` / `Array` / `ArrayCopy_64`** | — | **3,805 / 4,307 / 22,842 M/s** | **23/23 スイート＆`VerifyBefore/AfterGC` PASS** |
| **`Jep475G1BarrierTest` 参照ストア / `TierD4BG1CardSetTest`** | — | **1,092〜1,140 M/s / 770〜879 ms** | **Win64 G1 + COH 完全対応** |
| **16T ロックフリー `FILE_FLAG_OVERLAPPED` `ZipFile`** | — | **6.06 GB/s STORED / 3.89 GB/s DEFLATED** | **16 スレッド競合ゼロ** |
| **64-bit Windows CDS アーカイブヒープ（`JDK-8338011`）** | 標準 JDK 21 では無効 | **有効（`classes.jsa` `15 MB`）** | **全 6 種 GC/COH CDS モード PASS** |

---

## 7. `v1.0.0` ベンチマークの再現方法

```bash
# 1. Google Cloud 隔離環境 5 段階 PaperMC 1.21.4 スケーリングテスト（L1〜L5 × 6 構成・VM 自動削除）
bash scripts/gcp-paper-scaling-bench.sh \
  --project <YOUR_GCP_PROJECT_ID> --zone asia-east1-a \
  --machine-type c3d-standard-8 --spot

# 2. ローカル 8T/16T 高負荷ストレスベンチマーク
javac benchmarks/HighLoadStressBench.java
java -Xms4G -Xmx4G -XX:+UseG1GC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
  -cp benchmarks HighLoadStressBench

# 3. シングルスレッドマイクロベンチマーク
javac benchmarks/StratumBench.java
java -Xms2G -Xmx2G -XX:+UseZGC -XX:+UseCompactObjectHeaders -XX:StratumProfile=server \
  -cp benchmarks StratumBench
```
