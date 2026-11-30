# qspi_rsp タイミング制約（XDC）解説書

| 項目 | 内容 |
|---|---|
| 対象ファイル | `constr/qspi_rsp_example.xdc` |
| 対象デバイス | AMD Artix UltraScale+（Vivado） |
| 関連文書 | `docs/design_spec.md`（回路の詳細仕様） |
| 版 | 1.1（2026-11-30） |

この文書は、`qspi_rsp`のXDCに書いた制約について、1行ずつ「何のための制約か」「値をどう決めたか」「セットアップとホールドがどう検査されるか」を説明します。

---

## 1. はじめに

### 1.1 この文書の読み方

| 章 | 内容 | 主な制約 |
|---|---|---|
| 2 | 全体像（どこにどんなタイミング経路があるか） | － |
| 3 | セットアップとホールドの基本 | － |
| 4 | クロックの定義 | `create_clock` |
| 5 | 入力：IO0（コマンド） | `set_input_delay` |
| 6 | 出力：IO3〜0（応答データと出力イネーブル） | `set_output_delay` |
| 7 | クロックドメインをまたぐ経路（CDC） | `set_max_delay -datapath_only` |
| 8 | 非同期リセット（aresetn、CS#） | `set_false_path` |
| 9 | IOBへのレジスタ格納 | `set_property IOB` |
| 10 | XDCの全文 | － |
| 11 | Vivadoでの確認手順とトラブルシュート | － |

### 1.2 外部パラメータ（XDCの先頭で定義している変数）

XDCでは、ASICと基板の数値をTclの変数として定義し、制約値は`expr`で計算しています。**値はすべて仮の値**です。ASICのデータシートと基板の配線長から求めた値に置き換えてください。

| 変数 | 仮の値 [ns] | 意味 |
|---|---|---|
| `T_SCLK` | 20.0 | SCLKの周期（50MHz） |
| `M_TCO_MAX` / `M_TCO_MIN` | 5.0 / 1.0 | マスタの出力遅延（SCLKの立ち下がりからIO0が変わるまで） |
| `M_TSU` | 2.0 | マスタのセットアップ時間（SCLKの立ち上がりに対して） |
| `M_TH` | 1.0 | マスタのホールド時間（SCLKの立ち上がりに対して） |
| `B_CLK_MAX` / `B_CLK_MIN` | 1.0 / 0.5 | 基板上の配線遅延：SCLK（マスタ → FPGA） |
| `B_DAT_MAX` / `B_DAT_MIN` | 1.0 / 0.5 | 基板上の配線遅延：IOx（片道） |
| `M_TCSS` | 10.0 | CS#の立ち下がりから最初のSCLK立ち上がりまでの時間（最小）。オプションBでのみ使用 |
| `B_CS_MAX` | 1.0 | 基板上の配線遅延：CS#（最大）。オプションBでのみ使用 |

> 基板の配線遅延は、FR-4の内層でおおよそ6〜7ps/mm（外層は約5.5ps/mm）です。15cmの配線なら約1nsになります。

### 1.3 図の見方

- タイミング図は1目盛り＝1nsです。図の数値は、説明しやすいように丸めた**図用の代表値**です。
- 制約の値の計算には、1.2節の最大値と最小値を使います。
- 「@マスタ」はマスタのピンでの波形、「@FPGAピン」はFPGAのピンでの波形、「@IOB FF」はFPGA内部のIOBにあるフリップフロップのクロック端子での波形です。
- 図の下の折りたたみに、WaveDromのソースを入れています。

---

## 2. 全体像

### 2.1 信号の経路

```
      Master ASIC                    board                         FPGA (Artix US+)
  +------------------+                                 +------------------------------------------+
  |  SCLK gen  ------+------ B_CLK ------------------->| IBUF -> BUFG --+--> (SCLK domain FFs)     |
  |                  |                                 |                |                         |
  |  CS#       ------+------ B_CS  ------------------->| IBUF ------> OR (arst) --> FF CLR/PRE     |
  |                  |                                 |                |                         |
  |  IO0 out (fall) -+------ B_DAT ------------------->| IBUF ------> cmd_sr / mode FFs           |
  |                  |                                 |                |                         |
  |  IO3..0 in  <----+------ B_DAT <-------------------| OBUFT <-- IOB FF (fall: io_o,io_oe) <-+   |
  |  (sample rise)   |                                 |                                            |
  +------------------+                                 |  aclk --> aclk domain --[async FIFO]--> SCLK domain
                                                       +------------------------------------------+
```

ポイントは、**SCLKをマスタが出している**ことです。FPGAから見ると、クロックもデータも外から入ってきます。そのため、出力経路は「マスタ → FPGA → マスタ」の往復になります。

### 2.2 タイミング経路の一覧

| 番号 | 経路 | 送り側のクロック（エッジ） | 受け側のクロック（エッジ） | 制約 | 章 |
|---|---|---|---|---|---|
| P1 | IO0ピン → cmd_sr、mode | qspi_sclk（立ち下がり、外部） | qspi_sclk（立ち上がり） | `set_input_delay -clock_fall` | 5 |
| P2 | io_o、io_oe → IO3〜0ピン | qspi_sclk（**立ち下がり**） | qspi_sclk（立ち上がり、外部） | `set_output_delay` | 6 |
| P3 | SCLKドメイン内部 | qspi_sclk | qspi_sclk | `create_clock`だけで自動的に検査 | 4 |
| P4 | aclkドメイン内部 | aclk | aclk | `create_clock`だけで自動的に検査 | 4 |
| P5 | aclk ⇔ qspi_sclk（グレイポインタ、LUTRAM） | 一方 | もう一方 | `set_max_delay -datapath_only` | 7 |
| P6 | aresetn → 非同期リセット端子 | － | － | `set_false_path` | 8 |
| P7 | qspi_cs_n → 非同期リセット端子 | － | － | `set_false_path`（またはオプションB） | 8 |

### 2.3 Vivadoが使う送り側と受け側のエッジ

Vivadoは、送り側のクロックエッジ（launch）と、それを受け取るエッジ（capture）の時間差を「要求時間」として検査します。

| 経路 | 送り側のエッジ | セットアップで受けるエッジ | セットアップの要求時間 | ホールドで受けるエッジ | ホールドの要求時間 |
|---|---|---|---|---|---|
| P1 入力 | 立ち下がり（t=10） | 次の立ち上がり（t=20） | **10ns（半周期）** | 前の立ち上がり（t=0） | −10ns |
| P2 出力 | 立ち下がり（t=10） | 次の立ち上がり（t=20） | **10ns（半周期）** | 前の立ち上がり（t=0） | −10ns |
| P2' 内部（io_o_p → io_o） | 立ち上がり（t=0） | 立ち下がり（t=10） | 10ns（半周期） | 前の立ち下がり（t=−10） | −10ns |
| P3 内部 | 立ち上がり | 次の立ち上がり | 20ns | 同じ立ち上がり | 0ns |
| P5 CDC | － | － | データ経路の遅延 ≤ 10ns | 検査しない | － |

