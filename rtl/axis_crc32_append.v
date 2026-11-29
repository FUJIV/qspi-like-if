// -----------------------------------------------------------------------------
// axis_crc32_append
//   AXI4-Stream (32bit, TLAST=EoP) -> FIFO write port.
//   Passes every word through and inserts one CRC-32 word after each TLAST.
//
//   CRC definition (Ethernet / zlib compatible):
//     init 0xFFFFFFFF, final XOR 0xFFFFFFFF (update logic in crc32_d32)
//     Output word : CRC value as-is (== zlib.crc32(bytes))
//                   -> transmitted on QSPI from bit 31.
//   A packet starts at the first word after reset or after a TLAST word.
// -----------------------------------------------------------------------------
module axis_crc32_append (
  input  wire        clk,
  input  wire        rst_n,       // synchronous-deassert reset
  // AXI4-Stream slave
  input  wire [31:0] s_axis_tdata,
  input  wire        s_axis_tvalid,
  output wire        s_axis_tready,
  input  wire        s_axis_tlast,
  // FIFO write port
  output wire        fifo_wr_en,
  output wire [31:0] fifo_wdata,
  input  wire        fifo_full
);

  localparam        ST_DATA  = 1'b0;
  localparam        ST_CRC   = 1'b1;
  localparam [31:0] CRC_INIT = 32'hFFFF_FFFF;

  reg        state;
  reg [31:0] crc;
  wire [31:0] crc_next;

  wire in_fire  = s_axis_tvalid & s_axis_tready;
  wire crc_fire = (state == ST_CRC) & ~fifo_full;

  // rst_n gating: never accept data (or write the FIFO) while in reset
  assign s_axis_tready = rst_n & (state == ST_DATA) & ~fifo_full;
  assign fifo_wr_en    = rst_n & ((state == ST_DATA) ? (s_axis_tvalid & ~fifo_full) : ~fifo_full);
  assign fifo_wdata    = (state == ST_DATA) ? s_axis_tdata : ~crc;

  crc32_d32 u_crc32 (
    .crc_in  (crc),
    .data    (s_axis_tdata),
    .crc_out (crc_next)
  );

  // state
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= ST_DATA;
    end else if (in_fire & s_axis_tlast) begin
      state <= ST_CRC;
    end else if (crc_fire) begin
      state <= ST_DATA;
    end
  end

  // crc
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      crc <= CRC_INIT;
    end else if (in_fire) begin
      crc <= crc_next;
    end else if (crc_fire) begin
      crc <= CRC_INIT;
    end
  end

endmodule
