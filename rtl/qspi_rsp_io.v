// -----------------------------------------------------------------------------
// qspi_rsp_io : qspi_rsp with inferred tri-state IO pads (portable inference)
// -----------------------------------------------------------------------------
module qspi_rsp_io #(
  parameter        FIFO_AW        = 6,
  parameter        DUMMY_CYCLES   = 10,
  parameter [7:0]  CMD_SPI        = 8'h10,
  parameter [7:0]  CMD_DUAL       = 8'h20,
  parameter [7:0]  CMD_QUAD       = 8'h30,
  parameter [31:0] UNDERFLOW_WORD = 32'hFFFF_FFFF
) (
  input  wire        aclk,
  input  wire        aresetn,
  input  wire [31:0] s_axis_tdata,
  input  wire        s_axis_tvalid,
  output wire        s_axis_tready,
  input  wire        s_axis_tlast,
  input  wire        qspi_sclk,
  input  wire        qspi_cs_n,
  inout  wire [3:0]  qspi_io
);

  wire [3:0] io_o, io_oe;

  qspi_rsp #(
    .FIFO_AW        (FIFO_AW),
    .DUMMY_CYCLES   (DUMMY_CYCLES),
    .CMD_SPI        (CMD_SPI),
    .CMD_DUAL       (CMD_DUAL),
    .CMD_QUAD       (CMD_QUAD),
    .UNDERFLOW_WORD (UNDERFLOW_WORD)
  ) u_rsp (
    .aclk          (aclk),
    .aresetn       (aresetn),
    .s_axis_tdata  (s_axis_tdata),
    .s_axis_tvalid (s_axis_tvalid),
    .s_axis_tready (s_axis_tready),
    .s_axis_tlast  (s_axis_tlast),
    .qspi_sclk     (qspi_sclk),
    .qspi_cs_n     (qspi_cs_n),
    .qspi_io_i     (qspi_io),
    .qspi_io_o     (io_o),
    .qspi_io_oe    (io_oe)
  );

  genvar g;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_io
      assign qspi_io[g] = io_oe[g] ? io_o[g] : 1'bz;
    end
  endgenerate

endmodule
