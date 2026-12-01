`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_integ : integration test, qspi_rd_master (master) <-> qspi_rsp (slave)
//
//   AXIS source -> [slave qspi_rsp] ==QSPI bus (board delays)== [master
//   qspi_rd_master] -> AXIS sink. The master is driven through AXI4-Lite.
//
//   Board model : SCLK / CS# master->slave delayed by BD_CLK,
//                 IO lines delayed by BD_DAT in each direction,
//                 pull-ups at both ends, contention checked at both ends.
//   Edge aligned: both sides launch on the SCLK rising edge and capture on
//                 the next one. With zero internal delays the slave command
//                 capture needs BD_DAT > BD_CLK (hold); a configuration with
//                 BD_DAT < BD_CLK is run as a negative test (must fail).
//                 The master sample delay is chosen inside the valid window
//                 SDLY*T < BD_CLK + BD_DAT < 2*DIV*T + SDLY*T.
//   Clocks      : master aclk 100 MHz, slave aclk ~100.3 MHz (asynchronous).
//
//   Build-time options (-D...):
//     FIFO_AW (slave buffer, default 6), DUMMY (slave and master, default 10),
//     RX_AW (master RX FIFO, default 4), BD_CLK / BD_DAT [ns] (default 1.0 / 1.5),
//     DIV_MIN (smallest SCLK divider used, default 1), SEED
//   Run-time : +dump [+dumpfile=x.vcd]
// -----------------------------------------------------------------------------
`ifndef FIFO_AW
  `define FIFO_AW 6
`endif
`ifndef DUMMY
  `define DUMMY 10
`endif
`ifndef RX_AW
  `define RX_AW 4
`endif
`ifndef BD_CLK
  `define BD_CLK 1.0
`endif
`ifndef BD_DAT
  `define BD_DAT 1.5
`endif
`ifndef DIV_MIN
  `define DIV_MIN 1
`endif
`ifndef SEED
  `define SEED 1
`endif

