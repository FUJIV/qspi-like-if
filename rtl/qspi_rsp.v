// -----------------------------------------------------------------------------
// qspi_rsp : QSPI read-response slave with AXI4-Stream input and CRC-32 append
//   IO is exported as separate i/o/oe signals (portable).  See qspi_rsp_io
//   for a wrapper with inferred tri-state pads.
//
//   Parameters
//     FIFO_AW        : buffer depth = 2**FIFO_AW words (>=2, default 64 words)
//     DUMMY_CYCLES   : SCLK cycles between last command bit and first data
//     UNDERFLOW_WORD : word sent when the buffer is empty
// -----------------------------------------------------------------------------
module qspi_rsp #(
  parameter        FIFO_AW        = 6,
  parameter        DUMMY_CYCLES   = 10,
  parameter [7:0]  CMD_SPI        = 8'h10,
  parameter [7:0]  CMD_DUAL       = 8'h20,
  parameter [7:0]  CMD_QUAD       = 8'h30,
  parameter [31:0] UNDERFLOW_WORD = 32'hFFFF_FFFF
) (
  // system / AXI4-Stream
  input  wire        aclk,
  input  wire        aresetn,          // async assert, active low
  input  wire [31:0] s_axis_tdata,
  input  wire        s_axis_tvalid,
  output wire        s_axis_tready,
  input  wire        s_axis_tlast,     // EoP
  // QSPI
  input  wire        qspi_sclk,
  input  wire        qspi_cs_n,
  input  wire [3:0]  qspi_io_i,
  output wire [3:0]  qspi_io_o,
  output wire [3:0]  qspi_io_oe
);

  wire        arst_n_sync;
  wire        fifo_wr_en;
  wire [31:0] fifo_wdata;
  wire        fifo_full;
  wire        fifo_pop;
  wire [31:0] fifo_rdata;
  wire        fifo_empty;

  // for verification visibility
  wire        fifo_wr_fire = fifo_wr_en & ~fifo_full;

  rst_sync u_rst_sync (
    .clk    (aclk),
    .arst_n (aresetn),
    .srst_n (arst_n_sync)
  );

  axis_crc32_append u_crc (
    .clk           (aclk),
    .rst_n         (arst_n_sync),
    .s_axis_tdata  (s_axis_tdata),
    .s_axis_tvalid (s_axis_tvalid),
    .s_axis_tready (s_axis_tready),
    .s_axis_tlast  (s_axis_tlast),
    .fifo_wr_en    (fifo_wr_en),
    .fifo_wdata    (fifo_wdata),
    .fifo_full     (fifo_full)
  );

  async_fifo #(
    .DW (32),
    .AW (FIFO_AW)
  ) u_fifo (
    .wclk   (aclk),
    .wrst_n (arst_n_sync),
    .wr_en  (fifo_wr_en),
    .wdata  (fifo_wdata),
    .wfull  (fifo_full),
    .rclk   (qspi_sclk),
    .rrst_n (aresetn),
    .rd_pop (fifo_pop),
    .rdata  (fifo_rdata),
    .rempty (fifo_empty)
  );

  qspi_slave_core #(
    .DUMMY_CYCLES   (DUMMY_CYCLES),
    .CMD_SPI        (CMD_SPI),
    .CMD_DUAL       (CMD_DUAL),
    .CMD_QUAD       (CMD_QUAD),
    .UNDERFLOW_WORD (UNDERFLOW_WORD)
  ) u_core (
    .sclk       (qspi_sclk),
    .rst_n      (aresetn),
    .cs_n       (qspi_cs_n),
    .io0_i      (qspi_io_i[0]),
    .io_o       (qspi_io_o),
    .io_oe      (qspi_io_oe),
    .fifo_pop   (fifo_pop),
    .fifo_rdata (fifo_rdata),
    .fifo_empty (fifo_empty)
  );

endmodule
