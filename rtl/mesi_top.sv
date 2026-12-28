module mesi_top import mesi_pkg::*; #(
  parameter int N     = 2,
  parameter int SETS  = 8,
  parameter int TAG_W = 32 - $clog2(SETS) - 4
) (
  input  logic                    clk,
  input  logic                    rst_n,
  input  logic [N-1:0]            req_valid,
  output logic [N-1:0]            req_ready,
  input  logic [N-1:0]            req_we,
  input  logic [32*N-1:0]         req_addr,
  input  logic [32*N-1:0]         req_wdata,
  input  logic [4*N-1:0]          req_wstrb,
  output logic [N-1:0]            resp_valid,
  output logic [32*N-1:0]         resp_rdata,
  output logic                    mem_valid,
  output logic                    mem_we,
  output logic [31:0]             mem_addr,
  output logic [LINE_W-1:0]       mem_wdata,
  input  logic                    mem_done,
  input  logic [LINE_W-1:0]       mem_rdata,
  // Visibility for the testbench
  output logic [N-1:0]            dbg_bus_req,
  output logic [2*N-1:0]          dbg_bus_cmd,
  output logic [N-1:0]            dbg_bus_done,
  output logic [N-1:0]            dbg_snp_hit,
  output logic [2*SETS*N-1:0]     dbg_state,
  output logic [TAG_W*SETS*N-1:0] dbg_tag
);
  logic [32*N-1:0]     bus_addr;
  logic [LINE_W*N-1:0] bus_wdata, snp_data;
  logic                bus_shared;
  logic [LINE_W-1:0]   bus_rdata;
  logic [N-1:0]        snp_valid, snp_dirty;
  logic [1:0]          snp_cmd;
  logic [31:0]         snp_addr;

  genvar c;
  generate
    for (c = 0; c < N; c = c + 1) begin : g_core
      mesi_l1 #(.SETS(SETS)) u_l1 (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid[c]), .req_ready(req_ready[c]), .req_we(req_we[c]),
        .req_addr(req_addr[32*c +: 32]), .req_wdata(req_wdata[32*c +: 32]),
        .req_wstrb(req_wstrb[4*c +: 4]),
        .resp_valid(resp_valid[c]), .resp_rdata(resp_rdata[32*c +: 32]),
        .bus_req(dbg_bus_req[c]), .bus_cmd(dbg_bus_cmd[2*c +: 2]),
        .bus_addr(bus_addr[32*c +: 32]), .bus_wdata(bus_wdata[LINE_W*c +: LINE_W]),
        .bus_done(dbg_bus_done[c]), .bus_shared(bus_shared), .bus_rdata(bus_rdata),
        .snp_valid(snp_valid[c]), .snp_cmd(snp_cmd), .snp_addr(snp_addr),
        .snp_hit(dbg_snp_hit[c]), .snp_dirty(snp_dirty[c]),
        .snp_data(snp_data[LINE_W*c +: LINE_W]),
        .dbg_state(dbg_state[2*SETS*c +: 2*SETS]),
        .dbg_tag(dbg_tag[TAG_W*SETS*c +: TAG_W*SETS])
      );
    end
  endgenerate

  mesi_bus #(.N(N)) u_bus (
    .clk(clk), .rst_n(rst_n),
    .req(dbg_bus_req), .cmd(dbg_bus_cmd), .addr(bus_addr), .wdata(bus_wdata),
    .done(dbg_bus_done), .shared(bus_shared), .rdata(bus_rdata),
    .snp_valid(snp_valid), .snp_cmd(snp_cmd), .snp_addr(snp_addr),
    .snp_hit(dbg_snp_hit), .snp_dirty(snp_dirty), .snp_data(snp_data),
    .mem_valid(mem_valid), .mem_we(mem_we), .mem_addr(mem_addr), .mem_wdata(mem_wdata),
    .mem_done(mem_done), .mem_rdata(mem_rdata)
  );
endmodule
