// -----------------------------------------------------------------------------
// qspim_crc32_d32 : CRC-32 (Ethernet / zlib) next-state for 32bit data (combinational)
//   poly 0x04C11DB7 (reflected 0xEDB88320), reflected input.
//   Byte order : data[31:24] -> [23:16] -> [15:8] -> [7:0]
//   Bit order  : each byte LSB first (Ethernet)
//   Init value / final XOR are handled by the caller.
//   The loops are unrolled at synthesis into an XOR network.
// -----------------------------------------------------------------------------
module qspim_crc32_d32 (
  input  wire [31:0] crc_in,
  input  wire [31:0] data,
  output wire [31:0] crc_out
);

  function [31:0] crc32_word;
    input [31:0] c_in;
    input [31:0] d;
    integer i;
    integer j;
    reg [31:0] c;
    reg [7:0]  b;
    begin
      c = c_in;
      for (j = 3; j >= 0; j = j - 1) begin
        b = d[j*8 +: 8];
        for (i = 0; i < 8; i = i + 1) begin
          c = (c >> 1) ^ ((c[0] ^ b[i]) ? 32'hEDB88320 : 32'h0000_0000);
        end
      end
      crc32_word = c;
    end
  endfunction

  assign crc_out = crc32_word(crc_in, data);

endmodule
