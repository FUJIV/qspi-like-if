// -----------------------------------------------------------------------------
// async_fifo : Gray-code pointer asynchronous FIFO (First-Word-Fall-Through)
//   - Vendor-primitive free (inferred distributed RAM with async read)
//   - Depth = 2**AW  (AW >= 2)
//   - rdata always shows the head word; rd_pop discards it (ignored when empty)
//   - Read side reset is asynchronous (both edges). Release it only while
//     rclk is stopped/idle (for QSPI: while CS# is high).
// -----------------------------------------------------------------------------
module async_fifo #(
  parameter DW = 32,
  parameter AW = 6
) (
  // write side
  input  wire          wclk,
  input  wire          wrst_n,     // async assert / sync deassert (wclk)
  input  wire          wr_en,
  input  wire [DW-1:0] wdata,
  output reg           wfull,
  // read side
  input  wire          rclk,
  input  wire          rrst_n,     // async
  input  wire          rd_pop,     // pop head word (not a read request)
  output wire [DW-1:0] rdata,
  output wire          rempty
);

  reg [DW-1:0] mem [0:(1<<AW)-1];

  reg [AW:0] wbin;
  reg [AW:0] wgray;
  reg [AW:0] rbin;
  reg [AW:0] rgray;
  (* ASYNC_REG = "TRUE" *) reg [AW:0] rq1_wgray;   // wgray -> rclk
  (* ASYNC_REG = "TRUE" *) reg [AW:0] rq2_wgray;
  (* ASYNC_REG = "TRUE" *) reg [AW:0] wq1_rgray;   // rgray -> wclk
  (* ASYNC_REG = "TRUE" *) reg [AW:0] wq2_rgray;

  // ===========================================================================
  // write side
  // ===========================================================================
  wire        wr_fire    = wr_en & ~wfull;
  wire [AW:0] wbin_next  = wbin + {{AW{1'b0}}, wr_fire};
  wire [AW:0] wgray_next = (wbin_next >> 1) ^ wbin_next;
  wire        wfull_next = (wgray_next == {~wq2_rgray[AW:AW-1], wq2_rgray[AW-2:0]});

  // mem (no reset)
  always @(posedge wclk) begin
    if (wr_fire) begin
      mem[wbin[AW-1:0]] <= wdata;
    end
  end

  // wbin
  always @(posedge wclk or negedge wrst_n) begin
    if (!wrst_n) begin
      wbin <= {(AW+1){1'b0}};
    end else begin
      wbin <= wbin_next;
    end
  end

  // wgray
  always @(posedge wclk or negedge wrst_n) begin
    if (!wrst_n) begin
      wgray <= {(AW+1){1'b0}};
    end else begin
      wgray <= wgray_next;
    end
  end

  // wfull
  always @(posedge wclk or negedge wrst_n) begin
    if (!wrst_n) begin
      wfull <= 1'b0;
    end else begin
      wfull <= wfull_next;
    end
  end

  // wq1_rgray
  always @(posedge wclk or negedge wrst_n) begin
    if (!wrst_n) begin
      wq1_rgray <= {(AW+1){1'b0}};
    end else begin
      wq1_rgray <= rgray;
    end
  end

  // wq2_rgray
  always @(posedge wclk or negedge wrst_n) begin
    if (!wrst_n) begin
      wq2_rgray <= {(AW+1){1'b0}};
    end else begin
      wq2_rgray <= wq1_rgray;
    end
  end

  // ===========================================================================
  // read side
  // ===========================================================================
  assign rdata  = mem[rbin[AW-1:0]];      // FWFT (async read)
  assign rempty = (rgray == rq2_wgray);

  wire        pop_fire   = rd_pop & ~rempty;
  wire [AW:0] rbin_next  = rbin + {{AW{1'b0}}, pop_fire};
  wire [AW:0] rgray_next = (rbin_next >> 1) ^ rbin_next;

  // rbin
  always @(posedge rclk or negedge rrst_n) begin
    if (!rrst_n) begin
      rbin <= {(AW+1){1'b0}};
    end else begin
      rbin <= rbin_next;
    end
  end

  // rgray
  always @(posedge rclk or negedge rrst_n) begin
    if (!rrst_n) begin
      rgray <= {(AW+1){1'b0}};
    end else begin
      rgray <= rgray_next;
    end
  end

  // rq1_wgray
  always @(posedge rclk or negedge rrst_n) begin
    if (!rrst_n) begin
      rq1_wgray <= {(AW+1){1'b0}};
    end else begin
      rq1_wgray <= wgray;
    end
  end

  // rq2_wgray
  always @(posedge rclk or negedge rrst_n) begin
    if (!rrst_n) begin
      rq2_wgray <= {(AW+1){1'b0}};
    end else begin
      rq2_wgray <= rq1_wgray;
    end
  end

endmodule
