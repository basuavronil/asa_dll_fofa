// Forwarding Fabric (5.3.4, 5.3.5): DataForwardQueue, OAMreturnQueue and the local OAM path.
// Classifier for containers delivered as RK_FWD by the RX decoder:
//   stream 0 and targetID0 == own nodeID -> local queue (oamFrameLocal, fed back into the DLL RX)
//   stream 0 otherwise                   -> OAMreturnQueue
//   any other stream                     -> DataForwardQueue
// The TX side answers DLP_TX ids whose stream type is 2 (data forward) or 3 (OAM return).
module dll_fofa
  import dll_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,
  input  logic [4:0]  node_id,
  // DLP_RX bus
  input  logic        rx_start,
  input  rx_kind_e    rx_kind,
  input  logic [47:0] rx_hdr,
  input  logic [2:0]  rx_hlen,
  input  logic [9:0]  rx_len,
  input  logic        rx_valid,
  input  logic [7:0]  rx_data,
  input  logic        rx_last,
  // DLP_TX bus
  input  logic        slot_req,
  input  logic [5:0]  slot_id,
  input  logic [1:0]  tx_stype [N_DLP],
  output logic        resp_valid,
  output tx_kind_e    resp_kind,
  output logic [47:0] fwd_hdr,
  output logic        fwd_ext,
  output logic        pl_valid,
  output logic [7:0]  pl_data,
  output logic        pl_last,
  // local OAM container into the DLL RX
  output logic        loc_valid,
  output logic [7:0]  loc_data,
  output logic        loc_last,
  output logic        loc_err,
  input  logic        loc_ready,
  output logic        ev_drop
);
  // ---------------- ingress classifier ----------------
  logic [1:0]  qsel;
  logic        qact;
  logic [5:0]  h_stream;
  logic [4:0]  h_t0;
  assign h_stream = {rx_hdr[12:8], rx_hdr[7]};
  assign h_t0     = {rx_hdr[17:16], rx_hdr[15:13]};

  logic [1:0] q_new;
  always_comb begin
    q_new = 2'd0;
    if (h_stream == 6'd0) q_new = (h_t0 == node_id) ? 2'd2 : 2'd1;
  end

  logic fwd_start;
  assign fwd_start = rx_start && (rx_kind == RK_FWD);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin qsel <= '0; qact <= 1'b0; end
    else begin
      if (fwd_start) begin qsel <= q_new; qact <= 1'b1; end
      else if (qact && rx_valid && rx_last) qact <= 1'b0;
    end
  end

  logic [2:0] drop;
  logic [2:0] f_avail, f_ext, f_rdgo, f_rdv, f_rdl, f_rdy;
  logic [47:0] f_hdr [3];
  logic [9:0]  f_len [3];
  logic [7:0]  f_rd [3];

  for (genvar q = 0; q < 3; q++) begin : g_q
    fofa_fifo #(.BYTES(2048), .MAXC(8)) u_f (
      .clk, .rst_n,
      .wr_start(fwd_start && q_new == 2'(q)), .wr_hdr(rx_hdr), .wr_ext(rx_hlen == 3'd6), .wr_len(rx_len),
      .wr_valid(rx_valid && qact && qsel == 2'(q)), .wr_data(rx_data), .wr_last(rx_last),
      .wr_drop(drop[q]),
      .avail(f_avail[q]), .hdr(f_hdr[q]), .ext(f_ext[q]), .len(f_len[q]),
      .rd_go(f_rdgo[q]), .rd_valid(f_rdv[q]), .rd_data(f_rd[q]), .rd_last(f_rdl[q]), .rd_ready(f_rdy[q]));
  end
  assign ev_drop = |drop;

  // ---------------- DLP_TX client ----------------
  logic        slot_q, own_q, have_q;
  logic [0:0]  sel_q;                  // 0 data queue, 1 OAM return queue
  logic [1:0]  st_now;
  logic        have_now;
  logic        sel_now;
  assign st_now   = tx_stype[slot_id];
  assign sel_now  = (st_now == 2'd3);
  assign have_now = (st_now == 2'd2 && f_avail[0]) || (st_now == 2'd3 && f_avail[1]);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin slot_q <= 1'b0; own_q <= 1'b0; have_q <= 1'b0; sel_q <= 1'b0; end
    else begin
      slot_q <= slot_req && (slot_id != 6'd0);
      own_q  <= (st_now == 2'd2) || (st_now == 2'd3);
      have_q <= have_now; sel_q <= sel_now;
    end
  end

  assign resp_valid = slot_q && own_q;
  assign resp_kind  = have_q ? K_FWD : K_YIELD;
  assign fwd_hdr    = f_hdr[sel_q ? 1 : 0];
  assign fwd_ext    = f_ext[sel_q ? 1 : 0];
  assign pl_valid   = f_rdv[0] | f_rdv[1];
  assign pl_data    = f_rdv[1] ? f_rd[1] : f_rd[0];
  assign pl_last    = (f_rdv[0] & f_rdl[0]) | (f_rdv[1] & f_rdl[1]);
  assign f_rdgo[0]  = resp_valid && have_q && !sel_q;
  assign f_rdgo[1]  = resp_valid && have_q &&  sel_q;
  assign f_rdy[1:0] = 2'b11;

  // ---------------- local path ----------------
  typedef enum logic [1:0] { L_IDLE, L_HDR, L_GO, L_PAY } lst_e;
  lst_e       lst;
  logic [2:0] lidx, lhl;
  logic [47:0] lhdr;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin lst <= L_IDLE; lidx <= '0; lhl <= 3'd4; lhdr <= '0; end
    else case (lst)
      L_IDLE: if (f_avail[2]) begin lhdr <= f_hdr[2]; lhl <= f_ext[2] ? 3'd6 : 3'd4; lidx <= '0; lst <= L_HDR; end
      L_HDR: if (loc_ready) begin
        if (lidx + 3'd1 == lhl) lst <= L_GO; else lidx <= lidx + 3'd1;
      end
      L_GO:  lst <= L_PAY;
      L_PAY: if (f_rdv[2] && f_rdl[2] && loc_ready) lst <= L_IDLE;
      default: lst <= L_IDLE;
    endcase
  end
  assign f_rdgo[2] = (lst == L_GO);
  assign f_rdy[2]  = (lst == L_PAY) && loc_ready;
  assign loc_valid = (lst == L_HDR) || ((lst == L_PAY) && f_rdv[2]);
  assign loc_data  = (lst == L_HDR) ? lhdr[8*lidx +: 8] : f_rd[2];
  assign loc_last  = (lst == L_PAY) && f_rdl[2];
  assign loc_err   = 1'b0;

  logic unused_ok;
  assign unused_ok = &{1'b0, f_rdv[2], f_len[0], f_len[1], f_len[2], rx_len};
endmodule