---

## 3. セットアップとホールドの基本

![セットアップとホールドの基本](wave/tc0.svg)

<details><summary>WaveDromソース（wave/tc0.json）</summary>

```wavedrom
{"signal": [{"name": "CLK (送り側FF)", "wave": "l.h....l....h....l....", "node": "..A..................."}, {"name": "Q (送り側FF)", "wave": "=..=.........=........", "data": ["D0", "D1", "D2"], "node": "...B.................."}, {"name": "D (受け側FF)", "wave": "=......=.........=....", "data": ["D0", "D1", "D2"], "node": ".......C.............."}, {"name": "CLK (受け側FF)", "wave": "l.h....l....h....l...."}, {"name": "タイミング余裕", "node": ".......P...QRS...T...."}], "edge": ["A-|>B Tco", "B-|>C 配線+論理", "P<->Q セットアップslack", "Q<->R Tsu", "R<->S Th", "S<->T ホールドslack"], "head": {"text": "セットアップ／ホールドの基本（同じクロックで動くFF間、1目盛り=1ns）", "tick": 0}, "config": {"hscale": 1.4}}
```

</details>

フリップフロップ（FF）がデータを正しく取り込むには、クロックエッジの**前**と**後**の一定時間、データが変化しない必要があります。

| 用語 | 意味 | 違反したとき |
|---|---|---|
| セットアップ時間（Tsu） | エッジの**前に**データが安定していなければならない時間 | 間に合わずに、前の値を取り込む（またはメタステーブルになる） |
| ホールド時間（Th） | エッジの**後も**データを保持しなければならない時間 | 次の値が早く来すぎて、次の値を取り込む |
| slack（余裕） | 要求に対して余っている時間。正なら合格 | 負なら違反 |

式で書くと、次のとおりです。

```
セットアップslack = (受け側エッジ − Tsu) − データの到着時刻(最大)     ... 遅い方で検査
ホールドslack     = データの到着時刻(最小) − (受け側エッジ + Th)      ... 速い方で検査
```

**大事なポイント**
- セットアップは、データが**最も遅く**届く場合（遅い条件：高温・低電圧）で検査します。ホールドは、**最も速く**届く場合（速い条件）で検査します。そのため、外部の遅延にはmax（最大）とmin（最小）の2つの値を与えます。
- セットアップの違反は、クロックを遅くすれば直ります。ホールドの違反は、**クロック周波数と関係がない**ので、遅くしても直りません。

---

## 4. クロックの定義（create_clock）

```tcl
create_clock -name qspi_sclk -period $T_SCLK [get_ports qspi_sclk]
create_clock -name aclk      -period 10.000 [get_ports aclk]
```

### 4.1 qspi_sclk

| 項目 | 内容 |
|---|---|
| 定義する場所 | FPGAの入力ピン`qspi_sclk`。**FPGAピンでのエッジが時刻の基準**になる（5章と6章の式はすべてこの基準で考える） |
| 周期 | 20ns（50MHz）。仕様上の最大周波数で定義する。実際にはもっと遅く動かしてもよい |
| デューティ比 | 指定しなければ50%（立ち上がりがt=0、立ち下がりがt=10） |
| ピン | **GC（クロック入力対応）ピン**に配置する。それ以外のピンだと、BUFGまでの配線が長くなり、挿入遅延が大きく、ばらつく |
| MMCM/PLL | 使えない。SCLKはCS#がLowの間しか動かず、Mode 3ではアイドル時にHighなので、ロックできない |

**挿入遅延（クロック・インサーション遅延）**
SCLKピンからIBUF、BUFG、クロック配線を通ってFFのクロック端子に届くまでの遅延です。UltraScale+では数ns程度あります。Vivadoはこれを自動で計算します。

- 入力経路（P1）では、受け側のクロックが遅れて届くことになるので、セットアップには**有利**、ホールドには**不利**に働きます。
- 出力経路（P2）では、データが出るのが遅れるので、セットアップには**不利**に働きます。

**デューティ比について**
入力経路（P1）も出力経路（P2）も「立ち下がりから立ち上がりまで」、つまりSCLKの**Low期間**で検査されます（High期間はデータの受け渡しに使いません）。マスタのSCLKのデューティ比が50%からずれる場合（例：Low期間が最短で9ns）は、波形を明示して悪い側で検査してください。

```tcl
## 例：High 11ns / Low 9ns（立ち上がり0、立ち下がり11）
create_clock -name qspi_sclk -period 20.000 -waveform {0.000 11.000} [get_ports qspi_sclk]
```

**ジッタについて**
マスタのSCLKにジッタがある場合は、`set_input_jitter qspi_sclk <ns>`を追加すると、その分だけ余裕が差し引かれます。

### 4.2 aclk

100MHzのシステムクロックです。MMCMで作ったクロックを使う場合は、この行を削除してください。MMCMの出力には、Vivadoが生成クロックを自動で定義します。その場合、7章のCDC制約の`get_clocks aclk`は、生成クロックの名前に置き換えます（名前は`report_clocks`で確認できます）。

---

## 5. 入力制約：IO0（コマンド）

```tcl
set_input_delay -clock qspi_sclk -clock_fall -max [expr {$M_TCO_MAX + $B_DAT_MAX - $B_CLK_MIN}] [get_ports {qspi_io[0]}]
set_input_delay -clock qspi_sclk -clock_fall -min [expr {$M_TCO_MIN + $B_DAT_MIN - $B_CLK_MAX}] [get_ports {qspi_io[0]}]
```

### 5.1 set_input_delayの意味

`set_input_delay`は、「基準クロックのエッジ（**FPGAピンでの**エッジ）から、データが**FPGAピン**に届くまでの時間」を指定する制約です。FPGAの外側にある遅延を、まとめて1つの数値で教えるものだと考えてください。

- `-clock_fall`：基準のエッジを**立ち下がり**にする指定です。マスタはSCLKの立ち下がりでIO0を変えるからです。
- 受け側はFPGA内部の立ち上がりで動くFF（`cmd_sr`、`mode`）です。Vivadoは自動的に「立ち下がり → 次の立ち上がり」（半周期）で検査します。

### 5.2 タイミング図

![入力IO0のタイミング](wave/tc1.svg)

<details><summary>WaveDromソース（wave/tc1.json）</summary>

