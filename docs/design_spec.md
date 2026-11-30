# QSPI応答スレーブ回路（qspi_rsp）詳細設計仕様書

| 項目 | 内容 |
|---|---|
| 対象RTL | `rtl/` 以下（Verilog-2001） |
| ターゲット | AMD Artix UltraScale+（ベンダ部品なしで、他デバイスへ移植可能） |
| 版 | 1.5（2026-11-30） |

---

## 1. 概要

### 1.1 目的

ASICのQSPIマスタからReadコマンドを受け、内部バッファに蓄えた応答データを、SPI、Dual SPI、Quad SPIのいずれかで返すスレーブ回路です。応答データはAXI4-Stream（32bit）で受け取り、パケット（EoPまでの区間）ごとにCRC-32を計算して末尾に追加します。

### 1.2 主要仕様

| 分類 | 仕様 |
|---|---|
| QSPIクロック | SCLK 最大50MHz、SDR、SPI Mode 0とMode 3に自動対応 |
| 出力タイミング | センターアライン（マスタもスレーブも、SCLKの立ち下がりでデータを出力し、立ち上がりで取り込む） |
| コマンド | 8bit、常に1線（IO0）、MSBファースト。アドレスとモードビットはなし |
| 応答の線数 | 0x30 = Quad（4bit/clk）、0x20 = Dual（2bit/clk）、0x10 = SPI（1bit/clk）。それ以外は無応答 |
| ダミー | コマンド最終ビットの後10サイクル（パラメータで変更可）。この間はHi-Z |
| データ順 | 32bitワードのbit31から、MSBファースト |
| CS# | 1回のアサートで1コマンド。解除するとSCLKドメインを即座に初期化。High時間は80ns以上 |
| 読み出し長 | システム側で既知（固定長）。マスタは必要な語数だけ読む |
| バッファが空 | 固定値`UNDERFLOW_WORD`（既定値0xFFFFFFFF）を出力し、何も消費しない |
| 途中でCS#解除 | 1サンプル以上読んだワードは破棄する |
| AXI Stream | TDATA[31:0]、TVALID、TREADY、TLAST（=EoP）。SoP、TKEEP、TID、TDESTはなし |
| システムクロック | ACLK 100MHz、SCLKとは非同期 |
| リセット | `aresetn`：非同期アサート、アクティブLow |
| CRC | CRC-32（Ethernet、zlibと同じ定義）。EoPワードの直後に1ワード追加 |
| バッファ | 2^`FIFO_AW`語（既定値64語）。非同期FIFO |

### 1.3 用語

| 用語 | 意味 |
|---|---|
| 立ち上がり#n | CS#アサート後、n回目のSCLK立ち上がりエッジ |
| チャンク | 1クロックで送るビットの塊（Quadは4bit、Dualは2bit、SPIは1bit） |
| 出力開始（ロード） | ワードをFIFOの先頭から出力用シフトレジスタに取り込み、最初のチャンクを出力すること |
| ポップ | FIFOの読み出しポインタを進めて、ワードを消費すること |
| FWFT | First-Word-Fall-Through。読み出し要求なしで、FIFOの先頭ワードが常に出力に現れている方式 |

---

## 2. ブロック構成

### 2.1 ブロック図

```
 [aclk domain]
                  +-------------------------------------------+
 s_axis_tdata --->| axis_crc32_append                         |
 s_axis_tvalid -->|      +-------------+                      |
 s_axis_tlast --->|      |  crc32_d32  |                      |
 s_axis_tready <--|      +-------------+                      |
                  +-------------------------------------------+
                        | fifo_wr_en               ^ fifo_full
                        | fifo_wdata[31:0]         |
                        v                          |
                  +-------------------------------------------+
                  | async_fifo  (2^FIFO_AW x 32bit, FWFT)     |
                  |   write side : aclk                       |
 - - - - - - - - -|- - - - - - - - - - - - - - - - - - - - - -|- - - CDC
                  |   read side  : qspi_sclk                  |
                  +-------------------------------------------+
                        | fifo_rdata[31:0]         ^ fifo_pop
                        | fifo_empty               |
                        v                          |
                  +-------------------------------------------+
                  | qspi_slave_core                           |
                  |   arst = qspi_cs_n | ~aresetn (cmd, tx)   |
                  |  +---------------+  mode   +----------+   |
 qspi_io_i[0] --->|->| qspi_cmd_ctrl |-------->| qspi_tx  |---|--> qspi_io_o[3:0]
                  |  |    (FSM)      |  start  |          |---|--> qspi_io_oe[3:0]
                  |  |               |-------->|          |   |
                  |  |               | data_ph |          |   |
                  |  +---------------+-------->+----------+   |
                  +-------------------------------------------+
 [qspi_sclk domain]        ^ qspi_sclk    ^ qspi_cs_n

 aresetn --+--> rst_sync (aclk) --> arst_n_sync : axis_crc32_append, async_fifo write side
           +--> (direct, async)                 : async_fifo read side, qspi_slave_core
```

### 2.2 モジュール階層

```
qspi_rsp_io              tri-state wrapper (optional)
+-- qspi_rsp             top (IO: i / o / oe)
    +-- rst_sync           u_rst_sync : aresetn synchronizer (aclk)
    +-- axis_crc32_append  u_crc      : AXIS receive, CRC append
    |   +-- crc32_d32        u_crc32    : CRC-32 next-state (combinational)
    +-- async_fifo         u_fifo     : async FIFO (aclk -> qspi_sclk)
    +-- qspi_slave_core    u_core     : SCLK domain (structural only)
        +-- qspi_cmd_ctrl    u_cmd      : command receive / phase FSM
        +-- qspi_tx          u_tx       : serializer / FIFO pop control
```

### 2.3 ファイル一覧

