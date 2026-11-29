// -----------------------------------------------------------------------------
// qspi_defs.vh : shared constants (include inside a module body)
// -----------------------------------------------------------------------------
// response width (mode)
localparam [1:0] M_NONE = 2'd0;   // no response
localparam [1:0] M_SPI  = 2'd1;   // 1 bit / clk (IO1)
localparam [1:0] M_DUAL = 2'd2;   // 2 bit / clk (IO1,IO0)
localparam [1:0] M_QUAD = 2'd3;   // 4 bit / clk (IO3..IO0)
