# QSPIリードマスタ（qspi_rd_master）仕様書

| 項目 | 内容 |
|---|---|
| 対象RTL | `src-master/`（Verilog-2001） |
| 対向回路 | `rtl/`のqspi_rsp（slave、`docs/design_spec.md`） |
| 版 | 1.1（2026-12-01） |

---

## 1. 概要

slave（qspi_rsp）に対するQSPIのリードマスタです。CPUがAXI4-Liteのレジスタで読み出しを起動すると、masterはslaveからデータを読み、CRC-32を照合して、AXI4-Streamで出力します。

| 分類 | 仕様 |
|---|---|
| 制御IF | AXI4-Liteスレーブ（6本の32bitレジスタ） |
| データ出力 | AXI4-Streamマスタ（TDATA[31:0]、TVALID、TREADY、TLAST、TUSER[0]） |
| QSPIのタイミング | エッジアライン：SCLKの立ち上がりで出力し、次の立ち上がりで取り込む（slaveと同じ） |
| SCLK | システムクロック（aclk）を分周。SCLK = aclk / (2 × DIV)。aclk 100MHz、DIV=1で50MHz |
| SPIモード | Mode 0 / Mode 3（CFG.CPOL） |
| コマンド | 8bit、IO0、MSBファースト。オペコードと受信の線数（1/2/4）はレジスタで指定 |
| ダミー | レジスタで指定（slaveのDUMMY_CYCLESと同じ値にする。既定値10） |
| 読み出し長 | LEN語のデータ＋CRCワード1語。LENはレジスタで指定（パケット長は既知、という前提） |
| CRC | 受信側で照合する。CRCワードは出力せず、最終データワード（TLAST）のTUSER[0]に照合結果（1 = 不一致）を付ける |
| サンプル遅延 | 立ち上がりからSDLY aclk後に取り込む（往復遅延の補償用。通常は0） |
| フロー制御 | AXIS出力が詰まったら、データのサンプルの前でSCLKを止めて待つ（クロックストレッチ）。データは失われない |
| クロックドメイン | aclkの1つだけ（SCLKもaclkから作るのでCDCなし） |
| リセット | `aresetn`：非同期アサート・同期解除（内部で同期化） |

---

## 2. 構成

### 2.1 ブロック図

```
                      +---------------------------------------------------------------+
 AXI4-Lite  <-------->| qspim_axil_regs  (CTRL/STATUS/CMD/LEN/CFG/RXLVL)              |--> irq
                      +---------------------------------------------------------------+
                         | start, cfg_*                    ^ busy, done, crc_err, rx level
                         v                                 |
                      +----------------------+   samp_req  +----------------------+
                      | qspim_seq            |------------>| qspim_rx             |
 qspi_sclk  <---------|  SCLK / CS# / IO0    |  width,len  |  sample delay        |
 qspi_cs_n  <---------|  FSM, clock stretch  |------------>|  word assembly       |
 qspi_io_o/oe[0] <----|                      |             |  CRC check (crc32)   |
                      +----------------------+             +----------------------+
                         ^ rx_room                            | {tuser,tlast,data}
                         |                                    v
                      +---------------------------------------------------------------+
 qspi_io_i[3:0] ----->|  (to qspim_rx)        qspim_sync_fifo (RX FIFO, 2^RX_AW x 34)  |--> AXI4-Stream
                      +---------------------------------------------------------------+
```

### 2.2 モジュール階層

```
qspi_rd_master          top (IO: i / o / oe)
+-- qspim_rst_sync        u_rst_sync : aresetn synchronizer
+-- qspim_axil_regs       u_regs     : AXI4-Lite register file
+-- qspim_seq             u_seq      : SCLK / CS# / command sequencer (FSM)
+-- qspim_rx              u_rx       : sampling, word assembly, CRC check
|   +-- qspim_crc32_d32     u_crc32    : CRC-32 next-state (combinational)
+-- qspim_sync_fifo       u_rxfifo   : RX FIFO (FWFT) -> AXI4-Stream
```

