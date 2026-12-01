// -----------------------------------------------------------------------------
// qspim_rx : QSPI read-master receive path (aclk domain)
//
//   - Sample delay : the IO lanes are captured SDLY aclk cycles after the
//                    aclk edge that produced the SCLK rising edge
//                    (SDLY = 0 : captured on that same edge).
//                    Edge aligned: the chunk launched by the slave on rising
//                    edge k-1 is captured on rising edge k. SDLY must keep the
//                    capture before the chunk launched on edge k arrives:
//                    SDLY * T_aclk < round-trip delay (min). Normally 0.
//   - Word assembly: QUAD IO3..0, DUAL IO1..0, SPI IO1; bit31 first.
//   - CRC check    : words 0..LEN-1 are data, word LEN is the CRC-32
//                    (Ethernet/zlib, bytes [31:24] first, == zlib.crc32).
//                    The CRC word itself is not forwarded.
//   - Output       : each data word is held until the next word arrives, so
//                    the last data word can carry TLAST and the CRC result
//                    (TUSER = 1 : CRC mismatch).
//                    FIFO word = {tuser, tlast, tdata[31:0]}
// -----------------------------------------------------------------------------
module qspim_rx (
  input  wire        clk,
  input  wire        rst_n,
  input  wire        xfer_start,
  input  wire [1:0]  width,       // 1:SPI 2:DUAL 3:QUAD (latched)
  input  wire [15:0] len,         // data words (>= 1, latched)
  input  wire [3:0]  sdly,
  input  wire        samp_req,
  input  wire [3:0]  io_i,
  // to RX FIFO
  output wire        wr_en,
  output wire [33:0] wdata,
  output wire        crc_err_set
);

  localparam [31:0] CRC_INIT = 32'hFFFF_FFFF;

  reg [15:0] rq;          // sample request delay line
  reg [3:0]  l_sdly;
  reg [31:0] wsr;         // word shift register
  reg [4:0]  ccnt;        // chunk counter
  reg [16:0] widx;        // index of the word being received
  reg [31:0] crc;
  reg [31:0] pend;        // last data word, waiting for the next word
  reg        pend_v;

  // ---------------- capture ----------------
  wire cap = (l_sdly == 4'd0) ? samp_req : rq[l_sdly - 4'd1];

  wire [4:0] cmax = (width == 2'd3) ? 5'd7 : (width == 2'd2) ? 5'd15 : 5'd31;

  function [31:0] shift_in;
    input [1:0]  w;
    input [31:0] sr;
    input [3:0]  lanes;
    begin
      case (w)
        2'd3:    shift_in = {sr[27:0], lanes};
        2'd2:    shift_in = {sr[29:0], lanes[1:0]};
        default: shift_in = {sr[30:0], lanes[1]};
      endcase
    end
  endfunction

  wire [31:0] wnew      = shift_in(width, wsr, io_i);
  wire        word_done = cap & (ccnt == cmax);
  wire        is_crc    = (widx == {1'b0, len});
  wire        crc_bad   = (wnew != ~crc);
  wire [31:0] crc_next;

  qspim_crc32_d32 u_crc32 (
    .crc_in  (crc),
    .data    (wnew),
    .crc_out (crc_next)
  );

  assign wr_en       = word_done & pend_v;
  assign wdata       = {is_crc & crc_bad, is_crc, pend};
  assign crc_err_set = word_done & is_crc & crc_bad;

  // ---------------- registers ----------------

  // rq
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rq <= 16'd0;
    end else begin
      rq <= {rq[14:0], samp_req};
    end
  end

  // l_sdly
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_sdly <= 4'd0;
    end else if (xfer_start) begin
      l_sdly <= sdly;
    end
  end

  // wsr
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wsr <= 32'd0;
    end else if (cap) begin
      wsr <= wnew;
    end
  end

  // ccnt
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ccnt <= 5'd0;
    end else if (xfer_start | word_done) begin
      ccnt <= 5'd0;
    end else if (cap) begin
      ccnt <= ccnt + 5'd1;
    end
  end

  // widx
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      widx <= 17'd0;
    end else if (xfer_start) begin
      widx <= 17'd0;
    end else if (word_done) begin
      widx <= widx + 17'd1;
    end
  end

  // crc
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      crc <= CRC_INIT;
    end else if (xfer_start) begin
      crc <= CRC_INIT;
    end else if (word_done & ~is_crc) begin
      crc <= crc_next;
    end
  end

  // pend
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pend <= 32'd0;
    end else if (word_done & ~is_crc) begin
      pend <= wnew;
    end
  end

  // pend_v
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pend_v <= 1'b0;
    end else if (xfer_start) begin
      pend_v <= 1'b0;
    end else if (word_done) begin
      pend_v <= ~is_crc;
    end
  end

endmodule
