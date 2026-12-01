# qspi-like-if : QSPIライクなリード専用インタフェース（slave / master）

| 側 | トップ | RTL | 試験 | 仕様書 |
|---|---|---|---|---|
| slave | `qspi_rsp`（AXI Stream入力 → QSPI応答、CRC-32付加） | `rtl/` | `sim/` | `docs/design_spec.md` |
| master | `qspi_rd_master`（AXI-Liteで起動 → QSPIで読み出し → CRC照合 → AXI Stream出力） | `src-master/` | `sim-master/`（単体） | `docs/master_spec.md` |
| 結合 | master ⇔ slave | － | `sim-integ/` | `docs/master_spec.md` 7.2節 |

以下は主にslave（qspi_rsp）の説明です。masterについては`docs/master_spec.md`を参照してください。

## 構成（slave）

```
AXIS(aclk 100MHz) -> axis_crc32_append -> async_fifo -> qspi_slave_core -> QSPI IO
                     (+ crc32_d32)                     (qspi_cmd_ctrl + qspi_tx)
```

詳細仕様（モジュール分割、インタフェース、波形、ステートマシン）は **docs/design_spec.md** を参照してください。

| ファイル | 内容 |
|---|---|
| rtl/qspi_rsp.v | トップ（IOは i / o / oe 分離） |
| rtl/qspi_rsp_io.v | トライステート推論付きラッパ（inout） |
| rtl/qspi_slave_core.v | SCLKドメインの構造記述（arst生成、下位の接続） |
| rtl/qspi_cmd_ctrl.v | コマンド受信、フェーズ管理FSM |
| rtl/qspi_tx.v | 応答の送出、FIFOポップの制御 |
| rtl/axis_crc32_append.v | AXIS受信、CRCワードの挿入 |
| rtl/crc32_d32.v | CRC-32の演算（組み合わせ回路） |
| rtl/async_fifo.v | グレイコード非同期FIFO（FWFT、LUTRAM推論） |
| rtl/rst_sync.v | リセット同期化 |
| rtl/qspi_defs.vh | 共通定数（includeして使う） |
| constr/qspi_rsp_example.xdc | 制約例（先頭の外部パラメータを要差し替え） |
| sim/ | テストベンチ、期待値生成、比較スクリプト、回帰スクリプト |
| docs/design_spec.md | 詳細設計仕様書 |
| docs/timing_constraints.md | タイミング制約（XDC）の解説書。セットアップ／ホールドの図と式の導出 |
| docs/wave/ | 波形のWaveDromソース（.json）とSVG画像。再描画は `wavedrom-cli -i w1.json -s w1.svg` |
| src-master/ | master（qspi_rd_master）のRTL。モジュール名は`qspim_`で始まる |
| sim-master/ | master単体の試験（slaveの動作モデルを使用）、回帰・ミューテーション |
| sim-integ/ | masterとslaveの結合試験（基板遅延つきバスモデル）、回帰 |
| docs/master_spec.md | masterの仕様書（レジスタマップ、ステートマシン、波形、検証） |
| constr/qspi_rd_master_example.xdc | masterの制約例（slaveを経由する往復を含む） |

Verilog-2001で記述し、ベンダプリミティブは使っていません。`qspi_defs.vh`をインクルードパスに含めてください。

## パラメータ

| 名前 | 既定値 | 内容 |
|---|---|---|
| FIFO_AW | 6 | バッファ深さ = 2^FIFO_AW 語（2以上） |
| DUMMY_CYCLES | 10 | ダミーサイクル数（1以上） |
| CMD_SPI / CMD_DUAL / CMD_QUAD | 0x10 / 0x20 / 0x30 | コマンド値 |
| UNDERFLOW_WORD | 0xFFFFFFFF | バッファが空のときに出す値 |

## QSPI仕様

- SCLKは最大50MHz、SDR。SPI Mode 0とMode 3に自動対応。
- **エッジアライン**：マスタもスレーブも、SCLKの**立ち上がりでデータを出力し、次の立ち上がりで取り込みます**。

| SCLKのエッジ | 動作 |
|---|---|
| CS#アサート | マスタがIO0にコマンドのbit7を出す |
| 立ち上がり1〜8 | コマンド（IO0、MSBファースト）。スレーブが取り込み、マスタは同じエッジの直後に次のビットに変える。立ち上がり8でマスタはIO0を解放 |
| 立ち上がり9〜17 | ダミー。IOはすべてHi-Z |
| 立ち上がり18 | スレーブが最初のデータを出力し、出力イネーブルをON |
| 立ち上がり19〜 | マスタが前のエッジのデータをサンプル。スレーブは同じエッジで次のビットを出力 |

> **タイミングの注意**：出力（スレーブ → マスタ）には1周期（50MHzで20ns）使えます。一方、**コマンド入力（IO0）のホールド**は、マスタがビットを変えるエッジでスレーブが前のビットを取り込むので、FPGAのクロック挿入遅延の分だけ不足しがちです。マスタ側でIO0の変化をSCLKより遅らせるか、FPGA側でIDELAYを入れる対策が必要になる見込みです。Vivadoで入力のホールドのslackを必ず確認してください。詳しくは`docs/timing_constraints.md`の5章を参照してください。

- 32bitワードは[31:24]から、MSBファーストで送ります。
  - QSPI：IO3..IO0 = b31..b28, b27..b24, …
  - Dual：IO1, IO0 = b31, b30, …
  - SPI：IO1 = b31, b30, …
