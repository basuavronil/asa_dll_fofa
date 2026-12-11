// Container FIFO for the Forwarding Fabric: stores whole containers (header + payload bytes).
module fofa_fifo #(
  parameter int BYTES = 2048,   // power of two
  parameter int MAXC  = 8       // power of two
) (
  input  logic        clk,
  input  logic        rst_n,
  // write
  input  logic        wr_start,
  input  logic [47:0] wr_hdr,
  input  logic        wr_ext,
  input  logic [9:0]  wr_len,
  input  logic        wr_valid,
  input  logic [7:0]  wr_data,
  input  logic        wr_last,
  output logic        wr_drop,        // pulse: container dropped (no room)
  // read
  output logic        avail,
  output logic [47:0] hdr,
  output logic        ext,
  output logic [9:0]  len,
  input  logic        rd_go,
  output logic        rd_valid,
  output logic [7:0]  rd_data,
  output logic        rd_last,
  input  logic        rd_ready
);
  localparam int AW = $clog2(BYTES);
  localparam int MW = $clog2(MAXC);
  logic [7:0]  mem [BYTES];
  logic [47:0] m_hdr [MAXC];
  logic        m_ext [MAXC];
  logic [9:0]  m_len [MAXC];
  logic [AW-1:0] wp, rp;
  logic [MW-1:0] mwp, mrp;
  logic [MW:0]   ncont;
  logic [AW:0]   used;
  logic          wr_act, wr_skip;
  logic [47:0]   t_hdr; logic t_ext; logic [9:0] t_len;
  logic          rd_act;
  logic [9:0]    rd_cnt;
  logic          commit, release_c;

  assign avail    = (ncont != '0);
  assign hdr      = m_hdr[mrp];
  assign ext      = m_ext[mrp];
  assign len      = m_len[mrp];
  assign rd_valid = rd_act;
  assign rd_data  = mem[rp];
  assign rd_last  = rd_act && (rd_cnt + 10'd1 == m_len[mrp]);
  assign commit     = wr_act && wr_valid && wr_last;
  assign release_c  = rd_act && rd_ready && rd_last;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wp <= '0; rp <= '0; mwp <= '0; mrp <= '0; ncont <= '0; used <= '0;
      wr_act <= 1'b0; wr_skip <= 1'b0; wr_drop <= 1'b0; rd_act <= 1'b0; rd_cnt <= '0;
      t_hdr <= '0; t_ext <= 1'b0; t_len <= '0;
    end else begin
      wr_drop <= 1'b0;
      if (wr_start) begin
        t_hdr <= wr_hdr; t_ext <= wr_ext; t_len <= wr_len;
        if ((used + (AW+1)'(wr_len) > (AW+1)'(BYTES)) || ncont == (MW+1)'(MAXC)) begin
          wr_skip <= 1'b1; wr_act <= 1'b0; wr_drop <= 1'b1;
        end else begin wr_skip <= 1'b0; wr_act <= 1'b1; end
      end
      if (wr_act && wr_valid) begin
        mem[wp] <= wr_data; wp <= wp + 1'b1;
        if (wr_last) begin
          m_hdr[mwp] <= t_hdr; m_ext[mwp] <= t_ext; m_len[mwp] <= t_len; mwp <= mwp + 1'b1;
          wr_act <= 1'b0;
        end
      end
      if (rd_go && avail && !rd_act) begin rd_act <= 1'b1; rd_cnt <= '0; end
      if (rd_act && rd_ready) begin
        rp <= rp + 1'b1; rd_cnt <= rd_cnt + 10'd1;
        if (rd_last) begin rd_act <= 1'b0; mrp <= mrp + 1'b1; end
      end
      ncont <= ncont + (commit ? 1 : 0) - (release_c ? 1 : 0);
      used  <= used + (commit ? (AW+1)'(t_len) : '0) - (release_c ? (AW+1)'(m_len[mrp]) : '0);
    end
  end
  logic unused_ok;
  assign unused_ok = &{1'b0, wr_skip};
endmodule