モジュール名にはすべて接頭辞`qspim_`を付けています。slave（`rtl/`）と一緒にコンパイルしても、名前が衝突しないようにするためです。コーディング規約はslaveと同じで、インデントは2スペース、1つのalwaysブロックで扱うレジスタは1つです。

### 2.3 ファイル

| ファイル | 内容 |
|---|---|
| src-master/qspi_rd_master.v | トップ |
| src-master/qspim_axil_regs.v | AXI4-Liteレジスタ |
| src-master/qspim_seq.v | シーケンサ（FSM） |
| src-master/qspim_rx.v | 受信路 |
| src-master/qspim_sync_fifo.v | RX FIFO |
| src-master/qspim_crc32_d32.v | CRC-32演算（slaveの`crc32_d32`と同じ式） |
| src-master/qspim_rst_sync.v | リセット同期化 |
| sim-master/ | master単体の試験 |
| sim-integ/ | masterとslaveの結合試験 |

---

## 3. 外部インタフェース

### 3.1 パラメータ

| パラメータ | 既定値 | 内容 |
|---|---|---|
| RX_AW | 4 | RX FIFOの深さ = 2^RX_AW語（1以上） |

### 3.2 ポート

| ポート | 方向 | 幅 | 内容 |
|---|---|---|---|
| aclk | in | 1 | システムクロック（SCLKの元にもなる） |
| aresetn | in | 1 | リセット（アクティブLow、非同期アサート） |
| s_axil_* | － | － | AXI4-Liteスレーブ（アドレス6bit、データ32bit）。WSTRBは無視（常に32bit書き込み） |
| m_axis_tdata | out | 32 | 受信データ |
| m_axis_tvalid / tready | out / in | 1 | ハンドシェイク |
| m_axis_tlast | out | 1 | 1回の読み出しの最終データワード |
| m_axis_tuser | out | 1 | CRC不一致（TLASTのワードでのみ有効） |
| qspi_sclk | out | 1 | SCLK（レジスタ出力） |
| qspi_cs_n | out | 1 | CS#（レジスタ出力） |
| qspi_io_i | in | 4 | IO入力 |
| qspi_io_o / qspi_io_oe | out | 4 | IO出力と出力イネーブル（masterが駆動するのはIO0だけ） |
| irq | out | 1 | 割り込み（= STATUS.DONE） |

---

## 4. レジスタマップ

| オフセット | 名前 | アクセス | ビット | 既定値 | 内容 |
|---|---|---|---|---|---|
| 0x00 | CTRL | W | [0] START | － | 1を書くと読み出しを開始する。BUSY中は無視 |
| 0x04 | STATUS | R/W1C | [0] BUSY | 0 | 転送中（CS#のHigh時間を待つ間も含む） |
| | | | [1] DONE | 0 | 転送が終わると1（スティッキー）。1を書くとクリア |
| | | | [2] CRC_ERR | 0 | CRC不一致が起きると1（スティッキー）。1を書くとクリア |
| | | | [3] RX_EMPTY | 1 | RX FIFOが空 |
| 0x08 | CMD | RW | [7:0] OPCODE | 0x30 | 送るコマンド |
| | | | [9:8] WIDTH | 3 | 受信の線数。1:SPI、2:Dual、3:Quad（0はSPIとして扱う） |
| 0x0C | LEN | RW | [15:0] | 1 | データ語数（CRCワードを含まない）。0は1として扱う |
| 0x10 | CFG | RW | [7:0] DIV | 1 | SCLKの半周期（aclkサイクル数）。0は1として扱う |
| | | | [8] CPOL | 0 | 0：Mode 0、1：Mode 3 |
| | | | [15:12] SDLY | 0 | サンプル遅延（aclkサイクル数）。`SDLY × aclk周期 < 往復遅延の最小値`にすること（5.3節） |
| | | | [23:16] DUMMY | 10 | ダミーサイクル数（slaveと一致させる） |
| | | | [31:24] CSHIGH | 8 | 転送後にCS#をHighに保つ最小時間（aclkサイクル数）。0は1として扱う |
| 0x14 | RXLVL | R | [RX_AW:0] | 0 | RX FIFOにたまっている語数 |