```wavedrom
{"signal": [{"name": "SCLK @マスタ", "wave": "lh.........l.........h...", "node": "...........A............."}, {"name": "SCLK @FPGAピン", "wave": "l.h.........l.........h..", "node": "............B............"}, {}, {"name": "IO0 @マスタ", "wave": "=...............=........", "data": ["c7", "c6"], "node": "................C........"}, {"name": "IO0 @FPGAピン", "wave": "=................=.......", "data": ["c7", "c6"], "node": ".................D......."}, {"name": "セットアップ側", "node": "............K....L....M.."}, {"name": "ホールド側", "node": "..N..............O......."}], "edge": ["A-|>C Tco(マスタ) 5", "C-|>D 基板 1", "K<->L input_delay 5", "L<->M ピンでの余裕 5", "N<->O ピンでの余裕 15"], "head": {"text": "入力IO0：マスタは立ち下がりで出力し、FPGAは次の立ち上がりで取り込む（最大遅延の場合）", "tick": -1}, "foot": {"text": "図用の値：Tco=5ns、基板（クロック・データ）=各1ns  →  input_delay = Tco + 基板(データ) − 基板(クロック) = 5ns"}, "config": {"hscale": 1.2}}
```

</details>

### 5.3 式の導出

時刻の基準は、**FPGAピンでのSCLK立ち下がり**です。

1. マスタのピンでの立ち下がりは、FPGAピンより`B_CLK`だけ**早い**（クロックが基板を伝わる時間の分）。
2. IO0は、マスタのピンで、その立ち下がりから`M_TCO`後に変わる。
3. その変化は、`B_DAT`後にFPGAピンに届く。

したがって、FPGAピンの立ち下がりから見たデータの到着時刻は、次のようになります。

```
input_delay = M_TCO + B_DAT − B_CLK
```

最大値と最小値は、それぞれ悪い側の組み合わせを取ります。

| 種類 | 式 | 仮の値での計算 | 何の検査に使うか |
|---|---|---|---|
| `-max` | `M_TCO_MAX + B_DAT_MAX − B_CLK_MIN` | 5.0 + 1.0 − 0.5 = **5.5ns** | セットアップ（データが遅い場合） |
| `-min` | `M_TCO_MIN + B_DAT_MIN − B_CLK_MAX` | 1.0 + 0.5 − 1.0 = **0.5ns** | ホールド（データが速い場合） |

> **よくある間違い**：`B_CLK`を引き忘れること（この設計の初版のXDCにもこの誤りがありました）。クロックがマスタ側から来る構成では、クロックの配線遅延の分だけ、FPGAから見た外部の遅延は**短く**なります。

### 5.4 Vivadoでの検査（概算）

| 検査 | Vivadoの計算 | 概算 |
|---|---|---|
| セットアップ | 要求時間10ns（立ち下がり → 立ち上がり）− input_delay(max) 5.5 − FPGA内部のデータ経路（IBUF＋配線＋デコード論理）＋ クロック挿入遅延 − FFのTsu | 10 − 5.5 − 約2 ＋ 約3 − 約0.1 ≈ **＋5ns** |
| ホールド | input_delay(min) 0.5 ＋ 内部のデータ経路(min) −（要求時間 −10 ＋ クロック挿入遅延(max) ＋ FFのTh） | 0.5 ＋ 約1 − (−10 ＋ 約3.5) ≈ **＋8ns** |

- **セットアップ**：半周期しか使えないので、こちらの方が厳しくなります。ただ、挿入遅延が有利に働くので、50MHzなら十分に余裕があります。
- **ホールド**：マスタは立ち下がりで変え、FPGAは立ち上がりで取り込むので、半周期分の大きな余裕があります。
- **入力レジスタをIOBに入れない理由**：`mode`は`{cmd_sr, io0_i}`をデコードした結果を取り込むので、入力ピンから`mode`レジスタまでの間に論理が入ります。そのため、入力レジスタはIOBに入れていません。半周期の中で十分に間に合います。

---

## 6. 出力制約：IO3〜0（応答データと出力イネーブル）

```tcl
set_output_delay -clock qspi_sclk -max [expr {$M_TSU + $B_DAT_MAX + $B_CLK_MAX}] [get_ports {qspi_io[*]}]
set_output_delay -clock qspi_sclk -min [expr {$B_DAT_MIN + $B_CLK_MIN - $M_TH}]  [get_ports {qspi_io[*]}]
```

### 6.1 set_output_delayの意味

`set_output_delay`は、「FPGAピンを出たデータが、外部のFFに取り込まれるまでに必要な時間」を、基準クロックのエッジ（**FPGAピンでの**エッジ）を基準に指定する制約です。

- **`-max`**：受け側エッジの何ns**前まで**に、データがピンを出ていなければならないか（セットアップ側）
- **`-min`**：受け側エッジ（ホールド）の何ns**後まで**、ピンの値を保持しなければならないか。符号は「保持が必要な時間」の逆で、負の値になることもある

この設計は**センターアライン**です。マスタもスレーブも、SCLKの立ち下がりでデータを出し、立ち上がりで取り込みます。スレーブのパッドのレジスタ（`io_o`、`io_oe`）は立ち下がりで動き、マスタは次の立ち上がりで取り込みます。

- **`-clock_fall`は付けない**：`-clock_fall`は「外部の受け側が立ち下がりで取り込む」場合に付けるものです。この設計では受け側（マスタ）は立ち上がりで取り込むので、付けません。
- **Vivadoが自動で半周期を検査する**：送り側のFFが立ち下がりで動くことはRTLから分かるので、Vivadoは自動的に「立ち下がり → 次の立ち上がり」の**半周期（10ns）**でセットアップを検査します。マルチサイクル制約なども不要です。

### 6.2 タイミング図

![出力（センターアライン）のタイミング](wave/tc2.svg)

<details><summary>WaveDromソース（wave/tc2.json）</summary>

```wavedrom
{"signal": [{"name": "SCLK @マスタ", "wave": "lh.........l.........h.........l.........h", "node": "...........A.........H...................."}, {"name": "SCLK @FPGAピン", "wave": "l.h.........l.........h.........l.........", "node": "............B............................."}, {"name": "SCLK @IOB FF", "wave": "l....h.........l.........h.........l......", "node": "...............C.........................."}, {}, {"name": "IO @FPGAピン", "wave": "=.................=...................=...", "data": ["N−1", "N", "N+1"], "node": "..................D......................."}, {"name": "IO @マスタ", "wave": "=..................=...................=..", "data": ["N−1", "N", "N+1"], "node": "...................E......................"}, {"name": "余裕=0", "node": "...................K.M...................."}, {"name": "ホールド側", "node": ".....................PQ................O.."}], "edge": ["A-|>B 基板 1", "B-|>C 挿入遅延 3", "C-|>D FF+OBUF 3", "D-|>E 基板 1", "K<->M Tsu", "P<->Q Th", "Q<->O ホールド余裕 17"], "head": {"text": "出力（センターアライン）：立ち下がりで出力し、マスタは次の立ち上がり（t=20）で取り込む", "tick": -1}, "foot": {"text": "図用の値：基板 各1ns、FPGA内部のクロック挿入遅延 3ns、FF+OBUF 3ns、マスタ Tsu=2ns / Th=1ns → 50MHzでは余裕0（限界）"}, "config": {"hscale": 0.9}}
```

