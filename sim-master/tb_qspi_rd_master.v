`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_qspi_rd_master : self-checking unit testbench of the QSPI read master
//
//   The slave side is a behavioural model written here (independent of the
//   qspi_rsp RTL). It responds like the spec (edge aligned: drives on SCLK
//   rising edges from edge 8+DUMMY on, 1/2/4 lanes, bit31 first) with a
//   programmable output delay (= lumped round-trip delay) and checks the
//   master's protocol:
//     - 8 command bits on IO0 (MSB first), sampled with the value the bus had
//       just before each rising edge (= hold met at the slave); IO0 changes
//       only at SCLK rising edges or at CS# assertion, IO0 released on rising
//       edge #8,
//       IO1..3 never driven by the master, no bus contention
//     - SCLK idle level = CPOL at CS# edges, high phase = DIV aclk cycles,
//       low phase >= DIV aclk cycles (longer only when stretched),
//       CS# setup/hold >= DIV cycles, CS# high time >= CSHIGH cycles
//     - exact number of SCLK rising edges per transfer
//   Error injection: CRC flip, data flip, underflow (all 1s), silent slave.
//
//   Build-time options : -DRX_AW=n (RX FIFO depth 2**n, default 4), -DSEED=n
//   Run-time options   : +dump [+dumpfile=x.vcd]
// -----------------------------------------------------------------------------
`ifndef RX_AW
  `define RX_AW 4
`endif
`ifndef SEED
  `define SEED 1