- **書き込みの扱い**：CFGの[11:9]は予約で、読むと0です。未定義のアドレスは読むと0で、書き込みは無視します。応答は常にOKAYです。
- **設定を取り込むタイミング**：CMD、LEN、CFGは、STARTの時点で取り込みます。転送中に書き換えても、その転送には影響しません。
- **SCLKのアイドル時のレベル**：CS#がHighの間、SCLKはCFG.CPOLの値に追従します。そのため、CS#が下がる時点で、アイドルのレベルがすでに正しくなっています。

### 4.1 ソフトウェアの手順

1. CMD、LEN、CFGを設定する（毎回同じなら1回だけでよい）
2. CTRLに1を書く
3. 割り込み（irq）を待つか、STATUS.DONEをポーリングする
4. AXI Streamから、LEN語のデータを受け取る（最後の語でTLAST=1。TUSER=1ならCRCエラー）
5. STATUSに0x6を書いて、DONEとCRC_ERRをクリアする

---

## 5. 動作

### 5.1 シーケンサ（qspim_seq）のステートマシン

```mermaid
stateDiagram-v2
  [*] --> ST_IDLE
  ST_IDLE --> ST_CSS : START
  ST_CSS --> ST_LOW : DIVサイクル経過
  ST_LOW --> ST_HIGH : DIVサイクル経過、かつストールでない
  ST_HIGH --> ST_LOW : DIVサイクル経過、かつ最後のサイクルでない
  ST_HIGH --> ST_CSH : DIVサイクル経過、かつ最後のサイクル
  ST_CSH --> ST_GAP : DIVサイクル経過
  ST_GAP --> ST_IDLE : CSHIGHサイクル経過（DONE）
```

| 状態 | CS# | SCLK | 長さ | 入るときの動作 |
|---|---|---|---|---|
| ST_IDLE | 1 | CFG.CPOL | － | － |
| ST_CSS | 0 | CPOL | DIV | 設定を取り込む。IO0 = OPCODE[7]を駆動（CS#アサートと同時） |
| ST_LOW | 0 | 0 | DIV以上 | 立ち下がり（Mode 0の最初を除く）。IO0は変えない |
| ST_HIGH | 0 | 1 | DIV | 立ち上がり#k。k≦7ならIO0 = OPCODE[7−k]、k = 8でIO0を解放。k > 8 + DUMMYならデータのサンプル（`samp_req`） |
| ST_CSH | 0 | CPOL | DIV | Mode 0では最後の立ち下がり |
| ST_GAP | 1 | CPOL | CSHIGH | CS#のHigh時間を確保する。終わるとDONE |

**1回の転送のSCLKサイクル数**

```
N = 8 + DUMMY + (LEN + 1) × チャンク数    （チャンク数 = Quad 8 / Dual 16 / SPI 32）
```

**ストール（クロックストレッチ）**：データをサンプルする立ち上がりの直前（ST_LOWの終わり）で、RX FIFOに2語以上の空きがなければ、ST_LOWのまま待ちます。SCLKのLow期間が延びるだけで、slaveはデータを保持したまま待ちます。slaveはSCLKだけで動く静的な回路なので、問題ありません。

> 空きの条件は安全側に「2語以上」としています。「1語以上」でも溢れないことは、ミューテーション試験で確認しています（等価ミュータント）。

### 5.2 波形：転送の開始（DIV=2、Mode 0）

![転送の開始](wave/m1.svg)

<details><summary>WaveDromソース（wave/m1.json）</summary>