</details>

この図は、出力経路が**往復**になっていることを示しています。マスタのピンでの立ち下がり（t=10）から始まり、次の順に時間が積み上がります。

1. 基板（クロック）：1ns
2. FPGA内部のクロック挿入遅延：3ns
3. FF＋OBUF：3ns
4. 基板（データ）：1ns

データは、マスタのピンにt=18で届きます。マスタはt=20で取り込むので、Tsuの2nsを引くと、**セットアップの余裕はちょうど0**です。図の値（FPGA内部6ns）は推定なので、実際の余裕はVivadoの結果で判断してください。ホールドには、次のデータが届くt=38まで、**約17nsの大きな余裕**があります。

### 6.3 式の導出

時刻の基準は、**FPGAピンでのSCLK立ち上がりN**（t=0）です。FPGAは、その後の立ち下がり（t = `T_SCLK/2`）でデータを出し始めます。

マスタが取り込むエッジは、マスタのピンでの立ち上がりN+1です。マスタのピンのエッジは、FPGAピンのエッジより`B_CLK`だけ早く来ます。つまり、FPGAピンの時刻で言うと、マスタはt = `T_SCLK − B_CLK`の時点で取り込みます。

**セットアップ**：データ（FPGAピンを時刻`t_out`に出る）が、マスタに間に合うための条件は次のとおりです。

```
t_out + B_DAT + M_TSU ≤ T_SCLK − B_CLK
⇔ t_out ≤ T_SCLK − (M_TSU + B_DAT + B_CLK)
```

Vivadoの定義は`t_out ≤ T_SCLK − output_delay_max`なので、次のようになります。

```
output_delay_max = M_TSU + B_DAT_MAX + B_CLK_MAX
```

**ホールド**：マスタが立ち上がりN（FPGAピンの時刻で`−B_CLK`）で取り込む前のデータを、次のデータが壊さないための条件は次のとおりです。

```
t_out + B_DAT ≥ −B_CLK + M_TH
⇔ t_out ≥ M_TH − B_DAT − B_CLK
```

Vivadoの定義は`t_out ≥ 0 − output_delay_min`なので、次のようになります。

```
output_delay_min = B_DAT_MIN + B_CLK_MIN − M_TH
```

| 種類 | 式 | 仮の値での計算 | 何の検査に使うか |
|---|---|---|---|
| `-max` | `M_TSU + B_DAT_MAX + B_CLK_MAX` | 2.0 + 1.0 + 1.0 = **4.0ns** | セットアップ |
| `-min` | `B_DAT_MIN + B_CLK_MIN − M_TH` | 0.5 + 0.5 − 1.0 = **0.0ns** | ホールド |

**式は変わらず、要求時間だけが変わる**：これらの式は、マスタが立ち上がりで取り込むことだけから決まります。そのため、変更前のエッジアライン（立ち上がりで出力）と同じ式です。変わるのは、送り側のエッジが立ち下がりになることで、Vivadoの要求時間が自動的に半周期になる点です。

- セットアップ：`t_out`は立ち下がり（t=10）から測った遅延になるので、使える時間が10ns減ります。
- ホールド：送り側の立ち下がり（t=10）から、ホールドで受けるエッジ（t=0）までが−10nsになるので、ホールドは非常に楽になります。

> **入力とは符号が逆になる点に注意**：入力では`B_CLK`を引きましたが、出力では`B_CLK`を**足します**。クロックがFPGAに届くのが遅れるほど、FPGAがデータを出すのも遅れ、往復の時間が延びるからです。

### 6.4 往復の不等式（ASIC担当者との調整に使う形）

制約を外して、往復を1本の不等式にまとめると、次のとおりです。

```
セットアップ:  B_CLK_MAX + T_FPGA_CO_MAX + B_DAT_MAX + M_TSU ≤ T_SCLK / 2   （SCLKのLow期間）
ホールド:      B_CLK_MIN + T_FPGA_CO_MIN + B_DAT_MIN + T_SCLK / 2 ≥ M_TH
```

`T_FPGA_CO`は、FPGAのSCLKピンの**立ち下がり**からIOピンまでの遅延（clock-to-out）です。Vivadoの`report_datasheet`で確認できます（11章）。

| 例（仮の値） | セットアップ側 | ホールド側 |
|---|---|---|
| FPGA内部が7ns（遅い条件の推定）の場合 | 1.0 + 7.0 + 1.0 + 2.0 = 11.0 > 10 → **1ns不足** | 十分な余裕 |
| FPGA内部が5ns（良い場合）の場合 | 1.0 + 5.0 + 1.0 + 2.0 = 9.0 ≤ 10 → 余裕1ns | 十分な余裕 |

**50MHzは成立するかどうかの境界にあります。** 往復の合計`R`（= 基板 ＋ FPGA内部 ＋ 基板 ＋ Tsu）が決まれば、使えるSCLKの上限は次の式で求まります。

```
SCLKの上限 = 1 / (2 × R)        （デューティ比50%の場合）
```

| 往復の合計 R | SCLKの上限 |
|---|---|
| 9ns | 約55MHz |
| 10ns | 50MHz |
| 11ns | 約45MHz |
| 12.5ns | 40MHz |

### 6.5 SCLK周波数と余裕

![出力の余裕とSCLK周波数](wave/tc3.svg)

<details><summary>WaveDromソース（wave/tc3.json）</summary>

```wavedrom
{"signal": [{"name": "SCLK @マスタ 50MHz", "wave": "lh.........l.........h.........l."}, {"name": "IO @マスタ 50MHz", "wave": "=..................=.............", "data": ["N−1", "N"], "node": "...................A............."}, {"name": "余裕 50MHz = 0", "node": "...................K.L..........."}, {}, {"name": "SCLK @マスタ 33MHz", "wave": "lh..............l..............h."}, {"name": "IO @マスタ 33MHz", "wave": "=.......................=........", "data": ["N−1", "N"], "node": "........................B........"}, {"name": "余裕 33MHz", "node": "........................P....Q.R."}], "edge": ["K<->L Tsu", "P<->Q 余裕 5", "Q<->R Tsu"], "head": {"text": "出力の余裕とSCLK周波数（センターアライン、立ち下がりから往復8ns後にマスタへ到着）", "tick": -1}, "foot": {"text": "往復8ns（基板1+挿入3+FF/OBUF3+基板1）、Tsu=2nsの場合。余裕 = 半周期 − 往復 − Tsu"}, "config": {"hscale": 1.3}}
```

