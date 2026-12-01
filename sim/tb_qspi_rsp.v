`timescale 1ns/1ps
`include "vec_cfg.vh"
// -----------------------------------------------------------------------------
// tb_qspi_rsp : self-checking testbench
//
//   Build-time options (iverilog -D...):
//     FIFO_AW   : DUT buffer depth = 2**FIFO_AW      (default 6)
//     DUMMY     : DUT DUMMY_CYCLES                   (default 10)
//     SCLK_HALF : SCLK half period [ns]              (default 10.0 = 50 MHz)
//   Run-time options (vvp ... +opt):
//     +dump               : dump waveform (VCD)
//     +dumpfile=<name>    : dump file name           (default tb.vcd)
//
//   Checking
//     - scoreboard : every AXIS handshake is pushed (CRC computed by the TB),
//                    every QSPI word read is popped and compared
//     - out.txt    : words read in the random phase, compared with zlib by
//                    check.py (independent CRC reference)
//     - bus checks : Hi-Z during command/dummy, first data at LAUNCH+1,
//                    unused lanes Hi-Z, Hi-Z after reset / unknown command
// -----------------------------------------------------------------------------
`ifndef FIFO_AW
  `define FIFO_AW 6
`endif
`ifndef DUMMY
  `define DUMMY 10
`endif
`ifndef SCLK_HALF
  `define SCLK_HALF 10.0