```wavedrom
{"signal": [{"name": "aclk", "wave": "p............."}, {"name": "start", "wave": "10............"}, {"name": "state", "wave": "==.=.=.=.=.=.=", "data": ["IDLE", "CSS", "LOW", "HIGH", "LOW", "HIGH", "LOW", "HIGH"]}, {"name": "cs_n", "wave": "10............"}, {"name": "sclk", "wave": "0....1.0.1.0.1"}, {"name": "io0 (out)", "wave": "z=...=...=...=", "data": ["c7", "c6", "c5", "c4"]}, {"name": "rise#", "wave": "x....=...=...=", "data": ["1", "2", "3"]}], "head": {"text": "Transfer start (DIV=2, mode 0), 1 slot = 1 aclk", "tick": 0}, "foot": {"text": "c7 at CS# fall, then IO0 changes with SCLK rising"}, "config": {"hscale": 1.2}}
```

</details>

- 状態・SCLK・CS#・IO0は、すべて同じaclkのエッジでレジスタから出ます。
- IO0は、CS#アサートと同時にc7を出し、以降はST_HIGHに入るとき（SCLKの立ち上がりと同じaclkエッジ）に次のビットに変わります。
- slaveは立ち上がり#1〜#8でコマンドを取り込みます。つまり、slaveは**IO0が変わるのと同じ立ち上がりで、前のビットを取り込みます**（エッジアライン）。slave側でホールドが成立するには、slaveに届くIO0の変化がSCLKの立ち上がりより遅い必要があります（6章）。
- IO0は立ち上がり#8（slaveがc0を取り込むエッジ）で解放します。slaveが駆動を始めるのは立ち上がり#(8＋DUMMY)なので、DUMMY≧1なら衝突しません。

### 5.3 受信路（qspim_rx）

| 処理 | 内容 |
|---|---|
| サンプル | `samp_req`が出たaclkエッジ（＝SCLKが立ち上がるエッジ）から、SDLYサイクル後のエッジでIOを取り込む。SDLY=0なら同じエッジで取り込む |
| ワードの組み立て | Quad：IO3..0、Dual：IO1..0、SPI：IO1。bit31から順に埋める |
| CRC | 0〜LEN−1語目をデータとしてCRC-32を計算し、LEN語目（CRCワード）と比べる。定義はslaveと同じ（`zlib.crc32`と一致） |
| 出力 | 各データワードは、次のワードが届くまで保持する。最終データワードはCRCワードが届いた時点で、TLASTとTUSER（照合結果）を付けてFIFOに入れる。CRCワード自体は出力しない |

![サンプリングとストレッチ](wave/m2.svg)

<details><summary>WaveDromソース（wave/m2.json）</summary>

```wavedrom
{"signal": [{"name": "aclk", "wave": "p........."}, {"name": "state", "wave": "=====..===", "data": ["LOW", "HIGH", "LOW", "HIGH", "LOW", "HIGH", "LOW", "HIGH"]}, {"name": "sclk", "wave": "01010..101"}, {"name": "rx_room", "wave": "1...0.1..."}, {"name": "samp_req", "wave": "1010..1010"}, {"name": "rq[0]", "wave": "01010..101"}, {"name": "cap (SDLY=1)", "wave": "01010..101"}, {"name": "io_i", "wave": "=.=.=...=.", "data": ["d0", "d1", "d2", "d3"]}], "head": {"text": "Sampling (DIV=1, SDLY=1) and SCLK stretch", "tick": 0}, "foot": {"text": "chunk of rise k: arrives after round trip, captured at rise k+1 + SDLY"}, "config": {"hscale": 1.4}}
```

</details>

**SDLYの使い方**：slaveは立ち上がりkでチャンクを出し、masterは次の立ち上がりk＋1で取り込みます。データは、立ち上がりkから往復遅延（SCLKの出力遅延 ＋ 基板 ＋ slaveの出力遅延 ＋ 基板）の後にmasterに届き、次のチャンクは立ち上がりk＋1から同じ往復遅延の後に届きます。したがって、取り込み点（立ち上がりk＋1からSDLY aclk後）は次の範囲に入る必要があります。

- **セットアップ**：`往復遅延(最大) ＋ 入力セットアップ < (2 × DIV ＋ SDLY) × aclk周期`
- **ホールド**：`SDLY × aclk周期 ＋ 入力ホールド < 往復遅延(最小)`