| ファイル | モジュール | 種別 |
|---|---|---|
| rtl/qspi_rsp_io.v | qspi_rsp_io | 構造記述とトライステート |
| rtl/qspi_rsp.v | qspi_rsp | 構造記述 |
| rtl/rst_sync.v | rst_sync | 順序回路 |
| rtl/axis_crc32_append.v | axis_crc32_append | 順序回路（FSM） |
| rtl/crc32_d32.v | crc32_d32 | 組み合わせ回路 |
| rtl/async_fifo.v | async_fifo | 順序回路とLUTRAM |
| rtl/qspi_slave_core.v | qspi_slave_core | 構造記述 |
| rtl/qspi_cmd_ctrl.v | qspi_cmd_ctrl | 順序回路（FSM） |
| rtl/qspi_tx.v | qspi_tx | 順序回路 |
| rtl/qspi_defs.vh | （共通定数） | モジュール内で`include`する |
| docs/wave/*.json、*.svg | － | 波形のWaveDromソースと描画結果 |
| docs/timing_constraints.md | － | タイミング制約（XDC）の解説書 |

### 2.4 分割方針

モジュールは「1つの責務」と「1つのクロックドメイン」を単位に分割しています。

| モジュール | 責務 | 分割した理由 |
|---|---|---|
| axis_crc32_append | パケットの区切りの管理とCRCワードの挿入 | AXIS側の流量制御とCRC挿入のタイミングを1か所にまとめるため |
| crc32_d32 | CRCの演算式だけ | CRCの定義がASIC側と食い違ったとき、ここだけ直せば済むようにするため。単体での検証もしやすい |
| async_fifo | クロックドメインをまたぐ受け渡し | CDCを1か所に閉じ込め、制約をかける対象を明確にするため |
| qspi_slave_core | SCLKドメインの非同期リセットを作り、下位を接続する | `arst`を作る論理（OR）を1か所に限定するため |
| qspi_cmd_ctrl | コマンド受信とフェーズ遷移（FSM） | プロトコルの「いつ」（タイミング）を担当する |
| qspi_tx | ワードのロード、シフト、レーン割当、ポップの遅延 | プロトコルの「何を」（データ）を担当する。線数を追加するときの修正箇所をここに限定するため |

コーディング規約：インデントは2スペース、1つのalwaysブロックで扱うレジスタは1つ、非同期リセット付きのフリップフロップ（メモリ配列を除く）、`initial`と遅延記述（`#`）は使わない。

---

## 3. 外部インタフェース

### 3.1 パラメータ

| パラメータ | 既定値 | 範囲 | 内容 |
|---|---|---|---|
| FIFO_AW | 6 | 2以上 | バッファ深さ = 2^FIFO_AW 語 |
| DUMMY_CYCLES | 10 | 1〜247 | コマンド最終ビットから出力開始までのSCLKサイクル数 |
| CMD_SPI | 8'h10 | 任意 | SPI応答のコマンド |
| CMD_DUAL | 8'h20 | 任意 | Dual応答のコマンド |
| CMD_QUAD | 8'h30 | 任意 | Quad応答のコマンド |
| UNDERFLOW_WORD | 32'hFFFF_FFFF | 任意 | バッファが空のときに出力するワード |

### 3.2 ポート（qspi_rsp）

| ポート | 方向 | 幅 | クロック | 内容 |
|---|---|---|---|---|
| aclk | in | 1 | － | システムクロック（100MHz） |
| aresetn | in | 1 | 非同期 | システムリセット（アクティブLow、非同期アサート） |
| s_axis_tdata | in | 32 | aclk | 応答データ |
| s_axis_tvalid | in | 1 | aclk | データ有効 |
| s_axis_tready | out | 1 | aclk | 受信可能 |
| s_axis_tlast | in | 1 | aclk | パケットの最終ワード（EoP） |
| qspi_sclk | in | 1 | － | QSPIクロック（GCピンに配置） |
| qspi_cs_n | in | 1 | 非同期 | チップセレクト（アクティブLow） |
| qspi_io_i | in | 4 | qspi_sclk | IO入力（使うのは[0]だけ） |
| qspi_io_o | out | 4 | qspi_sclk | IO出力 |
| qspi_io_oe | out | 4 | qspi_sclk | IO出力イネーブル（1 = 駆動） |

`qspi_rsp_io`は、`qspi_io_i`、`qspi_io_o`、`qspi_io_oe`の代わりに`inout [3:0] qspi_io`を持ちます。中身は`assign qspi_io[g] = io_oe[g] ? io_o[g] : 1'bz;`です。

---

## 4. クロック・リセット

### 4.1 クロックドメイン

| ドメイン | クロック | 周波数 | 属するモジュールと信号 |
|---|---|---|---|
| aclk | aclk | 100MHz | rst_sync、axis_crc32_append、async_fifoの書き込み側 |
| sclk | qspi_sclk | 最大50MHz、間欠的に動く | async_fifoの読み出し側、qspi_cmd_ctrl、qspi_tx |

qspi_sclkはCS#がLowの間しか動かず、Mode 3ではアイドル時にHighです。そのためMMCMやPLLは使えません。SCLKドメインの制御は立ち上がりエッジで動き、出力パッドのレジスタ（`io_o`、`io_oe`）だけが立ち下がりエッジで動きます。

### 4.2 リセット構成

| リセット | 作り方 | 種別 | 対象 |
|---|---|---|---|
| arst_n_sync | `rst_sync`（aresetnを2段FFで同期化） | 非同期アサート、同期解除 | axis_crc32_append、async_fifoの書き込み側 |
| aresetn（直結） | － | 非同期アサート、非同期解除 | async_fifoの読み出し側（rbin、rgray、同期化FF） |
| arst | `qspi_cs_n | ~aresetn` | 非同期（アクティブHigh） | qspi_cmd_ctrl、qspi_tx |

- **SCLKドメインのリセット解除**：SCLKが止まっている間（CS#がHighの間）にaresetnを解除する、という運用上の条件で安全性を確保しています。
- **CS#によるリセット**：CS#の立ち上がりで、FSM、シフトレジスタ、出力イネーブル、`pop_pending`が非同期にクリアされます。バスは即座にHi-Zになり、まだ確定していないポップは取り消されます。

### 4.3 CDC一覧

| 信号 | 送り元 → 送り先 | 方式 | 制約 |
|---|---|---|---|
| wgray[AW:0] | aclk → sclk | グレイコード、2段FF（rq1、rq2） | `set_max_delay -datapath_only` |
| rgray[AW:0] | sclk → aclk | グレイコード、2段FF（wq1、wq2） | `set_max_delay -datapath_only` |
| mem → rdata | aclk → sclk | 書き込みからポインタ公開まで2エッジ以上あるので、読む時点で安定 | `set_max_delay -datapath_only` |
| aresetn | 非同期 → sclk | 非同期リセット | `set_false_path` |
| qspi_cs_n | 非同期 → sclk | 非同期リセット（解除タイミングはプロトコルで保証） | `set_false_path` |

- **空判定の伝わり方**：aclk側で書き込んでから、sclk側の`rempty`に反映されるまで、SCLK立ち上がり2回かかります。トランザクションの間しかSCLKは動きませんが、最初のロード（立ち上がり#18）までに16エッジ以上あるので、必ず反映されます。
- **満杯判定の伝わり方**：sclk側でポップしてから、aclk側の`wfull`が解除されるまで、ACLK 2〜3サイクルかかります。判定は安全側（満杯を早めに出す側）にずれるだけなので、問題ありません。

---

## 5. QSPIプロトコル仕様

### 5.1 トランザクション構成

| 立ち上がり# | フェーズ | IO0 | IO1〜3 | 内部状態（qspi_cmd_ctrl） |
|---|---|---|---|---|
| 1〜8 | コマンド | マスタが駆動（スレーブがサンプル） | Hi-Z | ST_CMD |
| 9〜18 | ダミー | Hi-Z（マスタは立ち上がり#8の直後の立ち下がりで解放） | Hi-Z | ST_DUMMY |
| 18 | 最初のロード | Hi-Z（このエッジで内部に準備するだけ） | Hi-Z | ST_DUMMY → ST_DATA |
| 18の直後の立ち下がり | 駆動開始 | スレーブが駆動を開始（Quad/Dualの場合） | 駆動開始 | ST_DATA |
| 19〜 | データ | スレーブが立ち下がりで変え、マスタが立ち上がりでサンプル | ← | ST_DATA |

スレーブは、チャンクkを立ち上がり#(18+k)で内部（`io_o_p`）に準備し、その直後の立ち下がりでパッドに出します。マスタはそれを立ち上がり#(19+k)でサンプルします。つまり、マスタとスレーブのどちらも「立ち下がりで出力し、立ち上がりで取り込む」形で、マスタから見たタイミング（最初のサンプルが立ち上がり#19）は変わりません。

### 5.2 コマンド

| コマンド | 応答 | 1ワードあたりのクロック数 |
|---|---|---|
| 0x30（CMD_QUAD） | Quad | 8 |
| 0x20（CMD_DUAL） | Dual | 16 |
| 0x10（CMD_SPI） | SPI | 32 |
| その他 | 無応答。CS#が解除されるまで全IOがHi-Z | － |

### 5.3 レーン割当

1ワードのビットを各IOにどう割り当てるかを示します。tは出力を始めてからのクロック番号です。

| モード | t=0 | t=1 | … | 最後 | 使わないIO |
|---|---|---|---|---|---|
| Quad | IO3..0 = b31..b28 | b27..b24 | … | b3..b0（t=7） | なし |
| Dual | IO1,IO0 = b31,b30 | b29,b28 | … | b1,b0（t=15） | IO2、IO3（Hi-Z） |
| SPI | IO1 = b31 | b30 | … | b0（t=31） | IO0、IO2、IO3（Hi-Z） |

### 5.4 波形：Quad Read（Mode 0、1ワード読み出し）

マスタが1ワード（チャンクa0〜a7）だけ読んで止める例です。上の目盛りの数字が立ち上がり#です。中央の横線はHi-Z、`aN`はワード0のチャンクN、`b0`はワード1の最初のチャンクを表します。`state`、`cnt`、`start`、`rem`、`take`、`io_o_p`、`fifo_rdata`、`fifo_pop`は内部信号です。`io_o_p`は立ち上がりで準備する次のチャンクで、パッド（`IO[3:0]`）にはその直後の立ち下がりで出ます。`fifo_rdata`はFIFOの先頭ワード（FWFT）で、ワード0をw0、ワード1をw1と表します。IO0（マスタ出力）とパッドは立ち下がりで変化するので、半周期の位置で変わるように描いています。テキスト版では、途中のサイクルを`~`で省略しています。

![Quad Read（Mode 0、1ワード読み出し）](wave/w1.svg)

<details><summary>WaveDromソース（wave/w1.json）</summary>

```wavedrom
{"signal": [{"name": "SCLK (mode 0)", "wave": "0.PPPPPPPPPPPPPPPPPPPPPPPPPPl"}, {"name": "CS#", "wave": "10..........................1"}, {"name": "IO0 (M->S)", "wave": "z========z..................", "data": ["c7", "c6", "c5", "c4", "c3", "c2", "c1", "c0"], "phase": -0.5}, {}, {"name": "IO[3:0] (S->M)", "wave": "z......................................=.=.=.=.=.=.=.=.=z.", "data": ["a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "b0"], "period": 0.5}, {"name": "io_oe (pad)", "wave": "0......................................1................0.", "period": 0.5}, {}, ["qspi_cmd_ctrl", {"name": "state", "wave": "=........=.........=........=", "data": ["CMD", "DMY", "DAT", "CMD"]}, {"name": "cnt", "wave": "=.==================.........", "data": ["0", "1", "2", "3", "4", "5", "6", "7", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]}, {"name": "start", "wave": "0.................10........."}], ["qspi_tx", {"name": "rem", "wave": "=..................==========", "data": ["0", "7", "6", "5", "4", "3", "2", "1", "0", "7", "0"]}, {"name": "take", "wave": "0.................10......10."}, {"name": "io_o_p", "wave": "=..................==========", "data": ["0", "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "b0", "0"]}], {}, ["FIFO read IF", {"name": "fifo_rdata", "wave": "=...................=........", "data": ["w0", "w1"]}, {"name": "fifo_pop", "wave": "0..................10......10"}]], "head": {"text": "Quad Read : mode 0, 1 word read (tick = SCLK rising edge #)", "tick": "- - 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 - - -"}, "foot": {"text": "pads change on SCLK falling edge, master samples on rising edge. a0..a7 = w0, b0 = w1 (loaded at rise#26, not popped: CS# rises)"}, "config": {"hscale": 1}}
```

</details>

<details><summary>テキスト版（ASCII）</summary>

```
rise#               1       2          7       8       9          17      18      19      20         25      26  
SCLK(mode0) ________/---\___/--- ~ ____/---\___/---\___/--- ~ ____/---\___/---\___/---\___/--- ~ ____/---\___/---\_______
CS#         ----\_______________ ~ ________________________ ~ ________________________________ ~ ____________________/---
IO0 (M->S)  zzzzXc7=====Xc6===== ~ Xc1=====Xc0=====zzzzzzzz ~ zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz ~ zzzzzzzzzzzzzzzzzzzzzzzz
IO[3:0](S)  zzzzzzzzzzzzzzzzzzzz ~ zzzzzzzzzzzzzzzzzzzzzzzz ~ zzzzzzzzzzzzzzzzXa0=====Xa1===== ~ Xa6=====Xa7=====Xb0=zzzz
io_oe(pad)  ____________________ ~ ________________________ ~ ________________/--------------- ~ --------------------\___
state       XCMD================ ~ XCMD========XDMY======== ~ XDMY========XDAT================ ~ XDAT================XCMD
cnt         X0======X1======X2== ~ X6==X7======X0======X1== ~ X8==X9======X0================== ~ X0======================
start       ____________________ ~ ________________________ ~ ____/-------\___________________ ~ ________________________
rem         X0================== ~ X0====================== ~ X0==========X7======X6======X5== ~ X1==X0======X7======X0==
take        ____________________ ~ ________________________ ~ ____/-------\___________________ ~ ____/-------\___________
io_o_p      X0================== ~ X0====================== ~ X0==========Xa0=====Xa1=====Xa2= ~ Xa6=Xa7=====Xb0=====X0==
fifo_rdata  Xw0================= ~ Xw0===================== ~ Xw0=================Xw1========= ~ Xw1=====================
fifo_pop    ____________________ ~ ________________________ ~ ____________/-------\___________ ~ ____________/-------\___
```

</details>

- **立ち上がり#8**：`cmd_done`になり、ST_DUMMYへ遷移します。`mode`が確定します。
- **立ち上がり#17〜#18の間**：`start`（= `dummy_done`）が1になります。
- **立ち上がり#18**：`fifo_rdata`（w0）をロードし、先頭のチャンクa0を`io_o_p`に、OEの値を`io_oe_p`に準備します。`pop_pending`が1になります。この時点ではパッドはまだHi-Zです。
- **#18の直後の立ち下がり**：パッドのレジスタが`io_o_p`と`io_oe_p`を取り込み、a0の駆動を始めます。
- **立ち上がり#19**：マスタがa0をサンプルします。同じエッジで`fifo_pop`が有効になり、w0をポップします。`fifo_rdata`は直後にw1に変わります。
- **立ち上がり#26**：マスタはa7をサンプルします。同じエッジで、スレーブはワード1をロードして`io_o_p`にb0を準備し、`pop_pending`が1になります。
- **#26の直後の立ち下がり**：パッドにb0が出ます（Mode 0では、マスタがCS#を上げる前に最後の立ち下がりが来るため）。
- **CS#の立ち上がり**：`arst`によってパッドはすぐにHi-Zに戻り、`pop_pending`もクリアされるので、ワード1は**消費されません**。

### 5.5 波形：Mode 3の開始

![Mode 3の開始](wave/w3.svg)

<details><summary>WaveDromソース（wave/w3.json）</summary>

```wavedrom
{"signal": [{"name": "SCLK (mode 3)", "wave": "1.010101"}, {"name": "CS#", "wave": "10......"}, {"name": "IO0 (M->S)", "wave": "z.=.=.=.", "data": ["c7", "c6", "c5"]}, {"name": "rise#", "wave": "x..=.=.=", "data": ["1", "2", "3"]}], "head": {"text": "Mode 3 start (half-cycle per slot)"}, "config": {"hscale": 1}}
```

</details>

<details><summary>テキスト版（ASCII）</summary>

```
rise#                   1       2       3   
SCLK(mode3) --------\___/---\___/---\___/---
CS#         ----\___________________________
IO0 (M->S)  zzzzzzzzXc7=====Xc6=====Xc5=====
```

</details>

Mode 3では、CS#が下がった直後に立ち下がりが1回来ます。この立ち下がりでパッドのレジスタが動きますが、取り込むのはリセット直後の値（データ0、OE=0）なので、バスはHi-Zのままです。以降の動作はMode 0と同じです。Mode 3ではトランザクションがSCLK=Highで終わるので、最後の立ち下がりは来ません。

### 5.6 波形：ワード境界（Quad、読み出しを続ける場合）

![ワード境界](wave/w2.svg)

<details><summary>WaveDromソース（wave/w2.json）</summary>

```wavedrom
{"signal": [{"name": "SCLK", "wave": "PPPPPP"}, {"name": "io_o_p (rise)", "wave": "======", "data": ["a5", "a6", "a7", "b0", "b1", "b2"]}, {"name": "IO[3:0] (pad)", "wave": "==.=.=.=.=.=", "data": ["a4", "a5", "a6", "a7", "b0", "b1", "b2"], "period": 0.5}, {"name": "rem", "wave": "======", "data": ["2", "1", "0", "7", "6", "5"]}, {"name": "take", "wave": "0.10.."}, {"name": "fifo_rdata", "wave": "=...=.", "data": ["w1", "w2"]}, {"name": "fifo_pop", "wave": "0..10."}], "head": {"text": "Word boundary : quad, read continues", "tick": 23}, "foot": {"text": "w1 (b*) loaded at rise#26, on the pad from the next falling edge, popped at rise#27 (master samples b0)"}, "config": {"hscale": 1.7}}
```

</details>

<details><summary>テキスト版（ASCII）</summary>

```
rise#           24      25      26      27      28  
SCLK        ____/---\___/---\___/---\___/---\___/---
io_o_p      Xa5=Xa6=====Xa7=====Xb0=====Xb1=====Xb2=
IO[3:0](S)  Xa5=====Xa6=====Xa7=====Xb0=====Xb1=====
rem         X2==X1======X0======X7======X6======X5==
take        ____________/-------\___________________
fifo_rdata  Xw1=========================Xw2=========
fifo_pop    ____________________/-------\___________
```

</details>

ワード1は、立ち上がり#26でロードし（`io_o_p`にb0）、直後の立ち下がりでパッドに出して、#27でポップします。#27はマスタがb0をサンプルするエッジでもあるので、このとき初めてワード1は「読まれた」と確定します。

### 5.7 異常系とその他の動作

| 状況 | 動作 |
|---|---|
| ロード時にFIFOが空 | `UNDERFLOW_WORD`を出力し、ポップしない。ワードの途中でデータが届いても、次のワード境界まで反映しない |
| 未定義コマンド | ST_IGNOREへ遷移。出力イネーブルはOFFのまま、ポップもしない |
| ワードの途中でCS#解除 | そのワードは立ち上がり#(ロード+1)でポップ済みなので、破棄される |
| ワード境界の直後にCS#解除 | 次のワードはロードされただけでポップされていないので、次回のトランザクションで先頭から出力される |
| ダミー中、コマンド中にCS#解除 | ST_CMDに戻る。何も消費しない |
| 1回のCS#アサートの中で2つ目のコマンド | 受け付けない（ST_DATAのまま、データの送出を続ける） |

### 5.8 タイミング設計

| 経路 | 使える時間 | 内訳 |
|---|---|---|
| 出力（スレーブ → マスタ） | **半周期 = 10ns**（SCLKのLow期間） | SCLKの基板遅延 ＋ スレーブの出力遅延（SCLKピン → BUFG → 立ち下がりの出力FF → OBUF、概算5〜7ns）＋ データの基板遅延 ＋ マスタのセットアップ時間 |
| 出力のホールド | 半周期の余裕あり | 次のデータは次の立ち下がりで出るので、マスタのホールド時間に対して約半周期の余裕がある |
| 入力（マスタ → スレーブ、IO0） | 半周期 = 10ns | マスタは立ち下がりで変え、スレーブは立ち上がりでサンプル |

> **50MHzでは出力のセットアップが厳しい**：出力の往復の合計（例：基板1 ＋ FPGA 5〜7 ＋ 基板1 ＋ Tsu 2 ＝ 9〜11ns）を、半周期10nsに収める必要があります。FPGA内部の遅延が大きいと、50MHzでは成立しない可能性があります。成立しない場合は、SCLKを下げる（例：40MHzなら半周期12.5ns）、マスタ側でサンプルを遅らせる、などの対策が必要です。必ずVivadoの`report_timing`で確認してください。

出力レジスタ（`io_o`、`io_oe`）はIOBに格納する前提です。概算値はVivadoの実測値に置き換えてください。

XDCの各制約の詳しい解説（式の導出、セットアップ／ホールドの図、Vivadoでの確認手順）は、`docs/timing_constraints.md`を参照してください。

---

## 6. AXI Stream入力とCRC

### 6.1 プロトコル

- AXI4-Streamに準拠します（TVALIDがTREADYに依存しないこと、という規則はマスタ側の責任です）。
- パケットの区切りはTLASTだけで決まります。リセット後の最初のワード、またはTLASTの次のワードが、パケットの先頭です。
- TREADYは次の場合に0になります。
  - FIFOが満杯のとき
  - CRCワードを挿入するサイクル（1パケットにつき1サイクル）
  - リセット中（同期化後のリセットがLowの間）。リセット中に送られたデータを「受け取った」と誤認させないため

### 6.2 CRC-32の定義

| 項目 | 値 |
|---|---|
| 生成多項式 | 0x04C11DB7（ビット反転形 0xEDB88320） |
| 初期値 | 0xFFFFFFFF |
| 入力のビット反転 | あり（各バイトをLSBから入れる） |
| 出力のビット反転 | あり |
| 最終XOR | 0xFFFFFFFF |
| バイトの投入順 | 各ワードのTDATA[31:24] → [23:16] → [15:8] → [7:0] |
| 出力ワード | CRC値そのもの。`zlib.crc32(バイト列)`の値と一致し、QSPI上ではbit31から送られる |

Pythonでの確認方法：`zlib.crc32(b"".join(w.to_bytes(4, "big") for w in words))`

### 6.3 波形：CRCの挿入

3ワードのパケット（D0〜D2）に続いて、次のパケットの先頭E0が来る例です。C0〜C2はCRCの途中の値、INIは初期値です。

![CRCの挿入](wave/w4.svg)

<details><summary>WaveDromソース（wave/w4.json）</summary>

```wavedrom
{"signal": [{"name": "aclk", "wave": "PPPPPPP"}, {"name": "s_axis_tvalid", "wave": "01....0"}, {"name": "s_axis_tdata", "wave": "x====.x", "data": ["D0", "D1", "D2", "E0"]}, {"name": "s_axis_tlast", "wave": "0..10.."}, {"name": "s_axis_tready", "wave": "1...01."}, {}, {"name": "state", "wave": "=...==.", "data": ["DATA", "CRC", "DATA"]}, {"name": "crc", "wave": "=.=====", "data": ["INIT", "C0", "C1", "C2", "INIT", "E0'"]}, {"name": "fifo_wr_en", "wave": "01....0"}, {"name": "fifo_wdata", "wave": "x=====x", "data": ["D0", "D1", "D2", "~C2", "E0"]}], "head": {"text": "AXIS input / CRC insertion (tick = aclk cycle)", "tick": 0}, "config": {"hscale": 1.4}}
```

</details>

<details><summary>テキスト版（ASCII）</summary>

```
cycle       c0      c1      c2      c3      c4      c5      c6      
aclk        ----\___/---\___/---\___/---\___/---\___/---\___/---\___
tvalid      ________/---------------------------------------\_______
tdata       xxxxxxxxXD0=====XD1=====XD2=====XE0=============xxxxxxxx
tlast       ________________________/-------\_______________________
tready      --------------------------------\_______/---------------
state       XDAT============================XCRC====XDAT============
crc         XINI============XC0=====XC1=====XC2=====XINI====XE0'====
fifo_wr_en  ________/---------------------------------------\_______
fifo_wdata  xxxxxxxxXD0=====XD1=====XD2=====X~C2====XE0=====xxxxxxxx
```

</details>

- c3でTLASTのワードを受け取ると、ST_CRCに遷移します。
- c4で、TREADYを0にしたまま、CRCワード（~C2）をFIFOに書き込みます。
- c5でST_DATAに戻り、E0を受け取ります。

### 6.4 スループット

| 経路 | 速度 |
|---|---|
| AXIS入力 | 最大400MB/s（100MHz × 4B。ただし1パケットにつき1サイクルのCRC挿入がある） |
| QSPI Quad出力 | 25MB/s（50MHz × 4bit） |
| QSPI Dual出力 | 12.5MB/s |
| QSPI SPI出力 | 6.25MB/s |

---

## 7. モジュール詳細

### 7.1 qspi_rsp（トップ）

下位モジュールを接続するだけの構造記述です。論理は持ちません。検証用の観測信号として`fifo_wr_fire = fifo_wr_en & ~fifo_full`を持ちます。

**モジュール間信号**

| 信号 | 送り元 → 送り先 | 幅 | 内容 |
|---|---|---|---|
| arst_n_sync | u_rst_sync → u_crc、u_fifo（書き込み側） | 1 | 同期化済みのリセット |
| fifo_wr_en | u_crc → u_fifo | 1 | 書き込み要求（満杯のときは0） |
| fifo_wdata | u_crc → u_fifo | 32 | 書き込みデータ（データまたはCRC） |
| fifo_full | u_fifo → u_crc | 1 | 満杯 |
| fifo_rdata | u_fifo → u_core | 32 | FIFOの先頭ワード（FWFT） |
| fifo_empty | u_fifo → u_core | 1 | 空 |
| fifo_pop | u_core → u_fifo | 1 | 先頭ワードの破棄（ポップ）。読み出し要求ではない |

### 7.2 rst_sync

| レジスタ | 幅 | リセット値 | 更新内容 |
|---|---|---|---|
| sync1 | 1 | 0 | 常に1を取り込む |
| sync2 | 1 | 0 | sync1を取り込む |

出力は`srst_n = sync2`です。aresetnがLowになるとすぐにアサートされ、解除はACLK 2サイクル後になります。

### 7.3 axis_crc32_append

**ポート**

| ポート | 方向 | 幅 | 内容 |
|---|---|---|---|
| clk | in | 1 | aclk |
| rst_n | in | 1 | 同期化済みのリセット |
| s_axis_tdata、tvalid、tlast | in | 32/1/1 | AXIS入力 |
| s_axis_tready | out | 1 | `rst_n & (state == ST_DATA) & ~fifo_full`（リセット中は0） |
| fifo_wr_en | out | 1 | `rst_n &`（ST_DATAのときは`tvalid & ~full`、ST_CRCのときは`~full`） |
| fifo_wdata | out | 32 | ST_DATAのときは`tdata`、ST_CRCのときは`~crc` |
| fifo_full | in | 1 | FIFOの満杯 |

**レジスタ**

| レジスタ | 幅 | リセット値 | 更新条件 |
|---|---|---|---|
| state | 1 | ST_DATA | `in_fire & tlast`でST_CRCへ。`crc_fire`でST_DATAへ |
| crc | 32 | 0xFFFFFFFF | `in_fire`のとき`crc_next`。`crc_fire`のとき初期値に戻す |

**組み合わせ信号**：`in_fire = tvalid & tready`、`crc_fire = (state == ST_CRC) & ~fifo_full`、`crc_next = crc32_d32(crc, tdata)`

**ステートマシン**

```mermaid
stateDiagram-v2
  [*] --> ST_DATA
  ST_DATA --> ST_CRC : in_fire & tlast
  ST_CRC --> ST_DATA : ~fifo_full（CRCを書き込む）
```

| 現在の状態 | 条件 | 次の状態 | 出力 |
|---|---|---|---|
| ST_DATA | `in_fire & tlast` | ST_CRC | tready = ~full、wdata = tdata |
| ST_DATA | 上記以外 | ST_DATA | 同上 |
| ST_CRC | `~fifo_full` | ST_DATA | tready = 0、wr_en = 1、wdata = ~crc |
| ST_CRC | `fifo_full` | ST_CRC | tready = 0、wr_en = 0 |

### 7.4 crc32_d32

| ポート | 方向 | 幅 | 内容 |
|---|---|---|---|
| crc_in | in | 32 | 現在のCRC（反転形） |
| data | in | 32 | 入力ワード |
| crc_out | out | 32 | 4バイト分を更新した後のCRC |

組み合わせ回路だけのモジュールです。1ビットずつ更新するループ（4バイト×8ビット）を書いており、合成時に32bit幅のXOR回路に展開されます。初期値と最終XORは呼び出し側で処理します。

### 7.5 async_fifo

**ポート**

| ポート | 方向 | 幅 | クロック | 内容 |
|---|---|---|---|---|
| wclk、wrst_n | in | 1 | － | 書き込みクロックとリセット |
| wr_en、wdata | in | 1/DW | wclk | 書き込み（満杯のときは無視） |
| wfull | out | 1 | wclk | 満杯（レジスタ出力） |
| rclk、rrst_n | in | 1 | － | 読み出しクロックとリセット（非同期） |
| rd_pop | in | 1 | rclk | 先頭ワードをポップする（空のときは無視）。読み出し要求ではない |
| rdata | out | DW | rclk | 先頭ワード（FWFT、メモリを非同期に読む） |
| rempty | out | 1 | rclk | 空（組み合わせ回路の出力） |

**レジスタ**

| レジスタ | 幅 | ドメイン | リセット値 | 更新内容 |
|---|---|---|---|---|
| mem | DW × 2^AW | wclk | なし | `wr_fire`のとき`mem[wbin] <= wdata` |
| wbin | AW+1 | wclk | 0 | `wbin + wr_fire` |
| wgray | AW+1 | wclk | 0 | `bin2gray(wbin_next)` |
| wfull | 1 | wclk | 0 | `wgray_next == {~wq2[AW:AW-1], wq2[AW-2:0]}` |
| wq1_rgray、wq2_rgray | AW+1 | wclk | 0 | rgrayを2段FFで同期化 |
| rbin | AW+1 | rclk | 0 | `rbin + pop_fire`（`pop_fire = rd_pop & ~rempty`） |
| rgray | AW+1 | rclk | 0 | `bin2gray(rbin_next)` |
| rq1_wgray、rq2_wgray | AW+1 | rclk | 0 | wgrayを2段FFで同期化 |

`rempty = (rgray == rq2_wgray)`です。ポインタにAW+1ビット目を持たせることで、満杯と空を区別します。メモリはリセットなしの非同期読み出しなので、LUTRAMとして推論されます（深さ64ならRAM64M8が5個）。

**FWFTとポップのタイミング**：`rdata`には、要求しなくてもFIFOの先頭ワードが常に出ています。`rd_pop`は「読み出し要求」ではなく、「使い終わった先頭ワードを捨てる」信号です。使う側（qspi_tx）は、`rdata`を取り込んだ次のエッジで`rd_pop`をアサートします。そのため、データを使うのはポップより1エッジ前です（読み出しレイテンシは0ではなく、データが先に出ている）。`rbin`が更新されると、メモリが非同期読み出しなので、`rdata`はすぐに次のワードに変わります。

### 7.6 qspi_slave_core

`arst = qspi_cs_n | ~rst_n`を作り、u_cmdとu_txを接続するだけの構造記述です。

**モジュール間信号**

| 信号 | 送り元 → 送り先 | 幅 | 内容 |
|---|---|---|---|
| arst | core → u_cmd、u_tx | 1 | SCLKドメインの非同期リセット |
| mode | u_cmd → u_tx | 2 | 応答の線数（M_NONE、M_SPI、M_DUAL、M_QUAD）。ST_DUMMY以降で有効 |
| start | u_cmd → u_tx | 1 | 最初のロードを行うエッジを示す（組み合わせ回路のパルス） |
| data_phase | u_cmd → u_tx | 1 | ST_DATA中は1 |

### 7.7 qspi_cmd_ctrl

**ポート**

| ポート | 方向 | 幅 | 内容 |
|---|---|---|---|
| sclk | in | 1 | qspi_sclk |
| arst | in | 1 | 非同期リセット（アクティブHigh） |
| io0_i | in | 1 | IO0の入力 |
| mode | out | 2 | デコード結果（レジスタ） |
| start | out | 1 | `dummy_done` |
| data_phase | out | 1 | `state == ST_DATA` |

**レジスタ**

| レジスタ | 幅 | リセット値 | 更新条件 |
|---|---|---|---|
| state | 2 | ST_CMD | 下のFSMのとおり |
| cnt | 8 | 0 | `cmd_done`または`dummy_done`のとき0。それ以外で、ST_CMDかST_DUMMYなら+1 |
| cmd_sr | 7 | 0 | ST_CMDのとき`{cmd_sr, io0_i}`の下位7bitを取り込む |
| mode | 2 | M_NONE | `cmd_done`のとき`decode_cmd({cmd_sr, io0_i})` |

**組み合わせ信号**

- `cmd_done = (state == ST_CMD) && (cnt == 7)`：立ち上がり#8
- `dummy_done = (state == ST_DUMMY) && (cnt == DUMMY_CYCLES - 1)`：立ち上がり#(8+DUMMY_CYCLES)

**ステートマシン**

```mermaid
stateDiagram-v2
  [*] --> ST_CMD : arst（CS# High）
  ST_CMD --> ST_DUMMY : cmd_done かつ 定義済みコマンド
  ST_CMD --> ST_IGNORE : cmd_done かつ 未定義コマンド
  ST_DUMMY --> ST_DATA : dummy_done（start）
  ST_DATA --> ST_DATA
  ST_IGNORE --> ST_IGNORE
```

| 状態 | 符号 | 意味 | 遷移条件 → 次の状態 | 出力 |
|---|---|---|---|---|
| ST_CMD | 2'd0 | コマンドを受信中（立ち上がり#1〜8） | 定義済みで`cmd_done` → ST_DUMMY。未定義で`cmd_done` → ST_IGNORE | start = 0、data_phase = 0 |
| ST_DUMMY | 2'd1 | ダミー（#9〜#18） | `dummy_done` → ST_DATA | start = dummy_done |
| ST_DATA | 2'd2 | データを送出中 | （CS#解除まで留まる） | data_phase = 1 |
| ST_IGNORE | 2'd3 | 無応答 | （CS#解除まで留まる） | すべて0 |

どの状態からでも、`arst`（CS#がHigh、またはシステムリセット）で非同期にST_CMDへ戻ります。

### 7.8 qspi_tx

**ポート**

| ポート | 方向 | 幅 | 内容 |
|---|---|---|---|
| sclk、arst | in | 1 | クロックと非同期リセット |
| mode、start、data_phase | in | 2/1/1 | qspi_cmd_ctrlから |
| fifo_rdata、fifo_empty | in | 32/1 | FIFOの先頭ワードと空 |
| fifo_pop | out | 1 | `pop_pending` |
| io_o、io_oe | out | 4/4 | パッドへ（IOBのレジスタ、**SCLKの立ち下がり**で更新） |

**組み合わせ信号**

| 信号 | 式 | 意味 |
|---|---|---|
| take | `start \| (data_phase & rem == 0)` | このエッジでワードをロードする |
| shift | `data_phase & ~take` | このエッジで次のチャンクを出力する |
| word | `fifo_empty ? UNDERFLOW_WORD : fifo_rdata` | ロードするワード |

**レジスタ**

| レジスタ | 幅 | リセット値 | 更新条件 |
|---|---|---|---|
| sreg | 32 | 0 | `take`のとき`shift_out(mode, word)`、`shift`のとき`shift_out(mode, sreg)` |
| rem | 5 | 0 | `take`のとき`chunks_m1(mode)`（Quadは7、Dualは15、SPIは31）、`shift`のとき-1 |
| pop_pending | 1 | 0 | `take & ~fifo_empty`（毎エッジ更新） |
| io_o_p | 4 | 0 | 立ち上がり：`take`のとき`lane_out(mode, word)`、`shift`のとき`lane_out(mode, sreg)` |
| io_oe_p | 4 | 0 | 立ち上がり：`start`のとき`lane_oe(mode)`（Quadは1111、Dualは0011、SPIは0010） |
| io_o | 4 | 0 | **立ち下がり**：`io_o_p`を取り込む（パッドへ、IOB） |
| io_oe | 4 | 0 | **立ち下がり**：`io_oe_p`を取り込む（パッドへ、IOB） |

立ち下がりのレジスタ以外は、すべて立ち上がりで動きます。立ち上がりの段（`io_o_p`、`io_oe_p`）から立ち下がりの段（`io_o`、`io_oe`）への経路は、半周期（10ns）で検査されます。

**ワード送出のサイクル**

1. ロードする立ち上がり（`take`）：先頭のチャンクを`io_o_p`に準備し、残りを`sreg`に入れます。`rem`には（チャンク数−1）を設定します。FIFOにデータがあれば`pop_pending`を1にします。
2. その直後の立ち下がり：パッドのレジスタが先頭のチャンクを出力します。
3. 次の立ち上がり：マスタが先頭のチャンクをサンプルし、同時に`fifo_pop = pop_pending`によってポップが確定します。`shift`で次のチャンクを`io_o_p`に準備します。
4. `rem == 0`の次の立ち上がりで、また1に戻ります。

ポップを1エッジ遅らせる理由：マスタが最後のチャンクをサンプルする立ち上がりで、スレーブは次のワードをロードします。ロードした時点でポップすると、マスタが読まないワードまで失われます（5.4節の立ち上がり#26を参照）。ポップを「マスタが先頭のチャンクをサンプルする立ち上がり」に遅らせることで、実際に読まれ始めたワードだけを消費します。

---

## 8. 実装上の注意と制約

| 項目 | 内容 |
|---|---|
| SCLKのピン | GC（クロック入力対応）ピンに配置する。BUFGを経由するのでクロック挿入遅延が出力遅延に加わる |
| IOB | `io_o`と`io_oe`（立ち下がりのFF）はIOBへ格納する（XDCで指定）。立ち下がりのFFは、IOB内のクロック反転で実現される想定。OEは極性の都合で格納されない場合もあるので、配置配線後のレポートで確認する |
| CDC制約 | `set_clock_groups`は使わず、`set_max_delay -datapath_only`で指定する |
| 入出力遅延 | XDCの先頭にある外部パラメータ（変数）を、ASICと基板の値に置き換える。式にはSCLKの基板遅延も含める（`docs/timing_constraints.md`の5章と6章） |
| CS#のノイズ | CS#は非同期リセットなので、グリッチ（ノイズによる一瞬のパルス）でトランザクションが中断される。基板のSI（信号品質）に注意する |
| リセット解除 | aresetnはCS#がHighの間に解除する |
| include | `qspi_defs.vh`をインクルードパスに含める（Vivadoではソースとして追加すれば自動で見つかる） |
| バッファ容量 | LUTRAMで実装される。FIFO_AWを大きくすると、LUTの消費が比例して増える |
| メモリの種類 | FWFTはメモリを非同期に読めることが前提。BRAMのような同期読み出しのメモリに置き換えると、ポップしてから`rdata`が更新されるまで1クロック遅れる。ワード間は最短でも8 SCLKあるので、先読みのレジスタを1段追加すれば対応できる |
| リソース概算 | LUT 約410、FF 162（うち立ち下がり7）、RAM64M8 5個（YosysのUltraScale+向け合成による参考値） |

---

## 9. 検証

### 9.1 環境

| 要素 | 内容 |
|---|---|
| シミュレータ | Icarus Verilog（`-g2005`） |
| テストベンチ | `sim/tb_qspi_rsp.v`（結果を自動で判定する） |
| 期待値（1） | TB内のスコアボード。AXISのハンドシェイクを記録し、CRCはTBが独自に計算して、読み出した全ワードと比較する |
| 期待値（2） | `sim/gen_vectors.py`。ランダム試験部分のCRCは、Pythonのzlibで計算する（RTLやTBとは別の実装）。比較は`sim/check.py` |
| 単発の実行 | `sim/run.sh [seed] [dump]` |
| 回帰試験 | `sim/run_all.sh`（seed×パラメータ構成で13通り） |
| ミューテーション試験 | `sim/mutation.py [seed]`（RTLにバグを入れた17種で、テストベンチがFAILすることを確認） |

**実行時のオプション**

| 指定方法 | 内容 |
|---|---|
| `./run.sh 3 dump` | 波形ダンプ（VCD）を`tb.vcd`に出力する。`DUMPFILE=x.vcd`でファイル名を変えられる |
| `vvp tb.vvp +dump +dumpfile=x.vcd` | vvpを直接実行する場合の指定方法 |
| `PARAMS="-DFIFO_AW=2 -DDUMMY=1" ./run.sh` | DUTのパラメータを変える |
| `PARAMS="-DSCLK_HALF=50.0" ./run.sh` | SCLKの半周期を変える（単位はns。既定値10.0 = 50MHz） |

### 9.2 試験フェーズ

| フェーズ | 内容 | 主に確認すること |
|---|---|---|
| reset | リセット中にTVALIDを上げる | リセット中はTREADY=0 |
| P1 | バッファが空 | 3種類の線数でアンダーフロー時の値が出ること。未定義コマンド8種（0x00、0xFF、0x31、0x11、0x21、0x70、0x18、0x55）に無応答。出力開始の直後にCS#解除。CS#がHighのときのSCLKを無視 |
| P2a | 中断・無視されるトランザクション | コマンドの1、4、7ビット目でのCS#解除、ダミーの1サイクル目と最終サイクルの手前での解除、CS#がHighのときのSCLK、未定義コマンド、出力開始の直後の解除。これらの後もデータが失われないこと |
| P2b | 途中まで読んだワードの境界値 | SPIで31/32ビット、Dualで1/16チャンク、Quadで7/8チャンク読んで中断。受け取った先頭部分が正しく、そのワードが破棄されること |
| P2c | トランザクションの途中でアンダーフロー | データとCRCに続けてアンダーフロー時の値が出ること。1ワードのパケット |
| P2d | FIFOが満杯でCRCが待たされる | ちょうどFIFOの深さと同じ長さのパケットで満杯になり、CRCが待たされ、TREADY=0になること。読み出しで解消すること |
| P2e | システムリセットの割り込み | TLASTの前・読み出しの途中にリセット。IOが即座にHi-Zになること。FIFOが空になり、CRCが初期値から計算し直されること |
| P2f | 書き込みと出力開始のレース | AXISの書き込みタイミングを、出力開始の前後で1nsずつずらして繰り返す（4 SCLK周期分）。出力されたワードがアンダーフロー時の値のときは何も消費しないこと。結果としてアンダーフロー時の値とデータの両方が出たことも確認する |
| P3 | ランダム試験 | 3種類の線数、Mode 0/3、長さ、途中までの読み出し（1〜チャンク数−1）、未定義コマンドやダミー中断の割り込み、TVALIDのランダムな空き、100語のパケット |
| P4 | 全部読んだ後 | アンダーフロー時の値が出ること。スコアボードが空であること |

すべてのトランザクションで、次の点も毎回確認しています。

- コマンド中にIO3〜1がHi-Zであること
- ダミー中に全IOがHi-Zであること。出力開始の立ち上がり#LAUNCHの後のHigh期間（立ち下がりの直前）もHi-Zであること。つまり、駆動が立ち下がりで始まること
- 立ち上がり#(LAUNCH+1)で値が有効であること
- **データが立ち下がりでしか変わらないこと**：各チャンクについて、立ち上がりの直前・直後（+1ns）・High期間の終わりの3点で値が同じであること
- 使わないIOがHi-Zであること
- CS#を上げた直後（1ns後）にHi-Zであること

CS#のHigh時間は、仕様の最小値の80nsにしています。トランザクションを始める時刻を0〜9.9nsのランダムでずらし、SCLKとACLKの位相関係を毎回変えています。

### 9.3 回帰構成

| 構成 | パラメータ | seed |
|---|---|---|
| default | FIFO_AW=6、DUMMY=10、SCLK 50MHz | 1〜6 |
| aw2_dummy1 | FIFO_AW=2（深さ4）、DUMMY=1 | 1、2 |
| aw3_dummy4 | FIFO_AW=3、DUMMY=4 | 3、4 |
| aw8_dummy20 | FIFO_AW=8（深さ256）、DUMMY=20 | 5 |
| sclk10mhz | SCLK 10MHz | 6 |
| sclk36mhz | SCLK 約36.5MHz（ACLKと整数比にならない周波数） | 7 |

結果：13構成すべてPASSしました（応答出力を立ち下がりに変更した後、全フェーズをやり直した結果）。

### 9.4 検出力の確認（ミューテーション試験）

RTLにわざとバグを入れ、テストベンチがFAILになることを確認しました（17種すべて検出）。

| 番号 | 入れたバグ | 検出したフェーズ |
|---|---|---|
| M1 | ポップを遅延させない（即時ポップ） | P2a |
| M2 | ダミーを1サイクル少なくする | P1 |
| M3 | CRCの最終XORをなくす | P2a、zlibとの比較 |
| M4 | 未定義コマンドでもDUMMY状態に進む | P2a |
| M5 | OEを常に全レーンONにする | P1 |
| M6 | リセット中のTREADYをマスクしない | reset |
| M7 | CS#でFSMをリセットしない | P1 |
| M8 | FIFOが満杯でもCRCを書き込む | P2d |
| M9 | `pop_pending`をCS#でクリアしない | P2a |
| M10 | アンダーフローでもポップを予約する | P2fでのみ検出 |
| M11 | リセットでCRCを初期化しない | P2e |
| M12 | `io_oe`をCS#でクリアしない | P1 |
| M13 | 空の判定を無視する（アンダーフロー時の値を出さない） | P1 |
| M14 | FIFOの満杯判定が1語遅れる | P2d |
| M15 | パッドのレジスタを使わず、立ち上がりの段から直接出力する（変更前のエッジアラインと同じ動作） | P1（High期間のHi-Zチェック） |
| M16 | OEだけ立ち上がりで変える（半周期早く駆動を始める） | P1（High期間のHi-Zチェック） |
| M17 | データだけ立ち上がりで変える | P2a（立ち上がり直後の保持チェック） |

`sim/mutation.py`で、上の17種をまとめて再実行できます。

## 10. 制限事項

- DDR（DTR）、アドレスフェーズ、書き込みコマンドには対応していません。
- 1回のCS#アサートで受け付けるコマンドは1つだけです。
- パケット長は4バイトの倍数に限ります（TKEEPなし）。
- 読み出し長はシステム側で既知（固定長）とします。長さヘッダやステータスを読むコマンドはありません。
- バッファの状態（フィル量、アンダーフローの発生）を外部に出す信号はありません。

## 11. 改版履歴

| 版 | 日付 | 内容 |
|---|---|---|
| 1.5 | 2026-11-30 | 仕様変更：応答出力をSCLKの立ち下がりに変更（センターアライン）。qspi_txに立ち下がりの出力段を追加。波形と試験を更新し、全試験をやり直し。ミューテーション試験をスクリプト化（17種） |
| 1.4 | 2026-11-28 | タイミング制約の解説書（timing_constraints.md）を追加。XDCの入出力遅延の式に、SCLKの基板遅延を反映 |
| 1.3 | 2026-11-28 | 不具合修正：リセット中のTREADYとfifo_wr_enをマスク。テストベンチを刷新（波形ダンプのオプション、スコアボード、コーナーケースとエラーケース、パラメータ違いの回帰、ミューテーション14種） |
| 1.2 | 2026-11-28 | 信号名を変更（`fifo_rd_en`→`fifo_pop`、FIFOの`rd_en`→`rd_pop`）。FWFTのポップであることを明確にするため。波形に`fifo_rdata`を追加 |
| 1.1 | 2026-11-28 | 波形をWaveDrom（SVG画像とJSONソース）に変更。ASCII版は折りたたみで残す |
| 1.0 | 2026-11-28 | 初版。qspi_slave_coreをqspi_cmd_ctrl（FSMを明示）とqspi_txに分割。CRCの演算をcrc32_d32として独立 |