</details>

センターアラインでは、出力のデータはSCLKのLow期間（半周期）の中で往復を終える必要があります。図の値（往復8ns、Tsu 2ns）では、50MHzで余裕0、33MHzで余裕5nsです。

50MHzで成立しない場合の対策は、次のとおりです。

| 対策 | 効果 | 備考 |
|---|---|---|
| SCLKを下げる | 半周期が延びる | 最も確実。上の表で上限を見積もる |
| マスタ側でサンプルを遅らせる | 使える時間が延びる | ASIC側の対応が必要。サンプル遅延の機能がある場合 |
| SCLKのデューティ比を、Low期間が長くなるように変える | Low期間が延びる | 入力経路（IO0）もLow期間を使うので、両方にとって有利 |
| IOB格納、GCピン、`SLEW FAST` | `T_FPGA_CO`を小さく安定させる | 9章。前提として必須 |
| 基板の配線を短くする | `B_CLK`と`B_DAT`が減る | 1ns ≒ 15cm |

> 変更前のエッジアライン（立ち上がりで出力し、マスタは次の立ち上がりで取り込む）では1周期の20nsが使えたので、同じ条件で約10nsの余裕がありました。センターアラインに変えたことで、この経路が設計全体で最も厳しい経路になっています。

### 6.6 出力イネーブル（OE）の経路

- `set_output_delay`は、データ（`io_o` → OBUFTのI）だけでなく、**出力イネーブル（`io_oe` → OBUFTのT）の経路にも適用されます**。どちらも立ち下がりのレジスタなので、駆動を始めるタイミング（Hi-Z → 駆動）も、同じ半周期の要求で検査されます。
- 駆動をやめるタイミング（駆動 → Hi-Z）は、Vivadoでは検査されません。プロトコル側で次のように余裕を確保しています。
  - **スレーブの解放**：CS#の立ち上がりで、非同期に即座にHi-Zに戻します。マスタが次にIOを駆動するのは、80ns以上後の次のトランザクションです。
  - **マスタの解放とスレーブの駆動開始**：マスタは、立ち上がり#8の直後の立ち下がりでIO0を解放します。スレーブが駆動を始めるのは、立ち上がり#18の直後の立ち下がりで、10周期の間隔があります。
- **FPGA内部の半周期の経路**：立ち上がりの段（`io_o_p`、`io_oe_p`）から立ち下がりの段（`io_o`、`io_oe`）への経路も、半周期で検査されます。FF間の短い経路なので、通常は問題になりません。

### 6.7 使わないIOについて

`qspi_io[3:1]`の入力は、回路で使っていません（入力として使うのは`qspi_io[0]`だけです）。そのため入力遅延は指定していません。`check_timing`で「入力遅延がない」と表示されても、経路が存在しないので問題ありません。気になる場合は、入力遅延の対象を`qspi_io[*]`にしても構いません。

---

## 7. クロックドメインをまたぐ経路（CDC）

```tcl
set_max_delay -datapath_only -from [get_clocks aclk]      -to [get_clocks qspi_sclk] 10.000
set_max_delay -datapath_only -from [get_clocks qspi_sclk] -to [get_clocks aclk]      10.000
```

### 7.1 またぐ経路

```
 aclk domain                                     qspi_sclk domain
 -----------                                     ----------------
 wgray[AW:0] (reg) ---------- (P5a) ----------> rq1_wgray -> rq2_wgray -> rempty
                                                   ^ ASYNC_REG  ^ ASYNC_REG
 mem[] (LUTRAM, written by aclk) -- (P5b) -----> rdata (async read) -> sreg / io_o
                                                   (address = rbin, sclk domain)
 wq2_rgray <- wq1_rgray <------ (P5c) ---------- rgray[AW:0] (reg)
   ^ ASYNC_REG ^ ASYNC_REG
```

| 経路 | 内容 | 安全に受け渡せる理由 |
|---|---|---|
| P5a、P5c | グレイコードのポインタ → 2段FFの同期化回路 | グレイコードは1回の更新で1ビットしか変わらないので、取り込み時にメタステーブルになっても、値は「古い値」か「新しい値」のどちらかになる |
| P5b | aclkで書いたLUTRAM → sclk側で非同期に読む | ワードを書き込んでから、そのワードを指すポインタがsclk側に見えるまで、SCLKの立ち上がりが2回以上かかる。データはそれより前に安定している |

### 7.2 なぜset_max_delay -datapath_onlyなのか

**制約しないとどうなるか**：aclkとqspi_sclkは、Vivadoから見ると関係が不明な2つのクロックです。何も制約しないと、Vivadoは両者の最悪の位相関係を探して、非現実的に厳しい要求（例：0.1ns）で検査しようとします。その結果、大量の違反が出るか、配置配線が無駄な努力をすることになります。

**set_false_pathやset_clock_groupsにしない理由**：これらで経路を切ると、遅延が**まったく制約されなくなります**。その場合、例えばグレイポインタの各ビットの配線が、極端に長く、ばらばらになることも許されてしまいます。

- **グレイポインタ**：ビット間の遅延差がSCLK 1周期を超えると、「1ビットしか変わらない」という前提が受け側で崩れます。複数のビットが変化途中の値を取り込み、ありえないポインタ値になります。
- **LUTRAM**：データの経路が極端に長いと、ポインタが見えた時点でまだデータが届いていない、という逆転が起きます。

**-datapath_onlyの意味**：クロックのスキュー（2つのクロック間の到着時刻差）を計算に入れず、**データ経路そのものの遅延**（送り側のFFの出力から、受け側のFFの入力まで）だけを、指定した値以下に制限します。関係のない2つのクロックの間ではスキューに意味がないので、これが正しい扱い方です。ホールドの検査は行われません。

> **優先順位に注意**：Vivadoでは、`set_clock_groups`と`set_false_path`は`set_max_delay`より優先されます。「念のため」にクロックグループの指定を追加すると、この制約が**黙って無効になります**。`report_exceptions -ignored`で、無効になった制約がないか確認できます。

### 7.3 値（10ns）の決め方

| 観点 | 条件 | 10nsで満たせるか |
|---|---|---|
| グレイポインタのビット間の差 | 受け側の周期（SCLK 20ns）より十分小さいこと | 10 < 20 なので満たせる |
| LUTRAMのデータ経路 | ポインタが見えるまでの最短時間（SCLK立ち上がり2回 ≥ 20ns）より小さいこと | 10 < 20 なので満たせる |
| 一般的な目安 | 2つのクロックのうち短い方の周期（aclk 10ns）以下 | 等しい |

