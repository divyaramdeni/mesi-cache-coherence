package mesi_pkg;
  localparam int LINE_W = 128;   // 16-byte line = 4 words of 32 bits

  // Line states
  localparam logic [1:0] ST_I = 2'd0,
                         ST_S = 2'd1,
                         ST_E = 2'd2,
                         ST_M = 2'd3;

  // Bus commands
  localparam logic [1:0] BUS_RD   = 2'd0,
                         BUS_RDX  = 2'd1,
                         BUS_UPGR = 2'd2,
                         BUS_WB   = 2'd3;
endpackage