`endif

module tb_qspi_rd_master;

  localparam real TCLK = 10.0;          // aclk 100 MHz
  localparam [31:0] CRC_INIT = 32'hFFFF_FFFF;

  // model behaviour
  localparam MD_NORMAL  = 0;
  localparam MD_CRCBAD  = 1;
  localparam MD_DATABAD = 2;
  localparam MD_UF      = 3;            // slave sends all-ones (underflow)
  localparam MD_SILENT  = 4;            // slave never drives (bus pulled up)
  localparam MD_NEG     = 5;            // misconfigured sampling: expect CRC error, data not checked

  // ===========================================================================
  // clock / reset / DUT
  // ===========================================================================
  reg aclk = 1'b0;
  always #(TCLK/2) aclk = ~aclk;
  reg aresetn = 1'b0;

  reg  [5:0]  awaddr  = 6'd0;
  reg         awvalid = 1'b0;
  wire        awready;
  reg  [31:0] wdata   = 32'd0;
  reg         wvalid  = 1'b0;
  wire        wready;
  wire [1:0]  bresp;
  wire        bvalid;
  reg         bready  = 1'b0;
  reg  [5:0]  araddr  = 6'd0;
  reg         arvalid = 1'b0;
  wire        arready;
  wire [31:0] rdata;
  wire [1:0]  rresp;
  wire        rvalid;
  reg         rready  = 1'b0;

  wire [31:0] tdata;
  wire        tvalid;
  reg         tready = 1'b1;
  wire        tlast;
  wire [0:0]  tuser;

  wire        sclk;
  wire        cs_n;
  wire [3:0]  m_io_o;
  wire [3:0]  m_io_oe;
  wire [3:0]  io;
  wire        irq;

  qspi_rd_master #(.RX_AW(`RX_AW)) dut (
    .aclk           (aclk),
    .aresetn        (aresetn),
    .s_axil_awaddr  (awaddr),
    .s_axil_awvalid (awvalid),
    .s_axil_awready (awready),
    .s_axil_wdata   (wdata),
    .s_axil_wstrb   (4'hF),
    .s_axil_wvalid  (wvalid),
    .s_axil_wready  (wready),
    .s_axil_bresp   (bresp),
    .s_axil_bvalid  (bvalid),
    .s_axil_bready  (bready),
    .s_axil_araddr  (araddr),
    .s_axil_arvalid (arvalid),
    .s_axil_arready (arready),
    .s_axil_rdata   (rdata),
    .s_axil_rresp   (rresp),
    .s_axil_rvalid  (rvalid),
    .s_axil_rready  (rready),
    .m_axis_tdata   (tdata),
    .m_axis_tvalid  (tvalid),
    .m_axis_tready  (tready),
    .m_axis_tlast   (tlast),
    .m_axis_tuser   (tuser),
    .qspi_sclk      (sclk),
    .qspi_cs_n      (cs_n),
    .qspi_io_i      (io),
    .qspi_io_o      (m_io_o),
    .qspi_io_oe     (m_io_oe),
    .irq            (irq)
  );

  // ---------------- QSPI bus (pull-ups, master and model drivers) ---------------
  reg [3:0] s_o  = 4'd0;      // model drive (already delayed)
  reg [3:0] s_oe = 4'd0;
  genvar g;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_bus
      assign io[g] = m_io_oe[g] ? m_io_o[g] : 1'bz;
      assign io[g] = s_oe[g]    ? s_o[g]    : 1'bz;
      pullup (io[g]);
    end
  endgenerate

  // ===========================================================================
  // bookkeeping
  // ===========================================================================
  integer errors = 0;
  integer seed   = `SEED;
  reg [8*48-1:0] phase = "init";

  task fail;
    input [8*100-1:0] msg;
    begin
      errors = errors + 1;
      $display("%t ERROR [%0s] %0s", $time, phase, msg);
    end
  endtask

  reg [8*256-1:0] dumpfile;
  initial begin
    if ($test$plusargs("dump")) begin
      if (!$value$plusargs("dumpfile=%s", dumpfile)) dumpfile = "tb_master.vcd";
      $dumpfile(dumpfile);
      $dumpvars(0, tb_qspi_rd_master);
    end
  end

  function [31:0] ref_crc32;
    input [31:0] c_in;
    input [31:0] d;
    integer i;
    reg [31:0] c;
    begin
      c = c_in;
      for (i = 0; i < 32; i = i + 1) begin
        if (c[0] ^ d[(3 - i/8)*8 + (i%8)]) c = (c >> 1) ^ 32'hEDB88320;
        else                               c = (c >> 1);
      end
      ref_crc32 = c;
    end
  endfunction

  // ===========================================================================
  // expected transfer parameters (used by the model checks)
  // ===========================================================================
  integer x_width;      // master lanes 1/2/4
  integer x_len;        // effective data words
  integer x_div;
  integer x_cpol;
  integer x_dummy;
  integer x_cshigh;
  integer x_mode;
  real    x_dly;        // model output delay [ns]
  integer x_nedge;      // expected rising edges

  // ===========================================================================
  // slave behavioural model
  // ===========================================================================
  reg [31:0] mw [0:1023];          // words to send (data + CRC)
  integer    m_nw;
  integer    m_edge;               // rising edges seen in this transfer
  integer    m_nfall;              // falling edges seen in this transfer
  reg [7:0]  m_cmd;
  integer    m_width;              // decoded from the opcode (0 = no response)
  integer    m_chunk;              // chunks launched
  integer    m_xfers   = 0;
  integer    m_stretch = 0;        // stretched low phases seen
  real       t_cs_fall, t_cs_rise, t_rise, t_fall;
  reg        m_first   = 1'b1;
  reg        m_active  = 1'b0;
  integer    prev_cshigh = 0;

  function [3:0] lanes_of;
    input integer w;
    input [31:0] word;
    input integer pos;             // chunk index inside the word
    begin
      case (w)
        4:       lanes_of = word >> (28 - 4*pos);
        2:       lanes_of = {2'b00, word[31 - 2*pos], word[30 - 2*pos]};
        default: lanes_of = {2'b00, word[31 - pos], 1'b0};
      endcase
    end
  endfunction

  function [3:0] oe_of;
    input integer w;
    begin
      case (w)
        4:       oe_of = 4'b1111;
        2:       oe_of = 4'b0011;
        1:       oe_of = 4'b0010;
        default: oe_of = 4'b0000;
      endcase
    end
  endfunction

  // bus value just before the current simulation time step
  // (the master changes IO0 in the same step as the SCLK rising edge)
  reg  [1:0] io0_cur = 2'b00, io0_pre = 2'b00;   // {oe, value}
  real       t_io0 = -1.0;
  always @(io[0] or m_io_oe[0]) begin
    if ($realtime != t_io0) io0_pre = io0_cur;
    io0_cur = {m_io_oe[0], io[0]};
    t_io0   = $realtime;
  end
  reg  [1:0] io0_before;

  // CS# falling
  always @(negedge cs_n) begin
    if (aresetn) begin
      if (sclk !== x_cpol[0]) fail("SCLK not at CPOL level when CS# falls");
      // the master guarantees the CS# high time configured for the PREVIOUS transfer
      if (!m_first && ($realtime - t_cs_rise) < prev_cshigh * TCLK - 0.01) fail("CS# high time too short");
    end
    m_first  = 1'b0;
    m_active = 1'b1;
    t_cs_fall = $realtime;
    m_edge  = 0;
    m_nfall = 0;
    m_cmd   = 8'd0;
    m_width = 0;
    m_chunk = 0;
  end

  // CS# rising
  always @(posedge cs_n) begin
    t_cs_rise = $realtime;
    prev_cshigh = aresetn ? x_cshigh : 0;
    s_oe <= #(x_dly) 4'b0000;      // release (same delay as the data -> ordering kept)
    if (m_active && aresetn) begin
      m_xfers = m_xfers + 1;
      if (m_edge != x_nedge) begin
        errors = errors + 1;
        $display("%t ERROR [%0s] rising edges %0d, expected %0d", $time, phase, m_edge, x_nedge);
      end
      if (sclk !== x_cpol[0]) fail("SCLK not at CPOL level when CS# rises");
      if ((t_cs_rise - t_rise) < x_div * TCLK - 0.01) fail("CS# hold after last rising edge too short");
    end
    m_active = 1'b0;
  end

  // SCLK rising : command capture, protocol checks, data launch
  integer wi, pos, cpw;
  reg [31:0] wv;
  always @(posedge sclk) begin
    if (!cs_n && aresetn) begin
      if (m_edge == 0) begin
        if (($realtime - t_cs_fall) < x_div * TCLK - 0.01) fail("CS# setup to first edge too short");
      end else begin
        if (($realtime - t_fall) < x_div * TCLK - 0.01) fail("SCLK low phase too short");
        if (($realtime - t_fall) > x_div * TCLK + 0.01) m_stretch = m_stretch + 1;
      end
      t_rise = $realtime;
      m_edge = m_edge + 1;
      io0_before = ($realtime == t_io0) ? io0_pre : io0_cur;
      if (m_edge <= 8) begin
        if (io0_before[1] !== 1'b1) fail("IO0 not driven during command");
        m_cmd = {m_cmd[6:0], io0_before[0]};
        if (m_edge == 8) begin
          if (x_mode == MD_SILENT)   m_width = 0;
          else if (m_cmd == 8'h30)   m_width = 4;
          else if (m_cmd == 8'h20)   m_width = 2;
          else if (m_cmd == 8'h10)   m_width = 1;
          else                       m_width = 0;
        end
      end else if (io0_before[1] !== 1'b0 || m_io_oe[0] !== 1'b0) begin
        fail("IO0 still driven by the master after rising edge #8");
      end
      // launch the next chunk from rising edge 8+DUMMY on (edge aligned)
      if (m_edge >= 8 + x_dummy && m_width != 0) begin
        cpw = 32 / m_width;
        wi  = m_chunk / cpw;
        pos = m_chunk % cpw;
        wv  = (wi < m_nw) ? mw[wi] : 32'hFFFF_FFFF;
        s_o  <= #(x_dly) lanes_of(m_width, wv, pos);
        s_oe <= #(x_dly) oe_of(m_width);
        m_chunk = m_chunk + 1;
      end
    end
  end

  // SCLK falling : timing checks only
  always @(negedge sclk) begin
    if (!cs_n && aresetn) begin
      if (m_nfall > 0 || x_cpol == 0 || m_edge > 0) begin
        if (($realtime - t_rise) < x_div * TCLK - 0.01 && m_edge > 0) fail("SCLK high phase too short");
        if (($realtime - t_rise) > x_div * TCLK + 0.01 && m_edge > 0) fail("SCLK high phase too long");
      end
      if (m_edge == 0 && ($realtime - t_cs_fall) < x_div * TCLK - 0.01) fail("CS# setup to first falling edge too short");
      t_fall  = $realtime;
      m_nfall = m_nfall + 1;
    end
  end

  // DONE (irq) must not come before the CS# high time of this transfer elapsed
  always @(posedge irq) begin
    if (aresetn && !m_first && ($realtime - t_cs_rise) < prev_cshigh * TCLK - 0.01)
      fail("DONE before the configured CS# high time elapsed");
  end

  // master IO0 may change only at an SCLK rising edge or at CS# assertion
  real t_chg;
  always @(m_io_o[0] or m_io_oe[0]) begin
    t_chg = $realtime;
    #0.1;
    if (!cs_n && aresetn && t_chg != t_rise && t_chg != t_cs_fall)
      fail("master IO0 changed outside an SCLK rising edge / CS# assertion");
  end

  // static checks
  always @(*) begin
    if (m_io_oe[3:1] !== 3'b000) fail("master drives IO3..1");
    if ((m_io_oe & s_oe) !== 4'b0000) fail("bus contention");
  end

  // ===========================================================================
  // AXI4-Lite BFM
  // ===========================================================================
  integer k_rnd;
  task axil_write;
    input [5:0]  a;
    input [31:0] d;
    integer n;
    begin
      @(posedge aclk);
      k_rnd = $random(seed) & 3;
      if (k_rnd == 0) begin                      // W before AW
        wvalid <= 1'b1; wdata <= d;
        repeat (1 + ($random(seed) & 3)) @(posedge aclk);
        awvalid <= 1'b1; awaddr <= a;
      end else if (k_rnd == 1) begin             // AW before W
        awvalid <= 1'b1; awaddr <= a;
        repeat (1 + ($random(seed) & 3)) @(posedge aclk);
        wvalid <= 1'b1; wdata <= d;
      end else begin                             // together
        awvalid <= 1'b1; awaddr <= a;
        wvalid  <= 1'b1; wdata  <= d;
      end
      n = 0;
      @(posedge aclk);
      while (!(awready && wready)) begin
        @(posedge aclk);
        n = n + 1;
        if (n > 100) begin fail("AXI-Lite write timeout"); n = 0; end
      end
      awvalid <= 1'b0;
      wvalid  <= 1'b0;
      repeat ($random(seed) & 3) @(posedge aclk);
      bready <= 1'b1;
      @(posedge aclk);
      while (!bvalid) @(posedge aclk);
      if (bresp !== 2'b00) fail("BRESP not OKAY");
      bready <= 1'b0;
    end
  endtask

  task axil_read;
    input  [5:0]  a;
    output [31:0] d;
    begin
      @(posedge aclk);
      arvalid <= 1'b1; araddr <= a;
      @(posedge aclk);
      while (!arready) @(posedge aclk);
      arvalid <= 1'b0;
      repeat ($random(seed) & 3) @(posedge aclk);
      rready <= 1'b1;
      @(posedge aclk);
      while (!rvalid) @(posedge aclk);
      d = rdata;
      if (rresp !== 2'b00) fail("RRESP not OKAY");
      rready <= 1'b0;
    end
  endtask

  task expect_reg;
    input [5:0]  a;
    input [31:0] mask;
    input [31:0] exp;
    reg   [31:0] d;
    begin
      axil_read(a, d);
      if ((d & mask) !== (exp & mask)) begin
        errors = errors + 1;
        $display("%t ERROR [%0s] reg 0x%02h = %h, expected %h (mask %h)", $time, phase, a, d, exp, mask);
      end
    end
  endtask

  // ===========================================================================
  // AXI4-Stream sink + expected queue
  // ===========================================================================
  reg [33:0] eq [0:4095];          // {tuser, tlast, tdata}
  integer    eq_wr = 0;
  integer    eq_rd = 0;
  integer    rx_words = 0;
  reg        neg_mode = 1'b0;      // do not compare data (MD_NEG)
  reg        neg_seen_err = 1'b0;
  integer    tready_mode = 0;      // 0 always, 1 random, 2 bursty stalls,
                                   // 3 hold low until the master stalls on a full RX FIFO (+500 cycles)
  integer    stall_cnt = 0;
  reg        full_seen = 1'b0;

  always @(posedge aclk) begin
    if (tvalid && tready) begin
      rx_words = rx_words + 1;
      if (neg_mode) begin
        if (tlast && tuser[0]) neg_seen_err = 1'b1;
      end else if (eq_rd >= eq_wr) begin
        fail("unexpected AXIS word");
      end else begin
        if ({tuser, tlast, tdata} !== eq[eq_rd % 4096]) begin
          errors = errors + 1;
          $display("%t ERROR [%0s] AXIS got {u%b l%b %h} exp {u%b l%b %h} (idx %0d)", $time, phase,
                   tuser, tlast, tdata, eq[eq_rd % 4096][33], eq[eq_rd % 4096][32], eq[eq_rd % 4096][31:0], eq_rd);
        end
        eq_rd = eq_rd + 1;
      end
    end
  end

  // TREADY generator
  always @(posedge aclk) begin
    case (tready_mode)
      0: tready <= 1'b1;
      1: tready <= $random(seed) & 1;
      3: begin
        if (!full_seen) begin
          tready <= 1'b0;
          // the master stops SCLK before the FIFO is completely full
          // (it keeps >= 1 free entry), so DEPTH-1 means "stalled"
          if (dut.rx_level >= (1 << `RX_AW) - 1) begin
            full_seen = 1'b1;
            stall_cnt = 500;
          end
        end else if (stall_cnt > 0) begin
          stall_cnt = stall_cnt - 1;
          tready <= 1'b0;
        end else begin
          tready <= 1'b1;
        end
      end
      default: begin
        if (stall_cnt > 0) begin
          stall_cnt = stall_cnt - 1;
          tready <= 1'b0;
        end else if (($random(seed) & 63) == 0) begin
          stall_cnt = 50 + ($random(seed) & 255);
          tready <= 1'b0;
        end else begin
          tready <= 1'b1;
        end
      end
    endcase
  end

  // ===========================================================================
  // transfer
  // ===========================================================================
  localparam [5:0] R_CTRL = 6'h00, R_STATUS = 6'h04, R_CMD = 6'h08, R_LEN = 6'h0C,
                   R_CFG = 6'h10, R_RXLVL = 6'h14;

  integer i;
  reg [31:0] c;
  reg [31:0] st;
  integer    to;

  // run one read and check everything
  task xfer;
    input [7:0] opcode;
    input integer width_f;           // CMD.WIDTH field
    input integer len_f;             // LEN field
    input integer div_f;
    input integer cpol;
    input integer sdly;
    input integer dummy;
    input integer cshigh_f;
    input integer mode;
    input real    dly;
    integer exp_err, xf0;
    begin
      // effective values
      x_width  = (width_f == 3) ? 4 : (width_f == 2) ? 2 : 1;
      x_len    = (len_f == 0) ? 1 : len_f;
      x_div    = (div_f == 0) ? 1 : div_f;
      x_cpol   = cpol;
      x_dummy  = dummy;
      x_cshigh = (cshigh_f == 0) ? 1 : cshigh_f;
      x_mode   = mode;
      x_dly    = dly;
      x_nedge  = 8 + dummy + (x_len + 1) * (32 / x_width);

      // words the model sends
      c = CRC_INIT;
      for (i = 0; i < x_len; i = i + 1) begin
        mw[i] = $random(seed);
        c = ref_crc32(c, mw[i]);
      end
      mw[x_len] = ~c;
      m_nw = x_len + 1;
      if (mode == MD_CRCBAD)  mw[x_len] = mw[x_len] ^ 32'h0000_0100;
      if (mode == MD_DATABAD) mw[x_len - 1] = mw[x_len - 1] ^ 32'h8000_0000;
      if (mode == MD_UF || mode == MD_SILENT)
        for (i = 0; i <= x_len; i = i + 1) mw[i] = 32'hFFFF_FFFF;
      // unknown opcode -> model silent -> pull-ups -> all ones
      if (!(opcode == 8'h30 || opcode == 8'h20 || opcode == 8'h10))
        for (i = 0; i <= x_len; i = i + 1) mw[i] = 32'hFFFF_FFFF;

      // expected AXIS words
      c = CRC_INIT;
      for (i = 0; i < x_len; i = i + 1) c = ref_crc32(c, mw[i]);
      exp_err  = (mw[x_len] != ~c);
      neg_mode = (mode == MD_NEG);
      neg_seen_err = 1'b0;
      if (!neg_mode) begin
        for (i = 0; i < x_len; i = i + 1) begin
          eq[eq_wr % 4096] = {(i == x_len - 1) && exp_err, i == x_len - 1, mw[i]};
          eq_wr = eq_wr + 1;
        end
      end

      // program and start
      axil_write(R_CMD, {22'd0, width_f[1:0], opcode});
      axil_write(R_LEN, len_f);
      axil_write(R_CFG, {cshigh_f[7:0], dummy[7:0], sdly[3:0], 3'd0, cpol[0], div_f[7:0]});
      xf0 = m_xfers;
      axil_write(R_CTRL, 32'd1);

      // wait for DONE
      to = 0;
      st = 32'd0;
      while (!st[1]) begin
        axil_read(R_STATUS, st);
        to = to + 1;
        if (to > 200000) begin fail("timeout waiting for DONE"); $finish; end
      end
      if (st[0] !== 1'b0) fail("BUSY still set with DONE");
      if (irq !== 1'b1)   fail("IRQ not set with DONE");
      if (m_xfers != xf0 + 1) fail("model did not see exactly one transfer");

      // wait until the AXIS output is drained
      to = 0;
      while ((tvalid || (!neg_mode && eq_rd < eq_wr)) && to <= 100000) begin
        @(posedge aclk);
        to = to + 1;
      end
      if (to > 100000) begin
        fail("timeout draining AXIS");
        eq_rd = eq_wr;
        $finish;
      end
      axil_read(R_STATUS, st);
      if (neg_mode) begin
        if (!st[2] || !neg_seen_err) fail("misconfigured sampling was not detected (CRC_ERR expected)");
      end else if (st[2] !== exp_err[0]) begin
        errors = errors + 1;
        $display("%t ERROR [%0s] STATUS.CRC_ERR=%b expected %0d", $time, phase, st[2], exp_err);
      end
      if (st[3] !== 1'b1) fail("RX_EMPTY not set after draining");
      // W1C : clear DONE and CRC_ERR, check cleared
      axil_write(R_STATUS, 32'h6);
      expect_reg(R_STATUS, 32'h6, 32'h0);
      neg_mode = 1'b0;
    end
  endtask

  // ===========================================================================
  // main
  // ===========================================================================
  integer w, cp, dv, n, md, sd;
  reg [31:0] d;
  initial begin
    x_cpol = 0; x_div = 1; x_cshigh = 1; x_dly = 0.0; x_mode = 0; x_dummy = 10; x_nedge = 0;
    t_cs_rise = 0.0; t_rise = 0.0; t_fall = 0.0; t_cs_fall = 0.0;
    #100 aresetn = 1'b1;
    repeat (5) @(posedge aclk);

    // ---- R1 : reset values ---------------------------------------------
    phase = "R1 reset values";
    expect_reg(R_STATUS, 32'hF, 32'h8);              // RX_EMPTY only
    expect_reg(R_CMD,    32'hFFFF_FFFF, 32'h0000_0330);
    expect_reg(R_LEN,    32'hFFFF_FFFF, 32'h0000_0001);
    expect_reg(R_CFG,    32'hFFFF_FFFF, 32'h080A_0001);
    expect_reg(R_RXLVL,  32'hFFFF_FFFF, 32'h0);
    expect_reg(R_CTRL,   32'hFFFF_FFFF, 32'h0);
    expect_reg(6'h3C,    32'hFFFF_FFFF, 32'h0);      // unmapped
    if (cs_n !== 1'b1 || irq !== 1'b0) fail("idle outputs after reset");

    // ---- R2 : register access -------------------------------------------
    phase = "R2 registers";
    axil_write(R_CMD, 32'hFFFF_FFFF);  expect_reg(R_CMD, 32'hFFFF_FFFF, 32'h0000_03FF);
    axil_write(R_LEN, 32'hFFFF_FFFF);  expect_reg(R_LEN, 32'hFFFF_FFFF, 32'h0000_FFFF);
    axil_write(R_CFG, 32'hFFFF_FFFF);  expect_reg(R_CFG, 32'hFFFF_FFFF, 32'hFFFF_F1FF);  // [11:9] reserved
    axil_write(6'h3C, 32'h1234_5678);  expect_reg(6'h3C, 32'hFFFF_FFFF, 32'h0);
    axil_write(R_CTRL, 32'h0);                                       // START=0 : no transfer
    repeat (50) @(posedge aclk);
    if (m_xfers != 0 || cs_n !== 1'b0 && cs_n !== 1'b1) fail("CTRL write without START started a transfer");
    if (m_xfers != 0) fail("CTRL write without START started a transfer");
    axil_write(R_CFG, 32'h080A_0001);                                // back to defaults (CPOL 0)
    repeat (5) @(posedge aclk);

    // ---- T1 : basic -------------------------------------------------------
    phase = "T1 basic";
    xfer(8'h30, 3, 1, 1, 0, 0, 10, 8, MD_NORMAL, 3.0);
    xfer(8'h30, 3, 4, 1, 0, 0, 10, 8, MD_NORMAL, 3.0);

    // ---- T2 : width x CPOL x DIV x LEN sweep ------------------------------
    phase = "T2 sweep";
    for (w = 1; w <= 3; w = w + 1)
      for (cp = 0; cp <= 1; cp = cp + 1)
        for (dv = 1; dv <= 3; dv = dv + 1) begin
          xfer((w == 3) ? 8'h30 : (w == 2) ? 8'h20 : 8'h10, w, 1, dv, cp, 0, 10, 8, MD_NORMAL, 2.0 + dv);
          xfer((w == 3) ? 8'h30 : (w == 2) ? 8'h20 : 8'h10, w, 5, dv, cp, dv - 1, 10, 4, MD_NORMAL, (dv - 1) * 10.0 + 4.0);
        end

    // ---- T3 : sample delay ---------------------------------------------
    // edge aligned : valid when SDLY*T < delay < SCLK period + SDLY*T
    phase = "T3 sample delay";
    xfer(8'h30, 3, 8, 1, 0, 0, 10, 8, MD_NEG,    25.0);   // DIV=1 SDLY=0 : data late -> CRC error
    xfer(8'h30, 3, 8, 1, 0, 1, 10, 8, MD_NORMAL, 25.0);   // DIV=1 SDLY=1 : OK
    xfer(8'h30, 3, 8, 1, 1, 1, 10, 8, MD_NEG,     5.0);   // DIV=1 SDLY=1 : capture too late -> CRC error
    xfer(8'h30, 3, 8, 3, 1, 2, 10, 8, MD_NORMAL, 65.0);   // DIV=3 SDLY=2 : OK (mode 3)
    xfer(8'h20, 2, 3, 4, 0, 3, 10, 8, MD_NORMAL, 45.0);   // DIV=4 SDLY=3
    xfer(8'h10, 1, 2, 1, 0, 0, 10, 8, MD_NORMAL, 19.0);   // DIV=1 SDLY=0, delay just below the period
    xfer(8'h10, 1, 2, 1, 0, 0, 10, 8, MD_NORMAL,  0.5);   // DIV=1 SDLY=0, minimal delay

    // ---- T4 : dummy cycles -------------------------------------------------
    phase = "T4 dummy";
    xfer(8'h30, 3, 2, 1, 0, 0, 1,  8, MD_NORMAL, 3.0);
    xfer(8'h20, 2, 2, 2, 1, 0, 4,  8, MD_NORMAL, 3.0);
    xfer(8'h10, 1, 2, 1, 1, 0, 20, 8, MD_NORMAL, 3.0);

    // ---- T5 : long reads, AXIS backpressure -> SCLK stretching -------------
    phase = "T5 backpressure";
    n = m_stretch;
    tready_mode = 1;
    xfer(8'h30, 3, 100, 1, 0, 0, 10, 8, MD_NORMAL, 3.0);
    tready_mode = 2;
    xfer(8'h30, 3, 300, 1, 1, 0, 10, 8, MD_NORMAL, 3.0);
    xfer(8'h20, 2, 64,  2, 0, 1, 10, 8, MD_NORMAL, 12.0);
    xfer(8'h10, 1, 40,  1, 0, 0, 10, 8, MD_NORMAL, 3.0);
    // FIFO completely full for a while -> stretching guaranteed for any RX_AW
    tready_mode = 3; full_seen = 1'b0; stall_cnt = 0;
    xfer(8'h30, 3, (1 << `RX_AW) + 20, 1, 0, 0, 10, 8, MD_NORMAL, 3.0);
    tready_mode = 3; full_seen = 1'b0; stall_cnt = 0;
    xfer(8'h10, 1, (1 << `RX_AW) + 3, 2, 1, 1, 10, 8, MD_NORMAL, 15.0);
    tready_mode = 0;
    if (m_stretch == n) fail("SCLK was never stretched under backpressure");
    $display("[TB] stretched low phases seen: %0d", m_stretch - n);

    // ---- T6 : error injection ------------------------------------------------
    phase = "T6 errors";
    xfer(8'h30, 3, 4, 1, 0, 0, 10, 8, MD_CRCBAD,  3.0);
    xfer(8'h20, 2, 4, 1, 1, 0, 10, 8, MD_DATABAD, 3.0);
    xfer(8'h10, 1, 1, 1, 0, 0, 10, 8, MD_DATABAD, 3.0);
    xfer(8'h30, 3, 3, 1, 0, 0, 10, 8, MD_UF,      3.0);
    xfer(8'h30, 3, 3, 2, 1, 0, 10, 8, MD_SILENT,  3.0);
    xfer(8'h55, 3, 2, 1, 0, 0, 10, 8, MD_NORMAL,  3.0);   // unknown opcode
    xfer(8'h31, 2, 2, 1, 0, 0, 10, 8, MD_NORMAL,  3.0);   // unknown opcode
    xfer(8'h30, 3, 2, 1, 0, 0, 10, 8, MD_NORMAL,  3.0);   // recovers

    // ---- T7 : zero / out-of-range fields -------------------------------------
    phase = "T7 zero fields";
    xfer(8'h10, 0, 0, 0, 0, 0, 10, 0, MD_NORMAL, 3.0);    // WIDTH 0->SPI, LEN 0->1, DIV 0->1, CSHIGH 0->1

    // ---- T8 : CS# high time and back-to-back ----------------------------------
    phase = "T8 cs high";
    xfer(8'h30, 3, 1, 1, 0, 0, 10, 1,   MD_NORMAL, 3.0);
    xfer(8'h30, 3, 1, 1, 0, 0, 10, 1,   MD_NORMAL, 3.0);
    xfer(8'h30, 3, 1, 1, 0, 0, 10, 40,  MD_NORMAL, 3.0);
    xfer(8'h30, 3, 1, 2, 1, 0, 10, 255, MD_NORMAL, 3.0);

    // ---- T9 : START while BUSY is ignored --------------------------------------
    phase = "T9 start while busy";
    x_width = 4; x_len = 50; x_div = 1; x_cpol = 0; x_dummy = 10; x_cshigh = 8; x_mode = MD_NORMAL; x_dly = 3.0;
    x_nedge = 8 + 10 + 51 * 8;
    c = CRC_INIT;
    for (i = 0; i < 50; i = i + 1) begin mw[i] = $random(seed); c = ref_crc32(c, mw[i]); end
    mw[50] = ~c; m_nw = 51;
    for (i = 0; i < 50; i = i + 1) begin eq[eq_wr % 4096] = {1'b0, i == 49, mw[i]}; eq_wr = eq_wr + 1; end
    axil_write(R_CMD, 32'h330); axil_write(R_LEN, 50); axil_write(R_CFG, 32'h080A_0001);
    n = m_xfers;
    axil_write(R_CTRL, 1);
    repeat (40) @(posedge aclk);
    expect_reg(R_STATUS, 32'h1, 32'h1);                  // BUSY
    axil_write(R_CTRL, 1);                               // ignored
    axil_write(R_LEN, 3);                                // config change while busy: no effect on this read
    st = 0;
    while (!st[1]) axil_read(R_STATUS, st);
    repeat (200) @(posedge aclk);
    if (m_xfers != n + 1) fail("START while BUSY started another transfer");
    while (eq_rd < eq_wr) @(posedge aclk);
    axil_write(R_STATUS, 32'h6);

    // ---- T10 : reset during a transfer -------------------------------------------
    phase = "T10 reset";
    x_width = 4; x_len = 20; x_cpol = 0; x_nedge = 8 + 10 + 21 * 8;
    for (i = 0; i <= 20; i = i + 1) mw[i] = $random(seed);
    m_nw = 21;
    neg_mode = 1'b1;                                     // data of the aborted read is not checked
    axil_write(R_CMD, 32'h330); axil_write(R_LEN, 20); axil_write(R_CFG, 32'h080A_0001);
    axil_write(R_CTRL, 1);
    repeat (60) @(posedge aclk);
    #3 aresetn = 1'b0;
    #1;
    if (cs_n !== 1'b1)       fail("CS# not released by reset");
    if (m_io_oe !== 4'b0000) fail("IO driven during reset");
    if (tvalid !== 1'b0)     fail("TVALID during reset");
    #100 aresetn = 1'b1;
    repeat (5) @(posedge aclk);
    neg_mode = 1'b0;
    expect_reg(R_STATUS, 32'hF, 32'h8);
    expect_reg(R_CFG, 32'hFFFF_FFFF, 32'h080A_0001);
    xfer(8'h30, 3, 3, 1, 0, 0, 10, 8, MD_NORMAL, 3.0);

    // ---- T11 : random regression ---------------------------------------------------
    phase = "T11 random";
    for (n = 0; n < 60; n = n + 1) begin
      w  = 1 + (($random(seed) & 32'h7FFF_FFFF) % 3);
      cp = $random(seed) & 1;
      dv = 1 + (($random(seed) & 32'h7FFF_FFFF) % 4);
      md = (($random(seed) & 7) == 0) ? MD_CRCBAD : MD_NORMAL;
      tready_mode = ($random(seed) & 32'h7FFF_FFFF) % 3;
      sd = ($random(seed) & 32'h7FFF_FFFF) % dv;
      // delay inside the valid window SDLY*T .. 2*DIV*T + SDLY*T
      xfer((w == 3) ? 8'h30 : (w == 2) ? 8'h20 : 8'h10, w,
           1 + (($random(seed) & 32'h7FFF_FFFF) % 40), dv, cp, sd,
           (($random(seed) & 3) == 0) ? 1 + (($random(seed) & 32'h7FFF_FFFF) % 20) : 10,
           1 + (($random(seed) & 32'h7FFF_FFFF) % 16), md,
           sd * 10.0 + 0.5 + (($random(seed) & 32'h7FFF_FFFF) % (dv * 20 - 1)));
    end
    tready_mode = 0;

    $display("transfers=%0d axis_words=%0d tb_errors=%0d", m_xfers, rx_words, errors);
    $finish;
  end

  initial begin
    #(500_000_000);
    $display("ERROR: timeout in phase %0s", phase);
    $finish;
  end

endmodule
