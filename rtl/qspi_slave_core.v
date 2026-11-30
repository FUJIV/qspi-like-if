// -----------------------------------------------------------------------------
// qspi_slave_core : SCLK-domain QSPI slave (structural)
//   - generates the SCLK-domain async reset (CS# high | system reset)
//   - qspi_cmd_ctrl : command receive / phase FSM
//   - qspi_tx       : response serializer and FIFO pop control
//
//   Center-aligned output: both master and slave drive data on the SCLK
//   falling edge and sample on the rising edge. SPI mode 0 / 3 supported.
// -----------------------------------------------------------------------------
module qspi_slave_core #(
  parameter        DUMMY_CYCLES   = 10,
  parameter [7:0]  CMD_SPI        = 8'h10,
  parameter [7:0]  CMD_DUAL       = 8'h20,
  parameter [7:0]  CMD_QUAD       = 8'h30,
  parameter [31:0] UNDERFLOW_WORD = 32'hFFFF_FFFF
) (
  input  wire        sclk,
  input  wire        rst_n,      // system reset (async)
  input  wire        cs_n,
  input  wire        io0_i,
  output wire [3:0]  io_o,
  output wire [3:0]  io_oe,
  // FIFO read port (FWFT: rdata = head word, fifo_pop discards it)
  output wire        fifo_pop,     // pop the FIFO head (FWFT: data is used before pop)
  input  wire [31:0] fifo_rdata,
  input  wire        fifo_empty
);

  wire       arst = cs_n | ~rst_n;
  wire [1:0] mode;
  wire       start;
  wire       data_phase;

  qspi_cmd_ctrl #(
    .DUMMY_CYCLES (DUMMY_CYCLES),
    .CMD_SPI      (CMD_SPI),
    .CMD_DUAL     (CMD_DUAL),
    .CMD_QUAD     (CMD_QUAD)
  ) u_cmd (
    .sclk       (sclk),
    .arst       (arst),
    .io0_i      (io0_i),
    .mode       (mode),
    .start      (start),
    .data_phase (data_phase)
  );

  qspi_tx #(
    .UNDERFLOW_WORD (UNDERFLOW_WORD)
  ) u_tx (
    .sclk       (sclk),
    .arst       (arst),
    .mode       (mode),
    .start      (start),
    .data_phase (data_phase),
    .fifo_rdata (fifo_rdata),
    .fifo_empty (fifo_empty),
    .fifo_pop   (fifo_pop),
    .io_o       (io_o),
    .io_oe      (io_oe)
  );

endmodule