実際の配線遅延は1〜3ns程度なので、10nsは配置配線にとって楽な制約です。SCLKの周波数を上げる場合も、この値は「SCLKの1周期以下」にしておけば大丈夫です。

> Vivadoのバージョンによっては、グレイポインタのビット間の差を直接制限する`set_bus_skew`も使えます（例：`set_bus_skew -from [get_cells -hier *wgray_reg*] -to [get_cells -hier *rq1_wgray_reg*] 10.0`）。`set_max_delay`と併用できます。

### 7.4 ASYNC_REG属性（RTL側）

同期化回路のFF（`rq1/rq2_wgray`、`wq1/wq2_rgray`、`rst_sync`）には、RTLで`(* ASYNC_REG = "TRUE" *)`を付けています。この属性を付けると、Vivadoは次のように扱います。

- 2段のFFを近くに配置して、MTBF（メタステーブルが原因で故障するまでの平均時間）を延ばす
- 最適化で、FFを統合したりシフトレジスタ（SRL）に置き換えたりしない
- `report_cdc`で、同期化回路として正しく認識する

---

## 8. 非同期リセット

```tcl
set_false_path -from [get_ports aresetn]
set_false_path -from [get_ports qspi_cs_n]
```

### 8.1 aresetn

| 対象 | 構成 | 扱い |
|---|---|---|
| aclkドメイン（crc、FIFOの書き込み側） | aresetn → `rst_sync`（2段FF） → 各FFの非同期クリア | `rst_sync`の出力から各FFまでの経路は、aclk内部の経路として**普通に検査されます**（リカバリとリムーバル）。外部ピンからの経路は、同期化回路の入力なので切る |
| SCLKドメイン（FIFOの読み出し側、qspi_slave_core） | aresetn → 各FFの非同期クリア（同期化なし） | SCLKはCS#がHighの間止まっています。**その間にリセットを解除する**という運用上の条件で安全を確保します。比べるクロックエッジがないので、検査する意味がない |

**リカバリとリムーバル**：非同期リセットを**解除**するタイミングについての制約で、セットアップとホールドの非同期リセット版です。

- **リカバリ**：クロックエッジの何ns**前**までに解除を終えていなければならないか（セットアップに相当）
- **リムーバル**：クロックエッジの何ns**後**まで解除を待たなければならないか（ホールドに相当）

リセットを**かける**側（アサート）は非同期でいつ起きてもよいので、検査の対象外です。

### 8.2 qspi_cs_n

CS#は、`arst = qspi_cs_n | ~aresetn`としてSCLKドメインの非同期リセットに使っています。CS#の立ち上がり（リセットをかける）はいつ起きてもよいのですが、**CS#の立ち下がり（リセットの解除）と、最初のSCLK立ち上がりの間隔**が問題になります。

