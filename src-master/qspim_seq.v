// -----------------------------------------------------------------------------
// qspim_seq : QSPI read-master sequencer (aclk domain)
//
//   Generates SCLK (aclk / (2*DIV)), CS# and the command on IO0.
//   Edge aligned: the master drives on SCLK rising edges and samples on the
//   (next) rising edges.
//
//   ST_IDLE  : CS# high, SCLK = CPOL
//   ST_CSS   : CS# low, SCLK = CPOL, IO0 = cmd[7]          (DIV cycles)
//   ST_LOW   : SCLK low  phase of cycle k (falling edge on entry)
//              exit to ST_HIGH can be stalled (clock stretch) when the RX
//              path has no room and rising edge k samples data
//   ST_HIGH  : SCLK high phase of cycle k (rising edge #k on entry)
//              entry: IO0 = cmd[7-k] (k<=7), IO0 released at k=8
//              (the slave samples bit (8-k) of the command on rising edge k)
//   ST_CSH   : SCLK = CPOL after the last rising edge          (DIV cycles)
//   ST_GAP   : CS# high, minimum high time                     (CSHIGH cycles)
//
//   Total SCLK cycles N = 8 + DUMMY + (LEN + 1) * chunks,
//   chunks = 8 (QUAD) / 16 (DUAL) / 32 (SPI). The extra word is the CRC.
//   samp_req is asserted (combinational) on the aclk edge that produces
//   rising edge #k for every k > 8 + DUMMY (data sampling edges).
// -----------------------------------------------------------------------------
module qspim_seq (
  input  wire        clk,
  input  wire        rst_n,
  // configuration (latched at start)
  input  wire        start,
  input  wire [7:0]  cfg_opcode,
  input  wire [1:0]  cfg_width,
  input  wire [15:0] cfg_len,
  input  wire [7:0]  cfg_div,
  input  wire        cfg_cpol,
  input  wire [7:0]  cfg_dummy,
  input  wire [7:0]  cfg_cshigh,
  // RX side
  input  wire        rx_room,       // RX can accept at least one more word
  output wire        samp_req,      // this aclk edge is a data sampling rising edge
  output wire        xfer_start,    // pulse: new transfer begins
  output reg  [1:0]  l_width,       // latched width (1..3)
  output reg  [15:0] l_len,         // latched data length (>= 1)
  output wire        busy,
  output wire        done,          // pulse: transfer finished (CS# high time elapsed)
  // pads
  output reg         sclk,
  output reg         cs_n,
  output reg         io0_o,
  output reg         io0_oe
);

  localparam [2:0] ST_IDLE = 3'd0;
  localparam [2:0] ST_CSS  = 3'd1;
  localparam [2:0] ST_LOW  = 3'd2;
  localparam [2:0] ST_HIGH = 3'd3;
  localparam [2:0] ST_CSH  = 3'd4;
  localparam [2:0] ST_GAP  = 3'd5;

  reg [2:0]  state;
  reg [7:0]  hcnt;       // aclk cycles spent in the current state (saturating)
  reg [23:0] cyc;        // current SCLK cycle number k (1..N)
  reg [7:0]  l_opcode;
  reg [7:0]  l_div;
  reg        l_cpol;
  reg [7:0]  l_dummy;
  reg [7:0]  l_cshigh;
  reg [23:0] l_total;

  // ---------------- configuration decode ----------------
  wire [1:0]  width_eff  = (cfg_width == 2'd0) ? 2'd1 : cfg_width;
  wire [15:0] len_eff    = (cfg_len == 16'd0) ? 16'd1 : cfg_len;
  wire [7:0]  div_eff    = (cfg_div == 8'd0) ? 8'd1 : cfg_div;
  wire [7:0]  cshigh_eff = (cfg_cshigh == 8'd0) ? 8'd1 : cfg_cshigh;

  // SCLK cycles for all words = words * chunks (chunks = 8/16/32 -> shift)
  function [23:0] word_cycles;
    input [1:0]  w;
    input [23:0] words;
    begin
      case (w)
        2'd3:    word_cycles = words << 3;
        2'd2:    word_cycles = words << 4;
        default: word_cycles = words << 5;
      endcase
    end
  endfunction

  wire [23:0] words_cfg = {8'd0, len_eff} + 24'd1;                  // data + CRC
  wire [23:0] total_cfg = 24'd8 + {16'd0, cfg_dummy} + word_cycles(width_eff, words_cfg);

  // ---------------- next state ----------------
  wire        go        = (state == ST_IDLE) & start;
  wire [7:0]  lim       = (state == ST_GAP) ? (l_cshigh - 8'd1) : (l_div - 8'd1);
  wire        phase_end = (hcnt >= lim);
  wire        data_edge = (cyc > (24'd8 + {16'd0, l_dummy}));   // rising edge #cyc samples data
  wire        stall     = data_edge & ~rx_room;
  wire        last_cyc  = (cyc == l_total);

  reg [2:0] ns;
  always @(*) begin
    ns = state;
    case (state)
      ST_IDLE: if (go)                   ns = ST_CSS;
      ST_CSS:  if (phase_end)            ns = ST_LOW;
      ST_LOW:  if (phase_end & ~stall)   ns = ST_HIGH;
      ST_HIGH: if (phase_end)            ns = last_cyc ? ST_CSH : ST_LOW;
      ST_CSH:  if (phase_end)            ns = ST_GAP;
      ST_GAP:  if (phase_end)            ns = ST_IDLE;
      default:                           ns = ST_IDLE;
    endcase
  end

  wire changing   = (ns != state);
  wire enter_low  = changing & (ns == ST_LOW);
  wire enter_high = changing & (ns == ST_HIGH);           // rising edge #cyc
  wire [23:0] next_k_low = (state == ST_CSS) ? 24'd1 : (cyc + 24'd1);   // k of the LOW phase being entered

  assign samp_req   = (state == ST_LOW) & (ns == ST_HIGH) & data_edge;
  assign xfer_start = go;
  assign busy       = (state != ST_IDLE);
  assign done       = (state == ST_GAP) & (ns == ST_IDLE);

  // ---------------- registers ----------------

  // state
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= ST_IDLE;
    end else begin
      state <= ns;
    end
  end

  // hcnt
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hcnt <= 8'd0;
    end else if (changing) begin
      hcnt <= 8'd0;
    end else if (hcnt != 8'hFF) begin
      hcnt <= hcnt + 8'd1;
    end
  end

  // cyc
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cyc <= 24'd0;
    end else if (go) begin
      cyc <= 24'd0;
    end else if (enter_low) begin
      cyc <= next_k_low;
    end
  end

  // l_opcode
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_opcode <= 8'd0;
    end else if (go) begin
      l_opcode <= cfg_opcode;
    end
  end

  // l_width
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_width <= 2'd1;
    end else if (go) begin
      l_width <= width_eff;
    end
  end

  // l_len
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_len <= 16'd1;
    end else if (go) begin
      l_len <= len_eff;
    end
  end

  // l_div
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_div <= 8'd1;
    end else if (go) begin
      l_div <= div_eff;
    end
  end

  // l_cpol
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_cpol <= 1'b0;
    end else if (go) begin
      l_cpol <= cfg_cpol;
    end
  end

  // l_dummy
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_dummy <= 8'd0;
    end else if (go) begin
      l_dummy <= cfg_dummy;
    end
  end

  // l_cshigh
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_cshigh <= 8'd1;
    end else if (go) begin
      l_cshigh <= cshigh_eff;
    end
  end

  // l_total
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_total <= 24'd0;
    end else if (go) begin
      l_total <= total_cfg;
    end
  end

  // sclk (follows the next state)
  //   idle (CS# high) : tracks CFG.CPOL, so the idle level is already correct
  //                     when CS# falls (no spurious edge at CS# assertion)
  //   CSS / CSH / GAP : latched CPOL
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sclk <= 1'b0;
    end else if (ns == ST_LOW) begin
      sclk <= 1'b0;
    end else if (ns == ST_HIGH) begin
      sclk <= 1'b1;
    end else if (go | (ns == ST_IDLE)) begin
      sclk <= cfg_cpol;
    end else begin
      sclk <= l_cpol;
    end
  end

  // cs_n
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cs_n <= 1'b1;
    end else begin
      cs_n <= ~((ns == ST_CSS) | (ns == ST_LOW) | (ns == ST_HIGH) | (ns == ST_CSH));
    end
  end

  // io0_o (bit 7 at CS# assertion, then the next bit on each rising edge)
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      io0_o <= 1'b0;
    end else if (go) begin
      io0_o <= cfg_opcode[7];
    end else if (enter_high & (cyc <= 24'd7)) begin
      io0_o <= l_opcode[3'd7 - cyc[2:0]];
    end
  end

  // io0_oe (released on rising edge #8, on which the slave samples bit 0)
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      io0_oe <= 1'b0;
    end else if (go) begin
      io0_oe <= 1'b1;
    end else if (enter_high & (cyc >= 24'd8)) begin
      io0_oe <= 1'b0;
    end else if ((ns == ST_CSH) | (ns == ST_GAP) | (ns == ST_IDLE)) begin
      io0_oe <= 1'b0;
    end
  end

endmodule
