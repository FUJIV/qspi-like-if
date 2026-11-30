// -----------------------------------------------------------------------------
// qspim_axil_regs : AXI4-Lite register file of the QSPI read master
//
//   offset  name    access  bits
//   0x00    CTRL    W       [0] START (write 1 to start; ignored while BUSY)
//   0x04    STATUS  R/W1C   [0] BUSY (R)   [1] DONE (sticky, W1C)
//                           [2] CRC_ERR (sticky, W1C)  [3] RX_EMPTY (R)
//   0x08    CMD     RW      [7:0] OPCODE (0x30)  [9:8] WIDTH (1:SPI 2:DUAL 3:QUAD, 0:SPI)
//   0x0C    LEN     RW      [15:0] data words per read, excluding CRC (0 -> 1)
//   0x10    CFG     RW      [7:0]  DIV       SCLK half period in aclk cycles (0 -> 1)
//                           [8]    CPOL      0: SPI mode 0, 1: SPI mode 3
//                           [15:12] SDLY     sample delay in aclk cycles (<= DIV-1)
//                           [23:16] DUMMY    dummy cycles (must match the slave)
//                           [31:24] CSHIGH   min CS# high time in aclk cycles (0 -> 1)
//   0x14    RXLVL   R       RX FIFO level
//
//   Simple AXI4-Lite slave: one outstanding write and one outstanding read.
//   AW and W are accepted together. WSTRB is ignored (full-word writes).
//   Unmapped addresses read as 0 and ignore writes. Response is always OKAY.
// -----------------------------------------------------------------------------
module qspim_axil_regs #(
  parameter [7:0]  RST_OPCODE = 8'h30,
  parameter [1:0]  RST_WIDTH  = 2'd3,
  parameter [15:0] RST_LEN    = 16'd1,
  parameter [7:0]  RST_DIV    = 8'd1,
  parameter [7:0]  RST_DUMMY  = 8'd10,
  parameter [7:0]  RST_CSHIGH = 8'd8,
  parameter        LVL_W      = 5
) (
  input  wire              clk,
  input  wire              rst_n,
  // AXI4-Lite slave
  input  wire [5:0]        s_axil_awaddr,
  input  wire              s_axil_awvalid,
  output wire              s_axil_awready,
  input  wire [31:0]       s_axil_wdata,
  input  wire [3:0]        s_axil_wstrb,
  input  wire              s_axil_wvalid,
  output wire              s_axil_wready,
  output wire [1:0]        s_axil_bresp,
  output reg               s_axil_bvalid,
  input  wire              s_axil_bready,
  input  wire [5:0]        s_axil_araddr,
  input  wire              s_axil_arvalid,
  output wire              s_axil_arready,
  output reg  [31:0]       s_axil_rdata,
  output wire [1:0]        s_axil_rresp,
  output reg               s_axil_rvalid,
  input  wire              s_axil_rready,
  // to / from the core
  output reg               start,
  output wire [7:0]        cfg_opcode,
  output wire [1:0]        cfg_width,
  output wire [15:0]       cfg_len,
  output wire [7:0]        cfg_div,
  output wire              cfg_cpol,
  output wire [3:0]        cfg_sdly,
  output wire [7:0]        cfg_dummy,
  output wire [7:0]        cfg_cshigh,
  input  wire              busy,
  input  wire              done_set,
  input  wire              crc_err_set,
  input  wire              rx_empty,
  input  wire [LVL_W-1:0]  rx_level,
  output wire              irq
);

  localparam [3:0] A_CTRL   = 4'h0;
  localparam [3:0] A_STATUS = 4'h1;
  localparam [3:0] A_CMD    = 4'h2;
  localparam [3:0] A_LEN    = 4'h3;
  localparam [3:0] A_CFG    = 4'h4;
  localparam [3:0] A_RXLVL  = 4'h5;

  localparam [31:0] RST_CFG = {RST_CSHIGH, RST_DUMMY, 4'd0, 3'd0, 1'b0, RST_DIV};

  reg [9:0]  reg_cmd;
  reg [15:0] reg_len;
  reg [31:0] reg_cfg;
  reg        done_st;
  reg        crcerr_st;

  // ---------------- handshake ----------------
  wire       wr_fire = s_axil_awvalid & s_axil_wvalid & ~s_axil_bvalid;
  wire       rd_fire = s_axil_arvalid & ~s_axil_rvalid;
  wire [3:0] waddr   = s_axil_awaddr[5:2];
  wire [3:0] raddr   = s_axil_araddr[5:2];

  assign s_axil_awready = wr_fire;
  assign s_axil_wready  = wr_fire;
  assign s_axil_arready = ~s_axil_rvalid;
  assign s_axil_bresp   = 2'b00;
  assign s_axil_rresp   = 2'b00;

  wire wr_ctrl   = wr_fire & (waddr == A_CTRL);
  wire wr_status = wr_fire & (waddr == A_STATUS);
  wire wr_cmd    = wr_fire & (waddr == A_CMD);
  wire wr_len    = wr_fire & (waddr == A_LEN);
  wire wr_cfg    = wr_fire & (waddr == A_CFG);

  // ---------------- outputs ----------------
  assign cfg_opcode = reg_cmd[7:0];
  assign cfg_width  = reg_cmd[9:8];
  assign cfg_len    = reg_len;
  assign cfg_div    = reg_cfg[7:0];
  assign cfg_cpol   = reg_cfg[8];
  assign cfg_sdly   = reg_cfg[15:12];
  assign cfg_dummy  = reg_cfg[23:16];
  assign cfg_cshigh = reg_cfg[31:24];
  assign irq        = done_st;

  function [31:0] read_mux;
    input [3:0] a;
    begin
      case (a)
        A_STATUS: read_mux = {28'd0, rx_empty, crcerr_st, done_st, busy};
        A_CMD:    read_mux = {22'd0, reg_cmd};
        A_LEN:    read_mux = {16'd0, reg_len};
        A_CFG:    read_mux = reg_cfg;
        A_RXLVL:  read_mux = {{(32-LVL_W){1'b0}}, rx_level};
        default:  read_mux = 32'd0;
      endcase
    end
  endfunction

  // s_axil_bvalid
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_axil_bvalid <= 1'b0;
    end else if (wr_fire) begin
      s_axil_bvalid <= 1'b1;
    end else if (s_axil_bready) begin
      s_axil_bvalid <= 1'b0;
    end
  end

  // s_axil_rvalid
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_axil_rvalid <= 1'b0;
    end else if (rd_fire) begin
      s_axil_rvalid <= 1'b1;
    end else if (s_axil_rready) begin
      s_axil_rvalid <= 1'b0;
    end
  end

  // s_axil_rdata
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_axil_rdata <= 32'd0;
    end else if (rd_fire) begin
      s_axil_rdata <= read_mux(raddr);
    end
  end

  // start (one-cycle pulse)
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      start <= 1'b0;
    end else begin
      start <= wr_ctrl & s_axil_wdata[0] & ~busy;
    end
  end

  // reg_cmd
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_cmd <= {RST_WIDTH, RST_OPCODE};
    end else if (wr_cmd) begin
      reg_cmd <= s_axil_wdata[9:0];
    end
  end

  // reg_len
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_len <= RST_LEN;
    end else if (wr_len) begin
      reg_len <= s_axil_wdata[15:0];
    end
  end

  // reg_cfg
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_cfg <= RST_CFG;
    end else if (wr_cfg) begin
      reg_cfg <= {s_axil_wdata[31:12], 3'd0, s_axil_wdata[8:0]};
    end
  end

  // done_st (set has priority over W1C)
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      done_st <= 1'b0;
    end else if (done_set) begin
      done_st <= 1'b1;
    end else if (wr_status & s_axil_wdata[1]) begin
      done_st <= 1'b0;
    end
  end

  // crcerr_st (set has priority over W1C)
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      crcerr_st <= 1'b0;
    end else if (crc_err_set) begin
      crcerr_st <= 1'b1;
    end else if (wr_status & s_axil_wdata[2]) begin
      crcerr_st <= 1'b0;
    end
  end

endmodule
