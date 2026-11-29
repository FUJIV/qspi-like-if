// -----------------------------------------------------------------------------
// qspi_cmd_ctrl : command receive / phase control  (SCLK rising edge only)
//
//   ST_CMD    : rising edges 1..8, shift in IO0 (MSB first)
//   ST_DUMMY  : rising edges 9..(8+DUMMY_CYCLES)
//   ST_DATA   : data phase (entered on the last dummy edge, start = 1)
//   ST_IGNORE : unknown command, no response until CS# goes high
//
//   arst (= CS# high | system reset) returns the FSM to ST_CMD.
//   start is a combinational pulse, valid on the last dummy edge.
//   Requirements: DUMMY_CYCLES >= 1.
// -----------------------------------------------------------------------------
module qspi_cmd_ctrl #(
  parameter       DUMMY_CYCLES = 10,
  parameter [7:0] CMD_SPI      = 8'h10,
  parameter [7:0] CMD_DUAL     = 8'h20,
  parameter [7:0] CMD_QUAD     = 8'h30
) (
  input  wire       sclk,
  input  wire       arst,         // async reset, active high
  input  wire       io0_i,
  output reg  [1:0] mode,         // decoded width (valid from ST_DUMMY)
  output wire       start,        // launch first word on this edge
  output wire       data_phase    // ST_DATA
);

  `include "qspi_defs.vh"

  localparam [1:0] ST_CMD    = 2'd0;
  localparam [1:0] ST_DUMMY  = 2'd1;
  localparam [1:0] ST_DATA   = 2'd2;
  localparam [1:0] ST_IGNORE = 2'd3;

  localparam [7:0] CMD_LAST   = 8'd7;
  localparam [7:0] DUMMY_LAST = DUMMY_CYCLES - 1;

  reg [1:0] state;
  reg [7:0] cnt;        // edge counter inside ST_CMD / ST_DUMMY
  reg [6:0] cmd_sr;     // command shift register (first 7 bits)

  function [1:0] decode_cmd;
    input [7:0] c;
    begin
      if      (c == CMD_SPI)  decode_cmd = M_SPI;
      else if (c == CMD_DUAL) decode_cmd = M_DUAL;
      else if (c == CMD_QUAD) decode_cmd = M_QUAD;
      else                    decode_cmd = M_NONE;
    end
  endfunction

  wire [7:0] cmd_full   = {cmd_sr, io0_i};
  wire [1:0] cmd_mode   = decode_cmd(cmd_full);
  wire       cmd_done   = (state == ST_CMD)   && (cnt == CMD_LAST);
  wire       dummy_done = (state == ST_DUMMY) && (cnt == DUMMY_LAST);

  assign start      = dummy_done;
  assign data_phase = (state == ST_DATA);

  // state
  always @(posedge sclk or posedge arst) begin
    if (arst) begin
      state <= ST_CMD;
    end else if (cmd_done) begin
      state <= (cmd_mode == M_NONE) ? ST_IGNORE : ST_DUMMY;
    end else if (dummy_done) begin
      state <= ST_DATA;
    end
  end

  // cnt
  always @(posedge sclk or posedge arst) begin
    if (arst) begin
      cnt <= 8'd0;
    end else if (cmd_done | dummy_done) begin
      cnt <= 8'd0;
    end else if ((state == ST_CMD) | (state == ST_DUMMY)) begin
      cnt <= cnt + 8'd1;
    end
  end

  // cmd_sr
  always @(posedge sclk or posedge arst) begin
    if (arst) begin
      cmd_sr <= 7'd0;
    end else if (state == ST_CMD) begin
      cmd_sr <= cmd_full[6:0];
    end
  end

  // mode
  always @(posedge sclk or posedge arst) begin
    if (arst) begin
      mode <= M_NONE;
    end else if (cmd_done) begin
      mode <= cmd_mode;
    end
  end

endmodule
