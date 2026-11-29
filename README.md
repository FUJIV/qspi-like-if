# qspi_rsp : QSPI Read応答スレーブ（AXI Stream入力・CRC-32付加）

## 構成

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

Verilog-2001で記述し、ベンダプリミティブは使っていません。`qspi_defs.vh`をインクルードパスに含めてください。

## パラメータ

| 名前 | 既定値 | 内容 |
|---|---|---|
| FIFO_AW | 6 | バッファ深さ = 2^FIFO_AW 語（2以上） |
| DUMMY_CYCLES | 10 | ダミーサイクル数（1以上） |
| CMD_SPI / CMD_DUAL / CMD_QUAD | 0x10 / 0x20 / 0x30 | コマンド値 |
| UNDERFLOW_WORD | 0xFFFFFFFF | バッファが空のときに出す値 |

## QSPI仕様

- SCLKは最大50MHz、SDR。SPI Mode 0とMode 3に自動対応（立ち上がりエッジのみ使用）。
- エッジアライン出力：スレーブは立ち上がりNで出力し、マスタは立ち上がりN+1でサンプルする。

| SCLK立ち上がり | 動作 |
|---|---|
| 1〜8 | コマンド（IO0、MSBファースト） |
| 9〜18 | ダミー。IOはすべてHi-Z（マスタはこの間にIO0を解放する） |
| 18 | 最初のデータを出力し、出力イネーブルをON |
| 19〜 | マスタがサンプル。スレーブは次のビットを出力 |

- 32bitワードは[31:24]から、MSBファーストで送ります。
  - QSPI：IO3..IO0 = b31..b28, b27..b24, …
  - Dual：IO1, IO0 = b31, b30, …
  - SPI：IO1 = b31, b30, …
- 使わないIOはHi-Zです。SPIではIO0/2/3、DualではIO2/3。
- 未定義のコマンドには応答しません（Hi-Zのまま）。
- 1回のCS#アサートで1コマンドです。CS#がHighになると、SCLKドメインは非同期にリセットされ、IOも即座にHi-Zに戻ります。CS#のHigh時間は80ns以上を前提とします。

## バッファとワード消費の規則

- **ポップは1エッジ遅延**：あるワードを出力したエッジの次のエッジで、FIFOからポップします。そのため、マスタの最後のサンプルエッジ（次のワードの出力エッジでもある）では、次のワードは消費されません。読み出し長はシステム側で既知（A3）なので、マスタが必要な語数を読んで止めれば取りこぼしは起きません。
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
- **OEのIOB格納**：XDCではio_oeもIOBに格納する指定にしていますが、OE側の極性の都合でVivadoが格納しない場合があります。配置配線後のレポートで確認してください。

## シミュレーション

```
cd sim
./run.sh [seed]                       # 単発で実行
./run.sh 3 dump                       # 波形ダンプ付き（tb.vcd。DUMPFILE=x.vcd で名前を変更）
PARAMS="-DFIFO_AW=2 -DDUMMY=1" ./run.sh 1   # DUTのパラメータを変更
PARAMS="-DSCLK_HALF=50.0" ./run.sh 1        # SCLKの半周期[ns]を変更
./run_all.sh                          # 回帰試験（13構成）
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
  - ランダム試験
  - 詳細は `docs/design_spec.md` の9章を参照してください。
- **期待値**：TB内のスコアボード（全ワード）と、Pythonのzlib（ランダム試験部分）の2系統で比較しています。
- **ミューテーション試験**：わざとバグを入れたRTL 14種で、すべてFAILになることを確認しました。
- **リソース概算**：Yosysの`synth_xilinx`で、LUT 約400、FF 155、RAM64M8 5個です（参考値。正確な値はVivadoで確認してください）。
