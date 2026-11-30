// -----------------------------------------------------------------------------
// qspim_sync_fifo : single-clock FIFO, First-Word-Fall-Through
//   - Depth = 2**AW (AW >= 1), inferred distributed RAM with async read
//   - rdata always shows the head word; rd_en pops it (ignored when empty)
//   - level = number of stored words (0 .. 2**AW)
// -----------------------------------------------------------------------------
module qspim_sync_fifo #(
  parameter DW = 34,
  parameter AW = 4
) (
  input  wire          clk,
  input  wire          rst_n,
  input  wire          wr_en,
  input  wire [DW-1:0] wdata,
  output wire          full,
  input  wire          rd_en,
  output wire [DW-1:0] rdata,
  output wire          empty,
  output wire [AW:0]   level
);

  reg [DW-1:0] mem [0:(1<<AW)-1];
  reg [AW:0]   wptr;
  reg [AW:0]   rptr;

  wire wr_fire = wr_en & ~full;
  wire rd_fire = rd_en & ~empty;

  assign level = wptr - rptr;
  assign full  = (level == (1 << AW));
  assign empty = (level == {(AW+1){1'b0}});
  assign rdata = mem[rptr[AW-1:0]];

  // mem (no reset)
  always @(posedge clk) begin
    if (wr_fire) begin
      mem[wptr[AW-1:0]] <= wdata;
    end
  end

  // wptr
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wptr <= {(AW+1){1'b0}};
    end else if (wr_fire) begin
      wptr <= wptr + {{AW{1'b0}}, 1'b1};
    end
  end

  // rptr
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rptr <= {(AW+1){1'b0}};
    end else if (rd_fire) begin
      rptr <= rptr + {{AW{1'b0}}, 1'b1};
    end
  end

endmodule
