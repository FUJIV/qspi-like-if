// -----------------------------------------------------------------------------
// qspi_rd_master : QSPI read master (counterpart of qspi_rsp)
//
//   - AXI4-Lite registers (see qspim_axil_regs) : start / status / config
//   - Read transaction : CS# low, 8-bit command on IO0 (MSB first), DUMMY
//     cycles, then (LEN + 1) words on 1/2/4 lanes (last word = CRC-32)
//   - Edge aligned : master and slave drive on SCLK rising edges and sample
//     on the next rising edge (+ optional sample delay on the master)
//   - SCLK = aclk / (2 * DIV); SPI mode 0 / 3 (CFG.CPOL)
//   - Received data words are output on AXI4-Stream; TLAST on the last data
//     word, TUSER[0] = CRC mismatch (valid with TLAST). The CRC word is not
//     output.
//   - When the RX FIFO is (almost) full the SCLK is stretched before the next
//     data-sampling rising edge, so no data is ever dropped.
//   - Single clock (aclk); IO is exported as separate i/o/oe signals.
// -----------------------------------------------------------------------------
module qspi_rd_master #(
  parameter RX_AW = 4               // RX FIFO depth = 2**RX_AW words (>= 2)
) (
  input  wire        aclk,
  input  wire        aresetn,        // async assert, active low
  // AXI4-Lite slave
  input  wire [5:0]  s_axil_awaddr,
  input  wire        s_axil_awvalid,
  output wire        s_axil_awready,
  input  wire [31:0] s_axil_wdata,
  input  wire [3:0]  s_axil_wstrb,
  input  wire        s_axil_wvalid,
  output wire        s_axil_wready,
  output wire [1:0]  s_axil_bresp,
  output wire        s_axil_bvalid,
  input  wire        s_axil_bready,
  input  wire [5:0]  s_axil_araddr,
  input  wire        s_axil_arvalid,
  output wire        s_axil_arready,
  output wire [31:0] s_axil_rdata,
  output wire [1:0]  s_axil_rresp,
  output wire        s_axil_rvalid,
  input  wire        s_axil_rready,
  // AXI4-Stream master (received data)
  output wire [31:0] m_axis_tdata,
  output wire        m_axis_tvalid,
  input  wire        m_axis_tready,
  output wire        m_axis_tlast,
  output wire [0:0]  m_axis_tuser,   // CRC mismatch (with TLAST)
  // QSPI
  output wire        qspi_sclk,
  output wire        qspi_cs_n,
  input  wire [3:0]  qspi_io_i,
  output wire [3:0]  qspi_io_o,
  output wire [3:0]  qspi_io_oe,
  // interrupt (= STATUS.DONE)
  output wire        irq
);

  wire        rst_n;

  wire        start;
  wire [7:0]  cfg_opcode;
  wire [1:0]  cfg_width;
  wire [15:0] cfg_len;
  wire [7:0]  cfg_div;
  wire        cfg_cpol;
  wire [3:0]  cfg_sdly;
  wire [7:0]  cfg_dummy;
  wire [7:0]  cfg_cshigh;

  wire        busy;
  wire        done;
  wire        samp_req;
  wire        xfer_start;
  wire [1:0]  l_width;
  wire [15:0] l_len;
  wire        io0_o;
  wire        io0_oe;

  wire        rx_wr_en;
  wire [33:0] rx_wdata;
  wire        rx_full;
  wire        crc_err_set;
  wire [33:0] rx_rdata;
  wire        rx_empty;
  wire [RX_AW:0] rx_level;
  wire        rx_room = (rx_level <= ((1 << RX_AW) - 2));

  assign qspi_io_o  = {3'b000, io0_o};
  assign qspi_io_oe = {3'b000, io0_oe};

  assign m_axis_tvalid = ~rx_empty;
  assign m_axis_tdata  = rx_rdata[31:0];
  assign m_axis_tlast  = rx_rdata[32];
  assign m_axis_tuser  = rx_rdata[33];

  qspim_rst_sync u_rst_sync (
    .clk    (aclk),
    .arst_n (aresetn),
    .srst_n (rst_n)
  );

  qspim_axil_regs #(
    .LVL_W (RX_AW + 1)
  ) u_regs (
    .clk            (aclk),
    .rst_n          (rst_n),
    .s_axil_awaddr  (s_axil_awaddr),
    .s_axil_awvalid (s_axil_awvalid),
    .s_axil_awready (s_axil_awready),
    .s_axil_wdata   (s_axil_wdata),
    .s_axil_wstrb   (s_axil_wstrb),
    .s_axil_wvalid  (s_axil_wvalid),
    .s_axil_wready  (s_axil_wready),
    .s_axil_bresp   (s_axil_bresp),
    .s_axil_bvalid  (s_axil_bvalid),
    .s_axil_bready  (s_axil_bready),
    .s_axil_araddr  (s_axil_araddr),
    .s_axil_arvalid (s_axil_arvalid),
    .s_axil_arready (s_axil_arready),
    .s_axil_rdata   (s_axil_rdata),
    .s_axil_rresp   (s_axil_rresp),
    .s_axil_rvalid  (s_axil_rvalid),
    .s_axil_rready  (s_axil_rready),
    .start          (start),
    .cfg_opcode     (cfg_opcode),
    .cfg_width      (cfg_width),
    .cfg_len        (cfg_len),
    .cfg_div        (cfg_div),
    .cfg_cpol       (cfg_cpol),
    .cfg_sdly       (cfg_sdly),
    .cfg_dummy      (cfg_dummy),
    .cfg_cshigh     (cfg_cshigh),
    .busy           (busy),
    .done_set       (done),
    .crc_err_set    (crc_err_set),
    .rx_empty       (rx_empty),
    .rx_level       (rx_level),
    .irq            (irq)
  );

  qspim_seq u_seq (
    .clk        (aclk),
    .rst_n      (rst_n),
    .start      (start),
    .cfg_opcode (cfg_opcode),
    .cfg_width  (cfg_width),
    .cfg_len    (cfg_len),
    .cfg_div    (cfg_div),
    .cfg_cpol   (cfg_cpol),
    .cfg_dummy  (cfg_dummy),
    .cfg_cshigh (cfg_cshigh),
    .rx_room    (rx_room),
    .samp_req   (samp_req),
    .xfer_start (xfer_start),
    .l_width    (l_width),
    .l_len      (l_len),
    .busy       (busy),
    .done       (done),
    .sclk       (qspi_sclk),
    .cs_n       (qspi_cs_n),
    .io0_o      (io0_o),
    .io0_oe     (io0_oe)
  );

  qspim_rx u_rx (
    .clk         (aclk),
    .rst_n       (rst_n),
    .xfer_start  (xfer_start),
    .width       (l_width),
    .len         (l_len),
    .sdly        (cfg_sdly),
    .samp_req    (samp_req),
    .io_i        (qspi_io_i),
    .wr_en       (rx_wr_en),
    .wdata       (rx_wdata),
    .crc_err_set (crc_err_set)
  );

  qspim_sync_fifo #(
    .DW (34),
    .AW (RX_AW)
  ) u_rxfifo (
    .clk   (aclk),
    .rst_n (rst_n),
    .wr_en (rx_wr_en),
    .wdata (rx_wdata),
    .full  (rx_full),
    .rd_en (m_axis_tready),
    .rdata (rx_rdata),
    .empty (rx_empty),
    .level (rx_level)
  );

endmodule
