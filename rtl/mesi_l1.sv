module mesi_l1 import mesi_pkg::*; #(
  parameter int SETS  = 8,
  parameter int IDX_W = $clog2(SETS),
  parameter int TAG_W = 32 - IDX_W - 4
) (
  input  logic                  clk,
  input  logic                  rst_n,

  // 1. Core side
  input  logic                  req_valid,
  output logic                  req_ready,
  input  logic                  req_we,
  input  logic [31:0]           req_addr,
  input  logic [31:0]           req_wdata,
  input  logic [3:0]            req_wstrb,
  output logic                  resp_valid,
  output logic [31:0]           resp_rdata,

  // 2. Bus side
  output logic                  bus_req,
  output logic [1:0]            bus_cmd,
  output logic [31:0]           bus_addr,
  output logic [LINE_W-1:0]     bus_wdata,
  input  logic                  bus_done,
  input  logic                  bus_shared,
  input  logic [LINE_W-1:0]     bus_rdata,

  // 3. Snoop side
  input  logic                  snp_valid,
  input  logic [1:0]            snp_cmd,
  input  logic [31:0]           snp_addr,
  output logic                  snp_hit,
  output logic                  snp_dirty,
  output logic [LINE_W-1:0]     snp_data,

  // 4. Debug, for the testbench
  output logic [2*SETS-1:0]     dbg_state,
  output logic [TAG_W*SETS-1:0] dbg_tag
);

  // Storage: one entry per set
  logic [1:0]        line_state [0:SETS-1];
  logic [TAG_W-1:0]  line_tag   [0:SETS-1];
  logic [LINE_W-1:0] line_data  [0:SETS-1];

  // The request we are working on
  logic        we_q;
  logic [31:0] addr_q, wdata_q;
  logic [3:0]  wstrb_q;

  // Split the address
  wire [IDX_W-1:0]  idx = addr_q[4 +: IDX_W];
  wire [TAG_W-1:0]  tag = addr_q[31 -: TAG_W];

  // Look at the line stored in that set
  wire [1:0]        cur_state = line_state[idx];
  wire [TAG_W-1:0]  cur_tag   = line_tag[idx];
  wire [LINE_W-1:0] cur_data  = line_data[idx];

  // Do we have the line we want?
  wire present = (cur_state != ST_I) && (cur_tag == tag);
  // Controller steps
  localparam logic [1:0] IDLE = 2'd0, LOOKUP = 2'd1, MISS = 2'd2;
  logic [1:0] fsm;

  // Can we finish without the bus?
  wire complete = present && (!we_q || cur_state != ST_S);

  // Wait one cycle if another core is checking our lines
`ifdef BUG_6
  wire stall   = 1'b0;
`else
  wire stall   = snp_valid;
`endif
  wire hit_now = (fsm == LOOKUP) && complete && !stall;

  assign req_ready = (fsm == IDLE);

  // Mix the store's new bytes into the line
  wire miss_done = (fsm == MISS) && bus_done && (bus_cmd != BUS_WB);
  wire [LINE_W-1:0] base = (miss_done && bus_cmd != BUS_UPGR) ? bus_rdata : cur_data;
  logic [LINE_W-1:0] merged;
  always_comb begin
    merged = base;
    for (int b = 0; b < 4; b = b + 1)
      if (we_q && wstrb_q[b])
        merged[32*addr_q[3:2] + 8*b +: 8] = wdata_q[8*b +: 8];
  end

  // Answer the core
  assign resp_valid = hit_now || miss_done;
  assign resp_rdata = base[32*addr_q[3:2] +: 32];

  // What to ask the bus for
`ifdef BUG_5
  logic frozen;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n)             frozen <= 1'b0;
    else if (fsm == LOOKUP) frozen <= present;
`else
  wire frozen = 1'b0;
`endif
  always_comb begin
    if (present || frozen)      bus_cmd = BUS_UPGR;
`ifndef BUG_7
    else if (cur_state == ST_M) bus_cmd = BUS_WB;
`endif
    else if (we_q)              bus_cmd = BUS_RDX;
    else                        bus_cmd = BUS_RD;
  end

  assign bus_req   = (fsm == MISS);
  assign bus_addr  = (bus_cmd == BUS_WB) ? {cur_tag, idx, 4'b0} : {tag, idx, 4'b0};
  assign bus_wdata = cur_data;

  // Answer a snoop from another core
  wire [IDX_W-1:0] sidx = snp_addr[4 +: IDX_W];
  wire [1:0]       sst  = line_state[sidx];
  assign snp_hit   = snp_valid && (sst != ST_I) && (line_tag[sidx] == snp_addr[31 -: TAG_W]);
  assign snp_dirty = snp_hit && (sst == ST_M);
  assign snp_data  = line_data[sidx];

  // Show every line's state and tag to the testbench
  genvar g;
  generate
    for (g = 0; g < SETS; g = g + 1) begin : g_dbg
      assign dbg_state[2*g +: 2]       = line_state[g];
      assign dbg_tag[TAG_W*g +: TAG_W] = line_tag[g];
    end
  endgenerate

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fsm     <= IDLE;
      we_q    <= 1'b0;
      addr_q  <= '0;
      wdata_q <= '0;
      wstrb_q <= '0;
      for (int s = 0; s < SETS; s = s + 1) begin
        line_state[s] <= ST_I;
        line_tag[s]   <= '0;
        line_data[s]  <= '0;
      end
    end else begin

      // Another core wants our line: give up some rights
      if (snp_hit) begin
        if (snp_cmd == BUS_RD) begin
`ifndef BUG_1
          line_state[sidx] <= ST_S;
`endif
        end else begin
`ifdef BUG_2
          if (snp_cmd != BUS_UPGR)
`endif
            line_state[sidx] <= ST_I;
        end
      end

      case (fsm)
        IDLE: if (req_valid) begin
          we_q    <= req_we;
          addr_q  <= req_addr;
          wdata_q <= req_wdata;
          wstrb_q <= req_wstrb;
          fsm     <= LOOKUP;
        end

        LOOKUP: if (!stall) begin
          if (complete) begin
            if (we_q) begin
              line_data[idx]  <= merged;
              line_state[idx] <= ST_M;
            end
            fsm <= IDLE;
          end else fsm <= MISS;
        end

        MISS: if (bus_done) begin
          if (bus_cmd == BUS_WB) line_state[idx] <= ST_I;
          else begin
            line_tag[idx]   <= tag;
            line_data[idx]  <= merged;
`ifdef BUG_4
            line_state[idx] <= we_q ? ST_M : ST_E;
`else
            line_state[idx] <= we_q ? ST_M : (bus_shared ? ST_S : ST_E);
`endif
            fsm <= IDLE;
          end
        end

        default: fsm <= IDLE;
      endcase
    end
  end
endmodule
