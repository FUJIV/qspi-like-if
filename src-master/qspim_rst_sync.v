// -----------------------------------------------------------------------------
// qspim_rst_sync : async-assert / sync-deassert reset synchronizer (active low)
// -----------------------------------------------------------------------------
module qspim_rst_sync (
  input  wire clk,
  input  wire arst_n,
  output wire srst_n
);

  (* ASYNC_REG = "TRUE" *) reg sync1;
  (* ASYNC_REG = "TRUE" *) reg sync2;

  // sync1
  always @(posedge clk or negedge arst_n) begin
    if (!arst_n) begin
      sync1 <= 1'b0;
    end else begin
      sync1 <= 1'b1;
    end
  end

  // sync2
  always @(posedge clk or negedge arst_n) begin
    if (!arst_n) begin
      sync2 <= 1'b0;
    end else begin
      sync2 <= sync1;
    end
  end

  assign srst_n = sync2;

endmodule
