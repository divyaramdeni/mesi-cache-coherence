module mesi_bus import mesi_pkg::*; #(
  parameter int N = 2
) (
  input  logic                clk,
  input  logic                rst_n,

  // 1. Requests from the caches
  input  logic [N-1:0]        req,
  input  logic [2*N-1:0]      cmd,
  input  logic [32*N-1:0]     addr,
  input  logic [LINE_W*N-1:0] wdata,
  output logic [N-1:0]        done,
  output logic                shared,
  output logic [LINE_W-1:0]   rdata,

  // 2. Snoops to the other caches
  output logic [N-1:0]        snp_valid,
  output logic [1:0]          snp_cmd,
  output logic [31:0]         snp_addr,
  input  logic [N-1:0]        snp_hit,
  input  logic [N-1:0]        snp_dirty,
  input  logic [LINE_W*N-1:0] snp_data,

  // 3. Memory
  output logic                mem_valid,
  output logic                mem_we,
  output logic [31:0]         mem_addr,
  output logic [LINE_W-1:0]   mem_wdata,
  input  logic                mem_done,
  input  logic [LINE_W-1:0]   mem_rdata
);

  // Who won last time (one bit per core)
  logic [N-1:0] last;

  // Round robin: first requester above the last winner, else the lowest one
  wire [N-1:0] above  = ~((last - 1'b1) | last);
  wire [N-1:0] hi_req = req & above;
  wire [N-1:0] pick   = (hi_req != 0) ? (hi_req & (~hi_req + 1'b1))
                                      : (req    & (~req    + 1'b1));

  // Bus steps
  localparam logic [2:0] B_IDLE  = 3'd0, B_SNOOP = 3'd1, B_MEMRD = 3'd2,
                         B_MEMWR = 3'd3, B_DONE  = 3'd4;
  logic [2:0]        st;
  logic [N-1:0]      owner;      // the core using the bus now
  logic [1:0]        cmd_q;
  logic [31:0]       addr_q;
  logic [LINE_W-1:0] data_q;
  logic              shared_q;

  // Select the winner's request, and the data from the cache that has the line
  logic [1:0]        sel_cmd;
  logic [31:0]       sel_addr;
  logic [LINE_W-1:0] sel_wdata, sel_snp;
  always_comb begin
    sel_cmd = '0; sel_addr = '0; sel_wdata = '0; sel_snp = '0;
    for (int i = 0; i < N; i = i + 1) begin
      if (pick[i]) begin
        sel_cmd   = cmd[2*i +: 2];
        sel_addr  = addr[32*i +: 32];
        sel_wdata = wdata[LINE_W*i +: LINE_W];
      end
      if (snp_hit[i]) sel_snp = snp_data[LINE_W*i +: LINE_W];
    end
  end

  // Outputs
  assign snp_valid = (st == B_SNOOP) ? ~owner : '0;
  assign snp_cmd   = cmd_q;
  assign snp_addr  = addr_q;
  assign done      = (st == B_DONE) ? owner : '0;
  assign shared    = shared_q;
  assign rdata     = data_q;
  assign mem_valid = (st == B_MEMRD) || (st == B_MEMWR);
  assign mem_we    = (st == B_MEMWR);
  assign mem_addr  = addr_q;
  assign mem_wdata = data_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st       <= B_IDLE;
      owner    <= '0;
      last     <= {1'b1, {(N-1){1'b0}}};
      cmd_q    <= '0;
      addr_q   <= '0;
      data_q   <= '0;
      shared_q <= 1'b0;
    end else case (st)
      B_IDLE: if (req != 0) begin
        owner    <= pick;
        last     <= pick;
        cmd_q    <= sel_cmd;
        addr_q   <= sel_addr;
        data_q   <= sel_wdata;
        shared_q <= 1'b0;
        st       <= (sel_cmd == BUS_WB) ? B_MEMWR : B_SNOOP;
      end

      B_SNOOP: begin
        shared_q <= |snp_hit;
        if (cmd_q == BUS_UPGR) st <= B_DONE;
`ifndef BUG_8
        else if (|snp_hit) begin
          data_q <= sel_snp;     // cache-to-cache transfer
`ifdef BUG_3
          st     <= B_DONE;
`else
          st     <= (|snp_dirty && cmd_q == BUS_RD) ? B_MEMWR : B_DONE;
`endif
        end
`endif
        else st <= B_MEMRD;
      end

      B_MEMRD: if (mem_done) begin
        data_q <= mem_rdata;
        st     <= B_DONE;
      end

      B_MEMWR: if (mem_done) st <= B_DONE;

      default: st <= B_IDLE;
    endcase
  end
endmodule
