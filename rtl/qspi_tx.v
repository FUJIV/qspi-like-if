// -----------------------------------------------------------------------------
// qspi_tx : response serializer
//
//   Control runs on the SCLK rising edge; the pad registers run on the
//   SCLK FALLING edge (data/OE change on negedge, master samples on posedge).
//
//   rising  edge N  : take / shift -> next chunk prepared in io_o_p/io_oe_p
//   falling edge N  : io_o/io_oe <= io_o_p/io_oe_p  (drives the pads)
//   rising  edge N+1: master samples it
//
//   take  = start | (data_phase & rem == 0) : load next word on this edge
//   word  = FIFO head, or UNDERFLOW_WORD when the FIFO is empty
//   Output order : bit31 first.  QUAD IO3..0=b31..28, DUAL IO1,0=b31,30,
//                  SPI IO1=b31.
//   The loaded word is popped on the NEXT rising edge (pop_pending), i.e.
//   the edge on which the master samples its first chunk, so the master's
//   last sampling edge never consumes an unread word.
// -----------------------------------------------------------------------------
module qspi_tx #(
  parameter [31:0] UNDERFLOW_WORD = 32'hFFFF_FFFF
) (
  input  wire        sclk,
  input  wire        arst,         // async reset, active high
  input  wire [1:0]  mode,
  input  wire        start,
  input  wire        data_phase,
  // FIFO read port (FWFT: rdata = head word, fifo_pop discards it)
  input  wire [31:0] fifo_rdata,
  input  wire        fifo_empty,
  output wire        fifo_pop,     // pop the FIFO head (FWFT: data is used before pop)
  // pad side (falling-edge registers)
  output reg  [3:0]  io_o,
  output reg  [3:0]  io_oe
);

  `include "qspi_defs.vh"

  reg [31:0] sreg;          // output shift register
  reg [4:0]  rem;           // remaining chunks of current word
  reg        pop_pending;   // pop the loaded word on the next rising edge
  reg [3:0]  io_o_p;        // next pad data   (rising-edge stage)
  reg [3:0]  io_oe_p;       // next pad enable (rising-edge stage)

  function [3:0] lane_out;
    input [1:0]  m;
    input [31:0] w;
    begin
      case (m)
        M_SPI:   lane_out = {2'b00, w[31], 1'b0};
        M_DUAL:  lane_out = {2'b00, w[31:30]};
        M_QUAD:  lane_out = w[31:28];
        default: lane_out = 4'b0000;
      endcase
    end
  endfunction

  function [3:0] lane_oe;
    input [1:0] m;
    begin
      case (m)
        M_SPI:   lane_oe = 4'b0010;
        M_DUAL:  lane_oe = 4'b0011;
        M_QUAD:  lane_oe = 4'b1111;
        default: lane_oe = 4'b0000;
      endcase
    end
  endfunction

  function [31:0] shift_out;
    input [1:0]  m;
    input [31:0] w;
    begin
      case (m)
        M_SPI:   shift_out = {w[30:0], 1'b0};
        M_DUAL:  shift_out = {w[29:0], 2'b00};
        default: shift_out = {w[27:0], 4'b0000};
      endcase
    end
  endfunction

  function [4:0] chunks_m1;
    input [1:0] m;
    begin
      case (m)
        M_SPI:   chunks_m1 = 5'd31;
        M_DUAL:  chunks_m1 = 5'd15;
        default: chunks_m1 = 5'd7;
      endcase
    end
  endfunction

  wire        take  = start | (data_phase & (rem == 5'd0));
  wire        shift = data_phase & ~take;
  wire [31:0] word  = fifo_empty ? UNDERFLOW_WORD : fifo_rdata;

  assign fifo_pop = pop_pending;

  // sreg
  always @(posedge sclk or posedge arst) begin
    if (arst) begin
      sreg <= 32'd0;
    end else if (take) begin
      sreg <= shift_out(mode, word);
    end else if (shift) begin
      sreg <= shift_out(mode, sreg);
    end
  end

  // rem
  always @(posedge sclk or posedge arst) begin
    if (arst) begin
      rem <= 5'd0;
    end else if (take) begin
      rem <= chunks_m1(mode);
    end else if (shift) begin
      rem <= rem - 5'd1;
    end
  end

  // pop_pending
  always @(posedge sclk or posedge arst) begin
    if (arst) begin
      pop_pending <= 1'b0;
    end else begin
      pop_pending <= take & ~fifo_empty;
    end
  end

  // io_o_p (rising-edge stage)
  always @(posedge sclk or posedge arst) begin
    if (arst) begin
      io_o_p <= 4'b0000;
    end else if (take) begin
      io_o_p <= lane_out(mode, word);
    end else if (shift) begin
      io_o_p <= lane_out(mode, sreg);
    end
  end

  // io_oe_p (rising-edge stage)
  always @(posedge sclk or posedge arst) begin
    if (arst) begin
      io_oe_p <= 4'b0000;
    end else if (start) begin
      io_oe_p <= lane_oe(mode);
    end
  end

  // io_o (IOB, falling edge)
  always @(negedge sclk or posedge arst) begin
    if (arst) begin
      io_o <= 4'b0000;
    end else begin
      io_o <= io_o_p;
    end
  end

  // io_oe (IOB, falling edge)
  always @(negedge sclk or posedge arst) begin
    if (arst) begin
      io_oe <= 4'b0000;
    end else begin
      io_oe <= io_oe_p;
    end
  end

endmodule
