`timescale 1ns/1ps
module tb_top import mesi_pkg::*; #(
  parameter int N       = 2,
  parameter int SETS    = 8,
  parameter int MEM_LAT = 6,
  parameter int TAG_W   = 32 - $clog2(SETS) - 4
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
  output logic [N-1:0]            dbg_bus_req,
  output logic [2*N-1:0]          dbg_bus_cmd,
  output logic [N-1:0]            dbg_bus_done,
  output logic [N-1:0]            dbg_snp_hit,
  output logic [2*SETS*N-1:0]     dbg_state,
  output logic [TAG_W*SETS*N-1:0] dbg_tag,
  output logic                    swmr_violation,
  output logic                    upgr_violation
);
  logic              mem_valid, mem_we, mem_done;
  logic [31:0]       mem_addr;
  logic [LINE_W-1:0] mem_wdata, mem_rdata;

  mesi_top #(.N(N), .SETS(SETS)) dut (
    .clk(clk), .rst_n(rst_n),
    .req_valid(req_valid), .req_ready(req_ready), .req_we(req_we), .req_addr(req_addr),
    .req_wdata(req_wdata), .req_wstrb(req_wstrb),
    .resp_valid(resp_valid), .resp_rdata(resp_rdata),
    .mem_valid(mem_valid), .mem_we(mem_we), .mem_addr(mem_addr), .mem_wdata(mem_wdata),
    .mem_done(mem_done), .mem_rdata(mem_rdata),
    .dbg_bus_req(dbg_bus_req), .dbg_bus_cmd(dbg_bus_cmd), .dbg_bus_done(dbg_bus_done),
    .dbg_snp_hit(dbg_snp_hit), .dbg_state(dbg_state), .dbg_tag(dbg_tag)
  );

  // Memory: 16 KB, cleared by reset, MEM_LAT cycles per access
  logic [LINE_W-1:0] mem [0:1023];
  integer            cnt;
  assign mem_done  = mem_valid && (cnt == MEM_LAT-1);
  assign mem_rdata = mem[mem_addr[13:4]];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      cnt <= 0;
      for (int i = 0; i < 1024; i = i + 1) mem[i] <= '0;
    end else begin
      cnt <= (mem_valid && !mem_done) ? cnt + 1 : 0;
      if (mem_done && mem_we) mem[mem_addr[13:4]] <= mem_wdata;
    end

  // SWMR: if one cache has a line in M or E, no other cache may have it
  always_comb begin
    swmr_violation = 1'b0;
    for (int s = 0; s < SETS; s = s + 1)
      for (int a = 0; a < N; a = a + 1)
        for (int b = 0; b < N; b = b + 1)
          if (a != b
              && dbg_state[2*(SETS*a+s) +: 2] >= ST_E
              && dbg_state[2*(SETS*b+s) +: 2] != ST_I
              && dbg_tag[TAG_W*(SETS*a+s) +: TAG_W] == dbg_tag[TAG_W*(SETS*b+s) +: TAG_W])
            swmr_violation = 1'b1;
  end

  // An upgrade may only finish if that core still has the line in S
  always_comb begin
    upgr_violation = 1'b0;
    for (int c = 0; c < N; c = c + 1)
      if (dbg_bus_done[c] && dbg_bus_cmd[2*c +: 2] == BUS_UPGR
          && dbg_state[2*(SETS*c + req_idx(c)) +: 2] != ST_S)
        upgr_violation = 1'b1;
  end
  function automatic int req_idx(input int c);
    req_idx = 0;
    for (int b = 0; b < $clog2(SETS); b = b + 1)
      if (dut.bus_addr[32*c + 4 + b]) req_idx = req_idx + (1 << b);
  endfunction

`ifdef DUMP
  initial begin
    $dumpfile("mesi.fst");
    $dumpvars(0, tb_top);
  end
`endif
endmodule