- 使わないIOはHi-Zです。SPIではIO0/2/3、DualではIO2/3。
- 未定義のコマンドには応答しません（Hi-Zのまま）。
- 1回のCS#アサートで1コマンドです。CS#がHighになると、SCLKドメインは非同期にリセットされ、IOも即座にHi-Zに戻ります。CS#のHigh時間は80ns以上を前提とします。

## バッファとワード消費の規則

- **ポップは1エッジ遅延**：あるワードをロードした立ち上がりの次の立ち上がり（マスタがそのワードの先頭をサンプルするエッジ）で、FIFOからポップします。そのため、マスタの最後のサンプルエッジ（次のワードをロードするエッジでもある）では、次のワードは消費されません。読み出し長はシステム側で既知（A3）なので、マスタが必要な語数を読んで止めれば取りこぼしは起きません。
- **途中まで読んだワードは破棄**（C1）：あるワードを1サンプル以上読んでからCS#を解除すると、そのワードは消費済みになり、捨てられます。
- **空のとき**：バッファが空のときに読まれると、UNDERFLOW_WORDを出力します。このときは何も消費しません。

## AXI Stream / CRC

- 信号はTDATA[31:0]、TVALID、TREADY、TLAST（=EoP）です。パケットはリセット後またはTLASTの次のワードから始まります。
- バッファがフルのときはTREADY=0にして待たせます。CRCワードを挿入するサイクルもTREADY=0になります。
- CRC-32はEthernetやzlibと同じ定義です（多項式0x04C11DB7、反転入出力、初期値0xFFFFFFFF、最終XOR 0xFFFFFFFF）。各ワードを[31:24]→[7:0]の順にバイト列として計算します。出力ワードは `zlib.crc32(バイト列)` の値そのもので、QSPI上ではbit31から送られます。

## 注意事項

- **SCLKのピン**：qspi_sclkはGCピンに配置してください。SCLKは常時動いているクロックではないので、MMCMやPLLは使えません。
- **リセット解除の条件**：aresetnは、CS#がHigh（SCLKが停止）の間に解除してください。SCLKドメインのリセットは非同期のまま解除されるためです。
- **CS#のノイズ**：CS#は非同期リセットとして使っているので、CS#上のグリッチ（ノイズによる一瞬のパルス）でトランザクションが中断されます。
- **バッファ容量**：FIFOはLUTRAMで実装されます。FIFO_AWを大きくすると、LUTの消費が増えます。
- **出力レジスタのIOB格納**：パッドのレジスタ（`io_o`、`io_oe`）は立ち上がりで動くFFで、IOBに格納する指定にしています。OE側は極性の都合でVivadoが格納しない場合があるので、配置配線後のレポートで確認してください。

## シミュレーション

```
cd sim
./run.sh [seed]                       # 単発で実行
./run.sh 3 dump                       # 波形ダンプ付き（tb.vcd。DUMPFILE=x.vcd で名前を変更）
PARAMS="-DFIFO_AW=2 -DDUMMY=1" ./run.sh 1   # DUTのパラメータを変更
PARAMS="-DSCLK_HALF=50.0" ./run.sh 1        # SCLKの半周期[ns]を変更
./run_all.sh                          # 回帰試験（13構成）
python3 mutation.py                   # ミューテーション試験（17種、数分かかる）
```

## 検証結果（Icarus Verilog）

- **回帰試験**：13構成すべてPASSしました（seed違い、FIFO深さ4〜256、DUMMY 1〜20、SCLK 10〜50MHz）。
- **試験内容**：
  - アンダーフロー、未定義コマンド8種
  - コマンド、ダミー、出力開始の直後でのCS#解除
  - CS#がHighのときのSCLK
  - 途中まで読んだワードの境界値（SPIで31/32ビットなど）
  - トランザクションの途中でのアンダーフロー
  - FIFOが満杯でCRCが待たされる場合
  - システムリセットの割り込み
  - 書き込みと出力開始のレース（1ns刻みで掃引）
  - 応答データが立ち上がりで出て、立ち下がりで変わらないこと、駆動が出力開始の立ち上がりで始まること、CS#を上げた直後にHi-Zになること（マスタモデルはIO0を立ち上がりの直後に変える）
  - ランダム試験
  - 詳細は `docs/design_spec.md` の9章を参照してください。
- **期待値**：TB内のスコアボード（全ワード）と、Pythonのzlib（ランダム試験部分）の2系統で比較しています。
- **ミューテーション試験**：わざとバグを入れたRTL 17種（v1.5の立ち下がり出力を含む）で、すべてFAILになることを確認しました。
- **リソース概算**：Yosysの`synth_xilinx`で、LUT 約440、FF 154（すべて立ち上がり）、RAM64M8 5個です（参考値。正確な値はVivadoで確認してください）。

## master と結合試験

```
cd sim-master
./run.sh [seed] [dump]        # master単体（DUMPFILEで名前を変更）
./run_all.sh                  # 回帰（seed違い、RX_AW=1/4/8）
python3 mutation.py           # ミューテーション試験（17種）

cd sim-integ
./run.sh [seed] [dump]        # master + slave 結合
./run_all.sh                  # 回帰（バッファの大きさ、ダミー1/20、基板の往復遅延2.5〜17ns、ホールド違反の負の試験）
```

- **master単体**：5構成すべてPASSしました。ミューテーション試験では、17種すべてを検出しました。
- **結合試験**：9構成すべてPASSし、ホールド違反の構成（データの遅延 < クロックの遅延）では期待どおり失敗しました。slaveに入れたパケットが、masterからCRCエラーなしで出力されることを、エンドツーエンドで確認しています。アンダーフロー、未定義コマンド、ダミーの不一致、両側のバックプレッシャーも試験しています。