module tb_integ;

  localparam [31:0] CRC_INIT = 32'hFFFF_FFFF;
  localparam        SDEPTH   = 1 << `FIFO_AW;
  localparam        DUMMY    = `DUMMY;
  localparam real   BD_CLK   = `BD_CLK;
  localparam real   BD_DAT   = `BD_DAT;
  // largest valid master sample delay (1 ns margin): SDLY*10 ns <= round trip - 1 ns
  localparam integer SDLY_MAX = (BD_CLK + BD_DAT >= 11.0) ? $rtoi((BD_CLK + BD_DAT - 1.0) / 10.0) : 0;

  // ===========================================================================
  // clocks / resets
  // ===========================================================================
  reg m_aclk = 1'b0;
  always #5.0 m_aclk = ~m_aclk;           // master 100 MHz
  reg s_aclk = 1'b0;
  initial begin
    #2.3;
    forever #4.985 s_aclk = ~s_aclk;      // slave ~100.3 MHz, different phase
  end
  reg aresetn = 1'b0;

  // ===========================================================================
  // master
  // ===========================================================================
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

  wire [31:0] m_tdata;
  wire        m_tvalid;
  reg         m_tready = 1'b1;
  wire        m_tlast;
  wire [0:0]  m_tuser;
  wire        irq;

  wire        sclk_m;
  wire        cs_n_m;
  wire [3:0]  m_o, m_oe;
  wire [3:0]  io_m;                       // bus as seen at the master pins

  qspi_rd_master #(.RX_AW(`RX_AW)) u_master (
    .aclk           (m_aclk),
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
    .m_axis_tdata   (m_tdata),
    .m_axis_tvalid  (m_tvalid),
    .m_axis_tready  (m_tready),
    .m_axis_tlast   (m_tlast),
    .m_axis_tuser   (m_tuser),
    .qspi_sclk      (sclk_m),
    .qspi_cs_n      (cs_n_m),
    .qspi_io_i      (io_m),
    .qspi_io_o      (m_o),
    .qspi_io_oe     (m_oe),
    .irq            (irq)
  );

  // ===========================================================================
  // slave
  // ===========================================================================
  reg  [31:0] s_tdata  = 32'd0;
  reg         s_tvalid = 1'b0;
  reg         s_tlast  = 1'b0;
  wire        s_tready;
  wire        sclk_s;
  wire        cs_n_s;
  wire [3:0]  s_o, s_oe;
  wire [3:0]  io_s;                       // bus as seen at the slave pins

  qspi_rsp #(
    .FIFO_AW      (`FIFO_AW),
    .DUMMY_CYCLES (`DUMMY)
  ) u_slave (
    .aclk          (s_aclk),
    .aresetn       (aresetn),
    .s_axis_tdata  (s_tdata),
    .s_axis_tvalid (s_tvalid),
    .s_axis_tready (s_tready),
    .s_axis_tlast  (s_tlast),
    .qspi_sclk     (sclk_s),
    .qspi_cs_n     (cs_n_s),
    .qspi_io_i     (io_s),
    .qspi_io_o     (s_o),
    .qspi_io_oe    (s_oe)
  );

  // ===========================================================================
  // board model
  // ===========================================================================
  assign #(BD_CLK) sclk_s = sclk_m;
  assign #(BD_CLK) cs_n_s = cs_n_m;

  wire [3:0] m_drv, s_drv, m_drv_at_s, s_drv_at_m;
  genvar g;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_bus
      assign m_drv[g] = m_oe[g] ? m_o[g] : 1'bz;
      assign s_drv[g] = s_oe[g] ? s_o[g] : 1'bz;
      assign #(BD_DAT) m_drv_at_s[g] = m_drv[g];
      assign #(BD_DAT) s_drv_at_m[g] = s_drv[g];
      assign io_m[g] = m_drv[g];
      assign io_m[g] = s_drv_at_m[g];
      assign io_s[g] = s_drv[g];
      assign io_s[g] = m_drv_at_s[g];
      pullup (io_m[g]);
      pullup (io_s[g]);
    end
  endgenerate

  // ===========================================================================
  // bookkeeping
  // ===========================================================================
  integer errors = 0;
  // stop early once the run is clearly broken (e.g. the negative hold test,
  // where the slave never answers and the AXIS source would block forever)
  always @(errors) begin
    if (errors >= 50) begin
      $display("too many errors, stopping : tb_errors=%0d", errors);
      $finish;
    end
  end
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
      if (!$value$plusargs("dumpfile=%s", dumpfile)) dumpfile = "tb_integ.vcd";
      $dumpfile(dumpfile);
      $dumpvars(0, tb_integ);
    end
  end

  // contention at either end
  integer li;
  always @(m_drv or s_drv or m_drv_at_s or s_drv_at_m) begin
    if (aresetn) for (li = 0; li < 4; li = li + 1) begin
      if (m_drv[li] !== 1'bz && s_drv_at_m[li] !== 1'bz) fail("bus contention at the master pins");
      if (s_drv[li] !== 1'bz && m_drv_at_s[li] !== 1'bz) fail("bus contention at the slave pins");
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

  // slave FIFO occupancy as seen by the TB (pacing only)
  integer s_written  = 0;
  integer s_consumed = 0;
  always @(posedge s_aclk) if (u_slave.fifo_wr_fire) s_written = s_written + 1;

  // ===========================================================================
  // AXIS source (slave side)
  // ===========================================================================
  reg [31:0] pk [0:4095];                 // data words of the packets, in order
  integer    pk_wr = 0;
  integer    src_gap = 1;                 // 1: random idle cycles

  task axis_send_packet;                  // n random words, TLAST on the last
    input integer n;
    integer i;
    begin
      @(posedge s_aclk);
      for (i = 0; i < n; i = i + 1) begin
        while (src_gap && (($random(seed) & 3) == 0)) begin
          s_tvalid <= 1'b0;
          @(posedge s_aclk);
        end
        s_tvalid <= 1'b1;
        s_tdata  <= $random(seed);
        s_tlast  <= (i == n - 1);
        @(posedge s_aclk);
        while (s_tready !== 1'b1) @(posedge s_aclk);
        pk[pk_wr % 4096] = s_tdata;
        pk_wr = pk_wr + 1;
      end
      s_tvalid <= 1'b0;
      s_tlast  <= 1'b0;
    end
  endtask

  // ===========================================================================
  // AXI4-Lite BFM (master)
  // ===========================================================================
  task axil_write;
    input [5:0]  a;
    input [31:0] d;
    begin
      @(posedge m_aclk);
      awvalid <= 1'b1; awaddr <= a;
      wvalid  <= 1'b1; wdata  <= d;
      @(posedge m_aclk);
      while (!(awready && wready)) @(posedge m_aclk);
      awvalid <= 1'b0;
      wvalid  <= 1'b0;
      bready  <= 1'b1;
      @(posedge m_aclk);
      while (!bvalid) @(posedge m_aclk);
      bready  <= 1'b0;
    end
  endtask

  task axil_read;
    input  [5:0]  a;
    output [31:0] d;
    begin
      @(posedge m_aclk);
      arvalid <= 1'b1; araddr <= a;
      @(posedge m_aclk);
      while (!arready) @(posedge m_aclk);
      arvalid <= 1'b0;
      rready  <= 1'b1;
      @(posedge m_aclk);
      while (!rvalid) @(posedge m_aclk);
      d = rdata;
      rready <= 1'b0;
    end
  endtask

  // ===========================================================================
  // AXIS sink (master side) + expected queue
  // ===========================================================================
  // expected words: {tuser, tlast} and the source index into pk[] (-1 = all ones).
  // The value is looked up when the word arrives, because for packets longer
  // than the slave buffer the read starts before the whole packet was sent.
  reg [1:0]  eq [0:4095];
  integer    eq_src [0:4095];
  reg [31:0] exp_d;
  integer    eq_wr = 0;
  integer    eq_rd = 0;
  reg        nocheck = 1'b0;
  reg        nc_err  = 1'b0;
  integer    tready_mode = 0;
  integer    stall_cnt = 0;
  integer    rx_words = 0;

  always @(posedge m_aclk) begin
    if (m_tvalid && m_tready) begin
      rx_words = rx_words + 1;
      if (nocheck) begin
        if (m_tlast && m_tuser[0]) nc_err = 1'b1;
      end else if (eq_rd >= eq_wr) begin
        fail("unexpected AXIS word at the master");
      end else begin
        exp_d = (eq_src[eq_rd % 4096] < 0) ? 32'hFFFF_FFFF : pk[eq_src[eq_rd % 4096] % 4096];
        if ({m_tuser, m_tlast, m_tdata} !== {eq[eq_rd % 4096], exp_d}) begin
          errors = errors + 1;
          $display("%t ERROR [%0s] got {u%b l%b %h} exp {u%b l%b %h} (idx %0d)", $time, phase,
                   m_tuser, m_tlast, m_tdata, eq[eq_rd % 4096][1], eq[eq_rd % 4096][0], exp_d, eq_rd);
        end
        eq_rd = eq_rd + 1;
      end
    end
  end

  always @(posedge m_aclk) begin
    case (tready_mode)
      0: m_tready <= 1'b1;
      1: m_tready <= $random(seed) & 1;
      default: begin
        if (stall_cnt > 0) begin
          stall_cnt = stall_cnt - 1;
          m_tready <= 1'b0;
        end else if (($random(seed) & 63) == 0) begin
          stall_cnt = 50 + ($random(seed) & 255);
          m_tready <= 1'b0;
        end else begin
          m_tready <= 1'b1;
        end
      end
    endcase
  end

  // ===========================================================================
  // master read
  // ===========================================================================
  localparam [5:0] R_CTRL = 6'h00, R_STATUS = 6'h04, R_CMD = 6'h08, R_LEN = 6'h0C, R_CFG = 6'h10;
  localparam K_DATA = 0;   // expect the next packet from pk[]
  localparam K_ONES = 1;   // expect all-ones (underflow / no response), CRC error
  localparam K_NONE = 2;   // data not checked, CRC error expected

  integer pk_rd = 0;                       // next packet word to be read
  reg [31:0] st;
  integer to;

  task master_read;
    input [7:0] opcode;
    input integer width;                   // CMD.WIDTH (1..3)
    input integer len;
    input integer div;
    input integer cpol;
    input integer sdly;
    input integer dummy;
    input integer kind;
    input integer consumes;                // words the slave pops (for pacing)
    integer i, exp_err;
    reg [31:0] c;
    begin
      exp_err = 1;
      nocheck = (kind == K_NONE);
      nc_err  = 1'b0;
      if (kind == K_DATA) begin
        c = CRC_INIT;
        for (i = 0; i < len; i = i + 1) begin
          eq[eq_wr % 4096]     = {1'b0, i == len - 1};
          eq_src[eq_wr % 4096] = pk_rd + i;
          eq_wr = eq_wr + 1;
        end
        pk_rd = pk_rd + len;
        exp_err = 0;
      end else if (kind == K_ONES) begin
        c = CRC_INIT;
        for (i = 0; i < len; i = i + 1) c = ref_crc32(c, 32'hFFFF_FFFF);
        exp_err = (~c != 32'hFFFF_FFFF);
        for (i = 0; i < len; i = i + 1) begin
          eq[eq_wr % 4096]     = {(i == len - 1) && exp_err, i == len - 1};
          eq_src[eq_wr % 4096] = -1;
          eq_wr = eq_wr + 1;
        end
      end
      axil_write(R_CMD, {22'd0, width[1:0], opcode});
      axil_write(R_LEN, len);
      axil_write(R_CFG, {8'd8, dummy[7:0], sdly[3:0], 3'd0, cpol[0], div[7:0]});
      axil_write(R_CTRL, 32'd1);
      st = 32'd0; to = 0;
      while (!st[1]) begin
        axil_read(R_STATUS, st);
        to = to + 1;
        if (to > 200000) begin fail("timeout waiting for DONE"); $finish; end
      end
      to = 0;
      while (m_tvalid || (!nocheck && eq_rd < eq_wr)) begin
        @(posedge m_aclk);
        to = to + 1;
        if (to > 200000) begin fail("timeout draining master AXIS"); $finish; end
      end
      axil_read(R_STATUS, st);
      if (nocheck) begin
        if (!st[2] || !nc_err) fail("CRC error expected but not reported");
      end else if (st[2] !== exp_err[0]) begin
        errors = errors + 1;
        $display("%t ERROR [%0s] CRC_ERR=%b expected %0d", $time, phase, st[2], exp_err);
      end
      axil_write(R_STATUS, 32'h6);
      s_consumed = s_consumed + consumes;
      nocheck = 1'b0;
    end
  endtask

  // random master sample delay inside the valid window
  function integer pick_sdly;
    input integer dummy_arg;
    begin
      pick_sdly = ($random(seed) & 32'h7FFF_FFFF) % (SDLY_MAX + 1);
    end
  endfunction

  // send a packet to the slave and read it back through the master
  task roundtrip;
    input integer width;                   // 1..3
    input integer len;
    input integer div;
    input integer cpol;
    input integer sdly;
    begin
      if (len + 1 <= SDEPTH) begin
        axis_send_packet(len);
        wait ((s_written - s_consumed) >= len + 1);
        master_read((width == 3) ? 8'h30 : (width == 2) ? 8'h20 : 8'h10, width, len, div, cpol, sdly,
                    DUMMY, K_DATA, len + 1);
      end else begin
        // longer than the slave buffer: start reading once the buffer is full,
        // the source keeps up because AXIS is much faster than QSPI
        fork
          axis_send_packet(len);
          begin
            wait ((s_written - s_consumed) >= SDEPTH);
            master_read((width == 3) ? 8'h30 : (width == 2) ? 8'h20 : 8'h10, width, len, div, cpol, sdly,
                        DUMMY, K_DATA, len + 1);
          end
        join
      end
    end
  endtask

  // ===========================================================================
  // main
  // ===========================================================================
  integer n, w, cp, dv, ln;
  initial begin
    $display("[TB] slave FIFO=%0d DUMMY=%0d master RX_AW=%0d BD_CLK=%0.1f BD_DAT=%0.1f DIV_MIN=%0d SDLY_MAX=%0d",
             SDEPTH, DUMMY, `RX_AW, BD_CLK, BD_DAT, `DIV_MIN, SDLY_MAX);
    #100 aresetn = 1'b1;
    #300;

    // ---- I1 : quad, mode 0, 50 MHz ---------------------------------------
    phase = "I1 quad";
    for (n = 0; n < 10; n = n + 1) roundtrip(3, 4, `DIV_MIN, 0, 0);

    // ---- I2 : all widths x CPOL x DIV ---------------------------------------
    phase = "I2 sweep";
    for (w = 1; w <= 3; w = w + 1)
      for (cp = 0; cp <= 1; cp = cp + 1)
        for (dv = `DIV_MIN; dv <= `DIV_MIN + 2; dv = dv + 1)
          roundtrip(w, 1 + (($random(seed) & 32'h7FFF_FFFF) % 6), dv, cp, pick_sdly(0));

    // ---- I3 : long packets, backpressure on both sides -------------------
    phase = "I3 long";
    tready_mode = 1;
    roundtrip(3, 100, `DIV_MIN, 0, 0);
    tready_mode = 2;
    roundtrip(3, 200, `DIV_MIN, 1, 0);
    roundtrip(2, 80,  `DIV_MIN + 1, 0, SDLY_MAX);
    tready_mode = 0;

    // ---- I4 : underflow (slave buffer empty) -------------------------------
    phase = "I4 underflow";
    master_read(8'h30, 3, 3, `DIV_MIN, 0, 0, DUMMY, K_ONES, 0);
    master_read(8'h10, 1, 1, `DIV_MIN, 1, 0, DUMMY, K_ONES, 0);
    roundtrip(3, 4, `DIV_MIN, 0, 0);                            // still aligned

    // ---- I5 : unknown opcode -> slave silent, nothing consumed ------------
    phase = "I5 unknown opcode";
    axis_send_packet(5);
    wait ((s_written - s_consumed) >= 6);
    master_read(8'h55, 3, 5, `DIV_MIN, 0, 0, DUMMY, K_ONES, 0);
    master_read(8'h30, 3, 5, `DIV_MIN, 0, 0, DUMMY, K_DATA, 6); // packet is intact

    // ---- I6 : master dummy one cycle short -> CRC error, still aligned ----
    phase = "I6 dummy mismatch";
    axis_send_packet(4);
    wait ((s_written - s_consumed) >= 5);
    master_read(8'h30, 3, 4, `DIV_MIN, 0, 0, DUMMY - 1, K_NONE, 5);
    pk_rd = pk_rd + 4;                                          // that packet is gone
    roundtrip(3, 4, `DIV_MIN, 1, 0);

    // ---- I7 : random --------------------------------------------------------
    phase = "I7 random";
    for (n = 0; n < 40; n = n + 1) begin
      w  = 1 + (($random(seed) & 32'h7FFF_FFFF) % 3);
      cp = $random(seed) & 1;
      dv = `DIV_MIN + (($random(seed) & 32'h7FFF_FFFF) % 3);
      ln = 1 + (($random(seed) & 32'h7FFF_FFFF) % (SDEPTH + 20));
      tready_mode = ($random(seed) & 32'h7FFF_FFFF) % 3;
      src_gap = $random(seed) & 1;
      roundtrip(w, ln, dv, cp, pick_sdly(0));
    end
    tready_mode = 0;
    src_gap = 1;

    // ---- I8 : drained ----------------------------------------------------------
    phase = "I8 final";
    master_read(8'h20, 2, 2, `DIV_MIN, 0, 0, DUMMY, K_ONES, 0);
    if (s_written != s_consumed) begin
      errors = errors + 1;
      $display("%t ERROR [%0s] slave buffer not drained (%0d words)", $time, phase, s_written - s_consumed);
    end

    $display("packet_words=%0d master_axis_words=%0d tb_errors=%0d", pk_wr, rx_words, errors);
    $finish;
  end

  initial begin
    #(2_000_000_000);
    $display("ERROR: timeout in phase %0s", phase);
    $finish;
  end

endmodule