![CS#解除のリカバリ](wave/tc4.svg)

<details><summary>WaveDromソース（wave/tc4.json）</summary>

```wavedrom
{"signal": [{"name": "マスタ仕様", "node": "..K.........L......."}, {"name": "CS# @マスタ", "wave": "h.l.................", "node": "..A................."}, {"name": "SCLK @マスタ", "wave": "l...........h......."}, {}, {"name": "arst @FF（解除）", "wave": "h.....l.............", "node": "......B............."}, {"name": "SCLK @FF", "wave": "l...............h..."}, {"name": "FFでの余裕", "node": "......P........QR..."}], "edge": ["K<->L tCSS 10", "A-|>B 経路 4", "P<->Q リカバリ余裕 9", "Q<->R Trec"], "head": {"text": "CS#の解除（非同期リセットの解除）と最初の立ち上がりの関係（Mode 0）", "tick": -2}, "foot": {"text": "図用の値：tCSS=10ns、arstの経路 計4ns、SCLKの基板+挿入遅延 計4ns、Trec≈1ns"}, "config": {"hscale": 1.4}}
```

</details>

**手で確認する式**

CS#の立ち下がり（マスタのピンでt=0）から、各FFのクロック端子までの関係を考えます。

```
解除がFFに届く時刻     = B_CS + T_ARST                 （T_ARST：IBUF＋OR＋リセット配線）
最初のエッジが届く時刻 = M_TCSS + B_CLK + T_INS        （T_INS：クロック挿入遅延）

条件：B_CS + T_ARST + T_REC ≤ M_TCSS + B_CLK + T_INS
⇔    M_TCSS ≥ T_ARST + T_REC − T_INS + (B_CS − B_CLK)
```

図の値（`B_CS`=`B_CLK`=1、`T_ARST`=3、`T_INS`=3、`T_REC`=1）では、右辺は3 ＋ 1 − 3 ＋ 0 ＝ 1nsです。tCSSは10nsなので、9nsの余裕があります（図の「リカバリ余裕 9」に対応）。マスタのtCSSは通常、半周期以上あります。そのため、`T_ARST`（リセット配線は約150個のFFに分配されるので、数ns）が極端に大きくならない限り、満たせます。

- `T_ARST`と`T_INS`は、配置配線後のVivadoで確認します。例えば`report_timing -from [get_ports qspi_cs_n] -to [get_pins -hier */CLR]`で見られますが、false pathを指定していると表示されないので、下のオプションBを使うのが確実です。
- Mode 3では、CS#の立ち下がり時にSCLKはHighです。続く立ち下がりは回路で使わないので、条件は同じです。

**オプションB：Vivadoにリカバリを検査させる**

false pathの代わりに次の2行を使うと、Vivadoが上の式を自動で検査します（XDCにコメントアウトして入れてあります）。

```tcl
set_input_delay -clock qspi_sclk -max [expr {$T_SCLK - $M_TCSS + $B_CS_MAX - $B_CLK_MIN}] [get_ports qspi_cs_n]
set_false_path  -hold -from [get_ports qspi_cs_n]
```

- **考え方**：CS#を「最初のエッジの1周期前にある、仮想的な立ち上がりエッジで変化した信号」とみなします。仮想エッジから見ると、CS#は`T_SCLK − M_TCSS`後に変化し、FPGAピンには`B_CS − B_CLK`の補正を加えた時刻に届きます。Vivadoはこれを、次の立ち上がり（本当の最初のエッジ）に対するリカバリとして検査します。
- **2行目（リムーバルを切る）理由**：CS#は、前のトランザクションの最後のエッジから80ns以上たってから解除されます。リムーバルの違反は起こりえないうえ、仮想エッジのモデルではtCSSが長い場合に誤った違反が出るので、ホールド側だけを切っています。
- **例外**：tCSSが1周期（20ns）を超える場合、仮想エッジのモデルでは解除が早く見えるだけです（安全側）。

---

## 9. IOBへのレジスタ格納

```tcl
set_property IOB TRUE [get_cells -hier -filter {NAME =~ *u_tx/io_o_reg*}]
set_property IOB TRUE [get_cells -hier -filter {NAME =~ *u_tx/io_oe_reg*}]
```

### 9.1 目的

出力レジスタ（`io_o`）と出力イネーブルのレジスタ（`io_oe`）を、IOピンのすぐ隣にあるIOBのFFに格納します。どちらも**立ち下がり**で動くFFです。立ち下がりのFFは、IOB内のクロック反転を使って格納される想定です（ファブリックのFFでは`FDCE`のクロック反転として推論されます）。立ち上がりの段（`io_o_p`、`io_oe_p`）はファブリックに残ります。センターアラインでは出力経路に余裕がないので、IOBへの格納は**必須**です。

| 格納した場合 | 格納しない場合 |
|---|---|
| FFからOBUFまでの配線が最短で固定される。clock-to-outが毎回同じになり、ピン間のばらつきも小さい | ファブリック内のFFからピンまでの配線遅延が加わり、配置配線のたびに変わる |
| 6.4節の`T_FPGA_CO`が、小さく安定する | セットアップとホールドの両方の余裕が、ビルドごとに変動する |

### 9.2 出力イネーブルの極性に関する注意

- **極性の違い**：RTLの`io_oe`は「1で駆動」です。一方、OBUFTのT端子は「1でHi-Z」なので、両者の間にインバータが入ります。
- **格納されない場合がある**：このインバータをIOBに吸収できないと、`io_oe`レジスタがIOBに入らず、出力イネーブルの経路だけ遅延が大きくなります。
- **確認方法**：配置配線後に`report_property [get_cells -hier *io_oe_reg*] IOB`、または`report_io`で確認してください。
- **入らなかった場合の対策**：RTLで「Lowで駆動」のレジスタ（`io_t` = ~oe、リセット値は1 = Hi-Z）を持つように変えると、確実に格納できます。

### 9.3 IOの電気的な設定（XDCには未記載）

IOSTANDARD、SLEW、DRIVEも`T_FPGA_CO`に影響します。50MHzでも、往復の余裕を確保するには`SLEW FAST`が望ましいです。より正確に解析したい場合は、`set_load`で外部の負荷容量（例：5pF）を指定してください。

---

## 10. XDCの全文

```tcl
## =============================================================================
## qspi_rsp example constraints (Artix UltraScale+, Vivado)
##   Detailed explanation : docs/timing_constraints.md
##   Replace every value marked TBD with the master ASIC / board numbers.
##   Pin LOC / IOSTANDARD / SLEW / DRIVE are not included.
## =============================================================================

## ---- external parameters [ns] (TBD) -----------------------------------------
## master ASIC (QSPI master, drives SCLK)
set T_SCLK        20.000   ;# SCLK period (50 MHz max)
set M_TCO_MAX      5.000   ;# master clock-to-out max (IO0, from SCLK falling) TBD
set M_TCO_MIN      1.000   ;# master clock-to-out min                          TBD
set M_TSU          2.000   ;# master input setup  (to SCLK rising)             TBD
set M_TH           1.000   ;# master input hold   (from SCLK rising)           TBD
## board (trace delays)
set B_CLK_MAX      1.000   ;# SCLK  master -> FPGA, max                        TBD
set B_CLK_MIN      0.500   ;# SCLK  master -> FPGA, min                        TBD
set B_DAT_MAX      1.000   ;# IOx   one way, max                               TBD
set B_DAT_MIN      0.500   ;# IOx   one way, min                               TBD
## used only by the optional CS# recovery check (option B below)
set M_TCSS        10.000   ;# master CS# falling -> first SCLK rising, min     TBD
set B_CS_MAX       1.000   ;# CS#   master -> FPGA, max                        TBD

## ---- clocks ----------------------------------------------------------------
## qspi_sclk : from the master, gated (runs only while CS# low) -> no MMCM/PLL.
##             Must be placed on a clock-capable (GC) pin.
create_clock -name qspi_sclk -period $T_SCLK [get_ports qspi_sclk]
## aclk : if generated by an MMCM, remove this line and use the generated clock
##        name in the CDC section below.
create_clock -name aclk      -period 10.000 [get_ports aclk]

## ---- IO timing : command input (IO0) -----------------------------------------
## Master launches IO0 on SCLK falling edge (at the master pin).
## Reference = SCLK falling edge at the FPGA pin (-clock_fall).
## The SCLK edge reaches the FPGA B_CLK later than the master, so it is subtracted.
##   max = M_TCO_MAX + B_DAT_MAX - B_CLK_MIN
##   min = M_TCO_MIN + B_DAT_MIN - B_CLK_MAX
set_input_delay -clock qspi_sclk -clock_fall -max [expr {$M_TCO_MAX + $B_DAT_MAX - $B_CLK_MIN}] [get_ports {qspi_io[0]}]
set_input_delay -clock qspi_sclk -clock_fall -min [expr {$M_TCO_MIN + $B_DAT_MIN - $B_CLK_MAX}] [get_ports {qspi_io[0]}]

## ---- IO timing : response output (IO3..IO0, data and output-enable) ----------
## Center aligned: the FPGA pad registers (io_o / io_oe) are clocked on the
## SCLK FALLING edge, the master samples on the next RISING edge.
## Vivado sees the falling-edge launch FF and automatically checks
## setup against HALF a period (fall -> next rise) -- no -clock_fall here,
## because the capture edge (at the master) is the rising edge.
## Reference = SCLK rising edge at the FPGA pin. The master's capture edge is
## B_CLK EARLIER than that, so the clock trace delay is added.
## Budget (setup): B_CLK + T_FPGA_CO(fall) + B_DAT + M_TSU <= T_SCLK / 2
##   max = M_TSU + B_DAT_MAX + B_CLK_MAX
##   min = B_DAT_MIN + B_CLK_MIN - M_TH
set_output_delay -clock qspi_sclk -max [expr {$M_TSU + $B_DAT_MAX + $B_CLK_MAX}] [get_ports {qspi_io[*]}]
set_output_delay -clock qspi_sclk -min [expr {$B_DAT_MIN + $B_CLK_MIN - $M_TH}]  [get_ports {qspi_io[*]}]

## ---- CDC (async FIFO) -------------------------------------------------------
## Gray-code pointers (2-FF synchronizers, ASYNC_REG in RTL) and the LUTRAM
## read path. Limit the raw datapath delay; clock skew is meaningless between
## unrelated clocks (-datapath_only).
## Do NOT use set_clock_groups / set_false_path here: they take priority over
## set_max_delay and would leave these paths completely unconstrained.
set_max_delay -datapath_only -from [get_clocks aclk]      -to [get_clocks qspi_sclk] 10.000
set_max_delay -datapath_only -from [get_clocks qspi_sclk] -to [get_clocks aclk]      10.000

## ---- asynchronous resets ----------------------------------------------------
## aresetn   : assert asynchronously; aclk side is released through rst_sync.
##             The SCLK side is released while SCLK is stopped (CS# high), so
##             there is no clock edge to check recovery/removal against.
## qspi_cs_n : asynchronous reset of the SCLK domain (arst = cs_n | ~aresetn).
##             Release (CS# falling) -> first SCLK rising edge is guaranteed by
##             the master's tCSS. Check by hand (docs/timing_constraints.md 8.2).
set_false_path -from [get_ports aresetn]
set_false_path -from [get_ports qspi_cs_n]
## Option B (instead of the false path above): let Vivado check RECOVERY of the
## CS# release against the first SCLK rising edge. CS# is modelled as launched
## by a (virtual) rising edge one period before the first real edge.
## Removal is not meaningful here (CS# is released long after the previous
## edge), so only the hold/removal side is cut.
# set_input_delay -clock qspi_sclk -max [expr {$T_SCLK - $M_TCSS + $B_CS_MAX - $B_CLK_MIN}] [get_ports qspi_cs_n]
# set_false_path  -hold -from [get_ports qspi_cs_n]

## ---- IOB packing ------------------------------------------------------------
## Fix the clock-to-out by packing the falling-edge output / enable registers
## into the IOB (the clock inversion is done inside the IOB).
## The rising-edge stage (io_o_p_reg / io_oe_p_reg) stays in the fabric.
set_property IOB TRUE [get_cells -hier -filter {NAME =~ *u_tx/io_o_reg*}]
set_property IOB TRUE [get_cells -hier -filter {NAME =~ *u_tx/io_oe_reg*}]
```

---

## 11. Vivadoでの確認手順とトラブルシュート

### 11.1 確認コマンド

| 目的 | コマンド | 見るポイント |
|---|---|---|
| 制約の抜けの確認 | `check_timing -verbose` | クロックが届いていないFF（no_clock）、制約のない入出力（unconstrained）がないこと。`qspi_io[3:1]`の入力は無視してよい |
| 全体の結果 | `report_timing_summary` | WNS（最悪のセットアップslack）とWHS（最悪のホールドslack）が0以上であること |
| 入力経路 | `report_timing -from [get_ports {qspi_io[0]}] -delay_type min_max` | 送り側のエッジが立ち下がり、要求時間が10nsになっていること |
| 出力経路 | `report_timing -to [get_ports {qspi_io[*]}] -delay_type min_max -max_paths 8` | 送り側のエッジが**立ち下がり**で、要求時間がセットアップ10ns／ホールド−10nsになっていること。データ（I）とイネーブル（T）の両方の経路が出ていること。**この設計で最も厳しい経路**なので、slackを必ず確認する |
| 外部との調整用 | `report_datasheet -file ds.txt` | 各ピンのセットアップ・ホールド・clock-to-out（SCLKピン基準）。ASIC担当者に渡す数値として使える |
| CDCの確認 | `report_cdc -details` | 同期化回路が「Safe」（ASYNC_REGの2段FF）と認識されていること。想定外のクロックまたぎがないこと |
| 制約が無効になっていないか | `report_exceptions -ignored` | `set_max_delay`がクロックグループなどで上書きされていないこと |
| クロック間の関係 | `report_clock_interaction` | aclk ⇔ qspi_sclkが「Max Delay Datapath Only」と表示されること |
| IOBへの格納 | `report_property [get_cells -hier {*u_tx/io_o_reg* *u_tx/io_oe_reg*}] IOB`、`report_io` | IOB = TRUEで実際に格納されていること |
| 設計規約の確認 | `report_methodology` | クロック・CDC・リセットに関する警告がないこと |

### 11.2 違反したときの対処

| 症状 | 主な原因 | 対処 |
|---|---|---|
| 出力のセットアップ違反 | `T_FPGA_CO`が大きい（IOBに入っていない、GCピンでない、SLEWがSLOW） | IOBへの格納を確認する、GCピンに割り当てる、`SLEW FAST`にする |
| 〃 | 往復の合計が半周期（Low期間）を超えている | SCLKを下げる（6.4節の表で上限を見積もる）、Low期間を長くする、基板の配線を短くする、マスタ側で取り込みを遅らせる（サンプル遅延） |
| 出力のホールド違反 | センターアラインでは半周期の余裕があるので、通常は起きない | 起きた場合は`M_TH`などの値の入力ミスを疑う |
| 入力のセットアップ違反 | Low期間が短い（デューティ比）、`M_TCO`が大きい | 4.1節のように`-waveform`で実際の値を指定して評価する。入力経路のデコード論理を減らす |
| CDCの違反（max_delay） | 配置が離れている | 普通は起きない。起きた場合は、FIFOの配置をPblockでまとめる |
| `report_cdc`で「Unsafe」と表示される | 意図しないクロックまたぎがある | RTLを見直す（ドメインをまたぐ信号は、FIFOか同期化回路を必ず通す） |

### 11.3 チェックリスト

- [ ] 1.2節の外部パラメータを、ASICのデータシートと基板の値で置き換えた
- [ ] qspi_sclkをGCピンに割り当てた
- [ ] SCLKのデューティ比とジッタを確認し、必要なら`-waveform`や`set_input_jitter`を追加した
- [ ] aclkをMMCMで生成する場合、CDC制約のクロック名を置き換えた
- [ ] `report_timing_summary`でWNS ≥ 0、WHS ≥ 0を確認した
- [ ] `report_datasheet`の数値をASIC担当者と共有し、6.4節の往復の不等式を双方で確認した
- [ ] `io_o`と`io_oe`（立ち下がりのFF）がIOBに格納されていることを確認した
- [ ] 出力経路（立ち下がり → 立ち上がり、半周期）のslackを確認し、50MHzで足りない場合はSCLKの周波数をASIC担当者と決めた
- [ ] `report_cdc`と`report_exceptions -ignored`で、CDC制約が有効であることを確認した
- [ ] CS#のtCSSの条件（8.2節）を、手計算かオプションBで確認した

---

## 12. 改版履歴

| 版 | 日付 | 内容 |
|---|---|---|
| 1.1 | 2026-11-30 | 仕様変更：応答出力を立ち下がりに変更（センターアライン）。6章を書き直し（要求時間が半周期になること、往復の不等式、SCLKの上限の見積もり）。図tc2、tc3を差し替え |
| 1.0 | 2026-11-28 | 初版。あわせてXDCを修正：入出力遅延の式に、SCLKの基板遅延（`B_CLK`）を反映。外部パラメータを変数化。CS#のリカバリを検査するオプションBを追加 |