往復遅延が1周期（2 × DIV × aclk周期）より短ければ、SDLY=0で両方が成立します。通常はSDLY=0で使い、往復遅延が1周期に近い（または超える）場合だけ、ホールドが成立する範囲でSDLYを増やします。

> v1.0（センターアライン）では「往復遅延が半周期を超えたらSDLYで遅らせる」使い方でした。エッジアラインでは、取り込みを遅らせすぎると**次のチャンク**を取り込んでしまうので、SDLYには上限（往復遅延の最小値）があります。

### 5.4 異常時の動作

| 状況 | masterの動作 |
|---|---|
| slaveのバッファが空（アンダーフロー） | 全ビット1のワードを受け取る。CRCが一致しないので、TUSER=1、STATUS.CRC_ERR=1 |
| slaveが応答しない（未定義コマンド、未接続） | バスはプルアップで1になる。同じくCRCエラーになる（外部プルアップが前提） |
| ダミー数がslaveと合わない | データがずれてCRCエラーになる。slave側の消費語数は変わらないので、次の読み出しからは正常に戻る |
| 転送中のSTART | 無視する |
| 転送中のリセット | CS#はすぐにHigh、IOはHi-Zになる。レジスタは既定値に戻る |

---

## 6. タイミングの考え方

- **SCLKの生成方法**：SCLK、CS#、IO0はaclkで動くレジスタから直接出ます。SCLKは「生成クロック」ではなく、ただのデータ出力として扱えます。
- **SCLKのデューティ比**：High期間とLow期間はどちらもDIV × aclk周期なので、ストレッチ時を除いてデューティ比は50%です。
- **入力（slave → master）**：IOの取り込みはaclkで行います。条件は5.3節のセットアップとホールドの2つです。XDC（`constr/qspi_rd_master_example.xdc`）では、生成クロック`sclk_out`の立ち上がりを基準に入力遅延を指定し、セットアップを`2 × DIV + SDLY`サイクル、ホールドを`2 × DIV − 1`サイクル戻す（ホールドの検査エッジがSDLYになる）マルチサイクル制約で表しています。
- **出力（master → slave）**：IO0は立ち上がりで変わり、slaveは次の立ち上がりで取り込みます。セットアップは1周期ありますが、**ホールドは同じ立ち上がりで検査されます**。IO0とSCLKは同じaclkエッジでレジスタから出るので、slaveに届く時刻の差はほぼ基板の配線遅延の差だけです。slaveがFPGAの場合、slave内部のクロック挿入遅延（数ns）の分だけホールドが不足します。対策は、IO0の出力をSCLKより遅らせること（ASICなら遅延素子、FPGAならODELAY）、またはslave側でIO0の入力を遅らせること（IDELAY）です。
- **ASIC化する場合**：IOのレジスタはパッドの近くに置き、SCLKとIOの出力の遅延差（スキュー）を小さくしてください。

---

## 7. 検証

### 7.1 master単体（sim-master）

slaveは、テストベンチ内に書いた**独立した動作モデル**です（qspi_rspのRTLは使っていません）。モデルは出力遅延を設定でき、次の項目を検査します。

- コマンドの8ビット（立ち上がりの直前の値で取り込む）、IO0がSCLKの立ち上がりかCS#アサートのときにしか変わらないこと、立ち上がり#8でIO0を解放すること
- IO1〜3を駆動しないこと、バス衝突がないこと
- CS#が変わるときのSCLKのレベル（CPOL）、High期間が正確にDIVであること、Low期間がDIV以上であること（延びるのはストレッチのときだけ）
- CS#のセットアップ・ホールド、CS#のHigh時間（DONEまでに確保されていること）
- 1回の転送の立ち上がりの回数

