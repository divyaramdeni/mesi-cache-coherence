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

endmodule