`endif

module tb_qspi_rsp;

  localparam [31:0] UF       = 32'hFFFF_FFFF;
  localparam [31:0] CRC_INIT = 32'hFFFF_FFFF;
  localparam        DEPTH    = 1 << `FIFO_AW;
  localparam        DUMMY    = `DUMMY;
  localparam        LAUNCH   = 8 + DUMMY;          // rising edge of first launch
  localparam real   TH       = `SCLK_HALF;         // SCLK half period
  localparam real   CS_HIGH  = 80.0;               // CS# high time (spec minimum)

  // ===========================================================================
  // DUT and stimulus signals
  // ===========================================================================
  reg aclk = 1'b0;
  always #5 aclk = ~aclk;                          // 100 MHz

  reg         aresetn = 1'b0;
  reg  [31:0] tdata   = 32'd0;
  reg         tvalid  = 1'b0;
  reg         tlast   = 1'b0;
  wire        tready;

  reg  sclk    = 1'b0;
  reg  cs_n    = 1'b1;
  reg  io0_drv = 1'b0;
  reg  io0_en  = 1'b0;
  wire [3:0] qio;
  assign qio[0] = io0_en ? io0_drv : 1'bz;

  qspi_rsp_io #(
    .FIFO_AW      (`FIFO_AW),
    .DUMMY_CYCLES (`DUMMY)
  ) dut (
    .aclk          (aclk),
    .aresetn       (aresetn),
    .s_axis_tdata  (tdata),
    .s_axis_tvalid (tvalid),
    .s_axis_tready (tready),
    .s_axis_tlast  (tlast),
    .qspi_sclk     (sclk),
    .qspi_cs_n     (cs_n),
    .qspi_io       (qio)
  );

  // ===========================================================================
  // waveform dump option
  // ===========================================================================
  reg [8*256-1:0] dumpfile;
  initial begin
    if ($test$plusargs("dump")) begin
      if (!$value$plusargs("dumpfile=%s", dumpfile)) dumpfile = "tb.vcd";
      $dumpfile(dumpfile);
      $dumpvars(0, tb_qspi_rsp);
      $display("[TB] waveform dump enabled : %0s", dumpfile);
    end
  end

  // ===========================================================================
  // bookkeeping
  // ===========================================================================
  integer errors   = 0;
  integer written  = 0;     // words written into the DUT FIFO (pacing only)
  integer consumed = 0;     // words the TB expects the DUT to have popped
  integer fo;
  reg     log_en   = 1'b0;  // log words for check.py (random phase)
  reg [8*48-1:0] phase = "init";

  task fail;
    input [8*96-1:0] msg;
    begin
      errors = errors + 1;
      $display("%t ERROR [%0s] %0s", $time, phase, msg);
    end
  endtask

  always @(posedge aclk)
    if (dut.u_rsp.fifo_wr_fire) written = written + 1;

  // ---------------- scoreboard (expected QSPI word stream) ----------------
  reg [31:0] sb [0:16383];
  integer    sb_wr  = 0;
  integer    sb_rd  = 0;
  reg [31:0] sb_crc = CRC_INIT;

  // reference CRC-32 (Ethernet/zlib), bytes [31:24] first, LSB first per byte
  function [31:0] ref_crc32;
    input [31:0] c_in;
    input [31:0] d;
    integer i;
    reg [31:0] c;
    begin
      c = c_in;
      for (i = 0; i < 32; i = i + 1) begin
        // bit order: byte3 b0..b7, byte2 b0..b7, ...
        if (c[0] ^ d[(3 - i/8)*8 + (i%8)]) c = (c >> 1) ^ 32'hEDB88320;
        else                               c = (c >> 1);
      end
      ref_crc32 = c;
    end
  endfunction

  reg [31:0] crc_tmp;
  always @(posedge aclk) begin
    if (aresetn && tvalid && tready) begin
      crc_tmp = ref_crc32(sb_crc, tdata);
      sb[sb_wr % 16384] = tdata;
      sb_wr = sb_wr + 1;
      if (tlast) begin
        sb[sb_wr % 16384] = ~crc_tmp;
        sb_wr  = sb_wr + 1;
        sb_crc = CRC_INIT;
      end else begin
        sb_crc = crc_tmp;
      end
    end
  end

  // system reset flushes everything
  always @(negedge aresetn) begin
    sb_rd    = sb_wr;
    sb_crc   = CRC_INIT;
    written  = 0;
    consumed = 0;
  end

  task sb_check_word;      // compare a full word and pop
    input [31:0] w;
    begin
      if (sb_rd >= sb_wr)
        fail("data word read but scoreboard is empty");
      else if (w !== sb[sb_rd % 16384]) begin
        errors = errors + 1;
        $display("%t ERROR [%0s] word mismatch got %h exp %h (idx %0d)", $time, phase, w, sb[sb_rd % 16384], sb_rd);
      end
      sb_rd = sb_rd + 1;
    end
  endtask

  // ===========================================================================
  // AXIS driver
  // ===========================================================================
  reg [32:0] vec [0:`NVEC-1];
  initial $readmemh("in.hex", vec);

  task axis_send;           // n random words, TLAST on the last one if last=1
    input integer n;
    input         last;
    integer i;
    begin
      @(posedge aclk);      // align: drive only right after a clock edge
      for (i = 0; i < n; i = i + 1) begin
        while (($random & 3) == 0) begin
          tvalid <= 1'b0;
          @(posedge aclk);
        end
        tvalid <= 1'b1;
        tdata  <= $random;
        tlast  <= last && (i == n - 1);
        @(posedge aclk);
        while (tready !== 1'b1) @(posedge aclk);
      end
      tvalid <= 1'b0;
      tlast  <= 1'b0;
      @(posedge aclk);
    end
  endtask

  task axis_send_now;       // one word with TLAST, no idle gap
    begin
      @(posedge aclk);      // align: drive only right after a clock edge
      tvalid <= 1'b1;
      tdata  <= $random;
      tlast  <= 1'b1;
      @(posedge aclk);
      while (tready !== 1'b1) @(posedge aclk);
      tvalid <= 1'b0;
      tlast  <= 1'b0;
    end
  endtask

  // random-phase streaming from in.hex (expected values from zlib)
  reg stream_go   = 1'b0;
  reg stream_done = 1'b0;
  integer vi;
  initial begin
    wait (stream_go);
    @(posedge aclk);
    for (vi = 0; vi < `NVEC; vi = vi + 1) begin
      while (($random & 3) == 0) begin
        tvalid <= 1'b0;
        @(posedge aclk);
      end
      tvalid <= 1'b1;
      tdata  <= vec[vi][31:0];
      tlast  <= vec[vi][32];
      @(posedge aclk);
      while (tready !== 1'b1) @(posedge aclk);
    end
    tvalid <= 1'b0;
    tlast  <= 1'b0;
    stream_done = 1'b1;
  end

  task wait_written;        // wait until the FIFO has received >= n words beyond consumed
    input integer n;
    begin
      wait ((written - consumed) >= n);
      repeat (2) @(posedge aclk);
    end
  endtask

  // ===========================================================================
  // QSPI master model (edge aligned: sample just before each rising edge)
  // ===========================================================================
  integer edge_no;
  real    ofs;

  task check_hiz;           // all four lanes released
    input [8*40-1:0] where;
    begin
      if (qio !== 4'bzzzz) begin
        errors = errors + 1;
        $display("%t ERROR [%0s] bus not Hi-Z (%0s) : %b", $time, phase, where, qio);
      end
    end
  endtask

  task xfer_begin;
    input m3;
    begin
      ofs = (($random & 32'h7FFF_FFFF) % 100) / 10.0;   // vary SCLK/ACLK phase
      #(ofs);
      sclk    = m3;
      cs_n    = 1'b0;
      edge_no = 0;
      #(TH);
    end
  endtask

  task xfer_end;
    input m3;
    begin
      if (!m3) begin
        sclk = 1'b0;
        #(TH);
      end else begin
        #(TH);
      end
      cs_n   = 1'b1;
      io0_en = 1'b0;
      sclk   = m3;
      #(1.0);
      check_hiz("right after CS# high");
      #(CS_HIGH - 1.0);
    end
  endtask

  task clk_cycle;           // low phase (sample before rise) then rising edge
    begin
      sclk = 1'b0;
      #(TH - 1.0);
      // sample point (caller reads qio after this task via last_sample)
    end
  endtask

  reg [3:0] smp;
  task rise;                // finish the cycle: rising edge + high phase
    begin
      #(1.0);
      sclk    = 1'b1;
      edge_no = edge_no + 1;
      #(TH);
    end
  endtask

  reg [3:0] hp;             // bus value at the end of the previous high phase
  reg [3:0] lp;             // bus value right after the falling edge

  // command : bit 7 is driven at CS# assertion, the next bit right after each
  // rising edge (master Tco = 1 ns); IO0 is released on rising edge #8
  task cmd_bits;
    input [7:0]   cmd;
    input integer n;
    integer e;
    begin
      io0_en  = 1'b1;
      io0_drv = cmd[7];
      for (e = 0; e < n; e = e + 1) begin
        sclk = 1'b0;
        #(TH - 1.0);
        if (qio[3:1] !== 3'bzzz) fail("IO3..1 driven during command");
        #(1.0);
        sclk    = 1'b1;                     // slave samples bit (7-e)
        edge_no = edge_no + 1;
        #(1.0);
        if (e < 7) io0_drv = cmd[6 - e];
        else       io0_en  = 1'b0;          // release on rising edge #8
        #(TH - 1.0);
      end
    end
  endtask

  // n dummy edges : Hi-Z before every rising edge; Hi-Z during the high phase
  // except after rising edge LAUNCH, where the slave starts driving
  task dummy_edges;
    input integer n;
    integer e;
    begin
      for (e = 0; e < n; e = e + 1) begin
        sclk = 1'b0;
        #(TH - 1.0);
        check_hiz("dummy (before rising)");
        #(1.0);
        sclk    = 1'b1;
        edge_no = edge_no + 1;
        #(TH - 1.0);
        if (edge_no == LAUNCH) hp = qio;
        else check_hiz("dummy (high phase)");
        #(1.0);
      end
    end
  endtask

  // read one chunk (master samples just before the rising edge); returns the
  // lane bits in smp. Edge aligned: the chunk must already be on the bus during
  // the high phase after the previous rising edge (launched on that edge) and
  // must not change on the falling edge.
  task read_chunk;
    input integer width;
    begin
      sclk = 1'b0;
      #(1.0);
      lp = qio;
      #(TH - 2.0);
      smp = qio;
      case (width)
        4: if (^smp === 1'bx) fail("quad lanes X/Z");
        2: if (smp[3:2] !== 2'bzz || ^smp[1:0] === 1'bx) fail("dual lane usage");
        default: if (smp[0] !== 1'bz || smp[3:2] !== 2'bzz || smp[1] === 1'bx || smp[1] === 1'bz) fail("spi lane usage");
      endcase
      if (lp !== smp) fail("data changed on the falling edge / during the low phase");
      if (hp !== smp) fail("data was not launched on the previous rising edge");
      #(1.0);
      sclk    = 1'b1;
      edge_no = edge_no + 1;
      #(TH - 1.0);
      hp = qio;
      #(1.0);
    end
  endtask

  // Full read transaction.
  //   nd      : data words expected (popped from scoreboard)
  //   nuf     : underflow words expected after the data words (nothing popped)
  //   partial : >0 -> read this many chunks of one more word, then abort
  //             (that word is popped and must match the scoreboard prefix)
  task qspi_read;
    input [7:0]   cmd;
    input         m3;
    input integer nd;
    input integer nuf;
    input integer partial;
    integer wi, c, width, nch, nbits;
    reg [31:0] w;
    reg [31:0] expw;
    begin
      width = (cmd == 8'h30) ? 4 : (cmd == 8'h20) ? 2 : 1;
      nch   = 32 / width;
      xfer_begin(m3);
      cmd_bits(cmd, 8);
      dummy_edges(DUMMY);                            // includes LAUNCH edge
      for (wi = 0; wi < nd + nuf + (partial > 0 ? 1 : 0); wi = wi + 1) begin
        w = 32'd0;
        for (c = 0; c < ((wi == nd + nuf) ? partial : nch); c = c + 1) begin
          read_chunk(width);
          case (width)
            4:       w = {w[27:0], smp};
            2:       w = {w[29:0], smp[1:0]};
            default: w = {w[30:0], smp[1]};
          endcase
        end
        if (wi < nd) begin
          sb_check_word(w);
          consumed = consumed + 1;
          if (log_en) $fdisplay(fo, "%08x", w);
        end else if (wi < nd + nuf) begin
          if (w !== UF) begin
            errors = errors + 1;
            $display("%t ERROR [%0s] expected underflow word, got %h", $time, phase, w);
          end
        end else begin
          // partial word: compare the received prefix, then drop it
          nbits = partial * width;
          if (sb_rd >= sb_wr) fail("partial word but scoreboard empty");
          else begin
            expw = sb[sb_rd % 16384] >> (32 - nbits);
            if (w !== expw) begin
              errors = errors + 1;
              $display("%t ERROR [%0s] partial prefix got %h exp %h", $time, phase, w, expw);
            end
          end
          sb_rd    = sb_rd + 1;
          consumed = consumed + 1;
          if (log_en) $fdisplay(fo, "DROP");
        end
      end
      xfer_end(m3);
    end
  endtask

  task qspi_unknown;        // unknown command: no response, nothing consumed
    input [7:0] cmd;
    input       m3;
    integer e;
    begin
      xfer_begin(m3);
      cmd_bits(cmd, 8);
      for (e = 0; e < DUMMY + 40; e = e + 1) begin
        io0_en = 1'b0;
        clk_cycle;
        check_hiz("unknown cmd");
        rise;
      end
      xfer_end(m3);
    end
  endtask

  task qspi_abort_cmd;      // CS# released after n command bits
    input integer n;
    input         m3;
    begin
      xfer_begin(m3);
      cmd_bits(8'h30, n);
      xfer_end(m3);
    end
  endtask

  task qspi_abort_dummy;    // CS# released after n dummy edges
    input integer n;
    input         m3;
    begin
      xfer_begin(m3);
      cmd_bits(8'h20, 8);
      dummy_edges(n);
      xfer_end(m3);
      check_hiz("after dummy abort");
    end
  endtask

  task sclk_noise;          // SCLK toggling with CS# high must be ignored
    input integer n;
    integer e;
    begin
      for (e = 0; e < n; e = e + 1) begin
        sclk = 1'b0; #(TH);
        check_hiz("sclk with CS# high");
        sclk = 1'b1; #(TH);
      end
      sclk = 1'b0;
      #(CS_HIGH);
    end
  endtask

  task expect_empty;        // TB/DUT agree that nothing is left
    begin
      repeat (5) @(posedge aclk);
      if (sb_rd != sb_wr) begin
        errors = errors + 1;
        $display("%t ERROR [%0s] scoreboard not drained (%0d words left)", $time, phase, sb_wr - sb_rd);
      end
      if (dut.u_rsp.u_crc.state !== 1'b0) fail("CRC insertion still pending");
    end
  endtask

  // Race: data becomes visible to the SCLK domain around the first launch.
  // The launched word is either UF (nothing popped) or the new data word.
  reg [31:0] race_w;
  integer    race_uf = 0;
  integer    race_dt = 0;
  task race_once;
    input real dly;         // delay after rising edge (LAUNCH-3)
    integer c;
    begin
      fork
        begin
          xfer_begin(1'b0);
          cmd_bits(8'h30, 8);
          dummy_edges(DUMMY);
          race_w = 32'd0;
          for (c = 0; c < 8; c = c + 1) begin
            read_chunk(4);
            race_w = {race_w[27:0], smp};
          end
          xfer_end(1'b0);
        end
        begin
          wait (edge_no == ((LAUNCH > 3) ? LAUNCH - 3 : 1));
          #(dly);
          axis_send_now;
        end
      join
      wait_written(2 - ((race_w === UF) ? 0 : 1));
      if (race_w === UF) begin
        race_uf = race_uf + 1;
        qspi_read(8'h30, 1'b1, 2, 0, 0);             // data + CRC both still there
      end else begin
        race_dt = race_dt + 1;
        sb_check_word(race_w);
        consumed = consumed + 1;
        qspi_read(8'h30, 1'b1, 1, 0, 0);             // CRC
      end
    end
  endtask

  // ===========================================================================
  // main sequence
  // ===========================================================================
  integer n, part, ntr, r, i, p3_base, L;
  reg [7:0] cmd;
  reg       m3;
  reg [7:0] bad_cmds [0:7];

  initial begin
    fo = $fopen("out.txt", "w");
    bad_cmds[0] = 8'h00; bad_cmds[1] = 8'hFF; bad_cmds[2] = 8'h31; bad_cmds[3] = 8'h11;
    bad_cmds[4] = 8'h21; bad_cmds[5] = 8'h70; bad_cmds[6] = 8'h18; bad_cmds[7] = 8'h55;
    $display("[TB] FIFO depth=%0d DUMMY=%0d SCLK half=%0.2f ns", DEPTH, DUMMY, TH);

    // ---- reset behaviour: TREADY must stay low during reset -------------
    phase = "reset";
    tvalid <= 1'b1; tdata <= 32'hDEAD_BEEF; tlast <= 1'b1;
    repeat (5) begin
      @(posedge aclk);
      if (tready !== 1'b0) fail("TREADY high during reset");
    end
    tvalid <= 1'b0; tlast <= 1'b0;
    #100 aresetn = 1'b1;
    #200;

    // ---- P1 : empty buffer ----------------------------------------------
    phase = "P1 empty";
    qspi_read(8'h30, 1'b0, 0, 2, 0);
    qspi_read(8'h10, 1'b1, 0, 1, 0);
    qspi_read(8'h20, 1'b0, 0, 1, 0);
    for (i = 0; i < 8; i = i + 1) qspi_unknown(bad_cmds[i], i[0]);
    qspi_read(8'h30, 1'b1, 0, 0, 0);                 // launch only
    sclk_noise(20);
    expect_empty;

    // ---- P2a : aborted / ignored transactions must not consume ----------
    phase = "P2a abort";
    L = (DEPTH - 1 < 5) ? DEPTH - 1 : 5;
    axis_send(L, 1'b1);
    wait_written(L + 1);
    qspi_abort_cmd(1, 1'b0);
    qspi_abort_cmd(4, 1'b1);
    qspi_abort_cmd(7, 1'b0);
    qspi_abort_dummy(1, 1'b0);
    qspi_abort_dummy(DUMMY - 1, 1'b1);
    sclk_noise(40);
    qspi_unknown(8'h31, 1'b0);
    qspi_read(8'h30, 1'b0, 0, 0, 0);                 // CS# right after LAUNCH edge
    qspi_read(8'h10, 1'b1, 0, 0, 0);
    qspi_read(8'h10, 1'b0, L + 1, 0, 0);             // whole packet + CRC still there
    expect_empty;

    // ---- P2b : partial words at the extremes ------------------------------
    phase = "P2b partial";
    L = (DEPTH - 1 < 4) ? DEPTH - 1 : 4;
    axis_send(L, 1'b1);
    wait_written(L + 1);
    qspi_read(8'h10, 1'b0, 0, 0, 31);                // SPI : 31 of 32 bits
    qspi_read(8'h20, 1'b1, 0, 0, 1);                 // DUAL: 1 of 16 chunks
    qspi_read(8'h30, 1'b0, L - 3, 0, 7);             // (L-3) words + 7 of 8 chunks
    qspi_read(8'h30, 1'b1, 1, 0, 0);                 // last word (CRC)
    expect_empty;

    // ---- P2c : underflow in the middle of a transaction ------------------
    phase = "P2c underflow";
    axis_send(2, 1'b1);
    wait_written(3);
    qspi_read(8'h30, 1'b0, 3, 2, 0);                 // 2 data + CRC, then 2 x UF
    qspi_read(8'h20, 1'b1, 0, 1, 0);
    axis_send(1, 1'b1);                              // 1-word packet
    wait_written(2);
    qspi_read(8'h10, 1'b0, 2, 1, 0);
    expect_empty;

    // ---- P2d : FIFO full, CRC insertion stalled ---------------------------
    phase = "P2d full";
    fork
      begin
        axis_send(DEPTH, 1'b1);                      // fills the FIFO exactly
        axis_send(3, 1'b1);                          // blocked until reads
      end
      begin
        wait ((written - consumed) == DEPTH);
        repeat (20) @(posedge aclk);
        if (dut.u_rsp.fifo_full !== 1'b1)     fail("FIFO not full");
        if (dut.u_rsp.u_crc.state !== 1'b1)   fail("CRC not pending while full");
        if (tready !== 1'b0)                  fail("TREADY high while CRC pending");
        qspi_read(8'h30, 1'b0, DEPTH + 1, 0, 0);     // packet + CRC
        wait_written(4);
        qspi_read(8'h20, 1'b1, 4, 0, 0);
      end
    join
    expect_empty;

    // ---- P2e : system reset in the middle of everything -------------------
    phase = "P2e reset";
    axis_send(3, 1'b0);                              // packet without TLAST
    wait_written(3);
    xfer_begin(1'b0);
    cmd_bits(8'h30, 8);
    dummy_edges(DUMMY);
    for (i = 0; i < 8 + 3; i = i + 1) read_chunk(4);
    aresetn = 1'b0;                                  // async reset, CS# low
    #1;
    check_hiz("right after reset assertion");
    for (i = 0; i < 4; i = i + 1) begin
      clk_cycle;
      check_hiz("SCLK during reset");
      rise;
    end
    xfer_end(1'b0);
    #50 aresetn = 1'b1;                              // released while CS# high
    #100;
    qspi_read(8'h30, 1'b1, 0, 1, 0);                 // FIFO flushed -> UF
    axis_send(3, 1'b1);                              // CRC must restart here
    wait_written(4);
    qspi_read(8'h20, 1'b0, 4, 0, 0);
    expect_empty;

    // ---- P2f : write/launch race (sweep 1 ns steps over 4 SCLK cycles) ----
    phase = "P2f race";
    for (i = 0; i < 8 * TH; i = i + 1) race_once(i * 1.0);
    $display("[TB] race sweep : launched UF=%0d, launched data=%0d", race_uf, race_dt);
    if (race_uf == 0 || race_dt == 0) fail("race sweep did not cover both outcomes");
    expect_empty;

    // ---- P3 : random streaming --------------------------------------------
    phase = "P3 random";
    log_en    = 1'b1;
    stream_go = 1'b1;
    ntr = 0;
    p3_base = consumed;
    while ((consumed - p3_base) < `NEXP) begin
      n = 1 + (($random & 32'h7FFF_FFFF) % ((DEPTH - 1 < 8) ? DEPTH - 1 : 8));
      if (n > `NEXP - (consumed - p3_base)) n = `NEXP - (consumed - p3_base);
      r   = $random & 3;
      cmd = (r == 0) ? 8'h10 : (r == 1) ? 8'h20 : 8'h30;
      m3  = $random & 1;
      part = 0;
      if ((ntr % 7) == 3 && (`NEXP - (consumed - p3_base)) > n)
        part = 1 + (($random & 32'h7FFF_FFFF) % ((cmd == 8'h30) ? 7 : (cmd == 8'h20) ? 15 : 31));
      wait_written(n + (part > 0 ? 1 : 0));
      if ((ntr % 11) == 5) qspi_unknown(bad_cmds[ntr % 8], m3);
      if ((ntr % 13) == 6) qspi_abort_dummy(1 + (($random & 32'h7FFF_FFFF) % DUMMY), m3);
      qspi_read(cmd, m3, n, 0, part);
      ntr = ntr + 1;
    end
    log_en = 1'b0;

    // ---- P4 : drained -------------------------------------------------------
    phase = "P4 final";
    qspi_read(8'h30, 1'b1, 0, 1, 0);
    expect_empty;

    $fclose(fo);
    $display("transactions=%0d sb_words=%0d tb_errors=%0d", ntr, sb_wr, errors);
    $finish;
  end

  initial begin
    #(200_000_000);
    $display("ERROR: timeout in phase %0s (written=%0d consumed=%0d sb=%0d/%0d edge=%0d)", phase, written, consumed, sb_rd, sb_wr, edge_no);
    $finish;
  end

endmodule