| 試験 | 内容 |
|---|---|
| R1、R2 | レジスタの既定値、読み書き、予約ビット、未定義アドレス、START=0の書き込み |
| T1、T2 | 基本動作。線数3種 × CPOL 2種 × DIV 1〜3 × LEN |
| T3 | サンプル遅延。DIV=1・遅延25ns：SDLY=0では遅すぎてCRCエラー、SDLY=1では正常。DIV=1・遅延5ns・SDLY=1では取り込みが遅すぎてCRCエラー。DIV=3・SDLY=2、DIV=4・SDLY=3、遅延0.5nsと19nsでも正常 |
| T4 | ダミー1・4・20 |
| T5 | 長い読み出しとAXISのバックプレッシャー（ランダム、まとまった停止、FIFOが満杯になるまでの停止）。ストレッチが起きることを確認 |
| T6 | 異常系の注入：CRC破損、データ破損、アンダーフロー、無応答、未定義コマンド2種、その後の復帰 |
| T7 | 0のフィールド（WIDTH、LEN、DIV、CSHIGH） |
| T8 | CS#のHigh時間（1、40、255）、連続した転送 |
| T9 | 転送中のSTARTを無視すること、転送中に設定を変えても影響しないこと |
| T10 | 転送中のリセット |
| T11 | ランダム試験60回（設定とバックプレッシャーをランダムに選ぶ。モデル遅延は有効範囲の中から選ぶ） |

- **回帰試験**：`sim-master/run_all.sh`で、seed違いとRX_AW=1／4／8の5構成を回します。すべてPASSしました。
- **ミューテーション試験**：`sim-master/mutation.py`で、masterにバグを入れた17種をすべて検出できることを確認しました（v1.1で、IO0を立ち下がりで変える旧動作、立ち下がりで解放する動作などを追加・更新）。

### 7.2 結合試験（sim-integ）

masterとslave（qspi_rsp）を基板遅延つきのバスモデルでつなぎ、slaveのAXIS入力からmasterのAXIS出力までを、エンドツーエンドで比較します。

- **バスモデル**：SCLKとCS#はmasterからslaveへ、IOは双方向それぞれに遅延させます。両端にプルアップを付け、両端でバス衝突を検査します。シミュレーションでは内部遅延が0なので、slaveのコマンドのホールドは「データの遅延 > クロックの遅延」で成立します。既定値はクロック1ns、データ1.5nsです。SDLYは有効範囲の中からランダムに選びます。
- **クロック**：masterとslaveのaclkは、わずかに周波数の違う非同期です。

| 試験 | 内容 |
|---|---|
| I1、I2 | 50MHzのQuad、線数3種 × CPOL 2種 × DIV 3種 |
| I3 | slaveのバッファより長いパケット、両側のバックプレッシャー |
| I4 | アンダーフロー（CRCエラーになり、何も消費されないこと） |
| I5 | 未定義コマンド（slaveは応答せず、データは消費されないこと） |
| I6 | ダミーの不一致（CRCエラーになり、次の読み出しで正常に戻ること） |
| I7 | ランダム試験40回 |
| I8 | 全部読んだ後の状態 |

- **回帰試験**：`sim-integ/run_all.sh`で10構成を回します。バッファの大きさ、ダミー1・20、基板の往復遅延2.5〜17nsを含みます。すべてPASSしました。
- **負の試験**：データの遅延がクロックの遅延より小さい構成（クロック2ns、データ1ns）では、slaveがコマンドの次のビットを取り込んでしまい、応答しなくなって失敗することを確認しています（`hold_violation`、失敗すればPASS）。

---

## 8. 制限事項

- 読み出し専用です（書き込みコマンドなし）。アドレスフェーズもありません。
- 1回の読み出しは最大65535語です（LENは16bit）。
- 応答しないslaveを検出するには、外部のプルアップが必要です（全ビット1として受け取り、CRCエラーになる）。
- AXI4-LiteのWSTRBは無視します（常に32bitで書き込みます）。

## 9. 改版履歴

| 版 | 日付 | 内容 |
|---|---|---|
| 1.1 | 2026-12-01 | 仕様変更：エッジアラインに変更。IO0はCS#アサート時にc7、以降はSCLKの立ち上がりで変え、立ち上がり#8で解放する。SDLYの条件を変更（上限は往復遅延の最小値）。波形m1、m2と試験を更新 |
| 1.0 | 2026-11-30 | 初版 |
