module hit_fifo (
    input  logic         wr_clk,   // write clock: 125 MHz
    input  logic         rd_clk,   // read clock: 62.5 MHz
    input  logic         reset,

    input  logic [191:0] din,
    input  logic         wr_en,

    input  logic         rd_en,
    output logic [63:0]  dout,

    output logic         empty,    // rd_clk domain
    output logic         full      // wr_clk domain
);

    // ------------------------------------------------------------------------
    // Logical organization: 256 x 192-bit hit FIFO.
    //
    // One write stores one complete 192-bit hit in one wr_clk cycle:
    //   din[191:128] -> mem0[row]
    //   din[127: 64] -> mem1[row]
    //   din[ 63:  0] -> mem2[row]
    //
    // One read removes one 64-bit word in the rd_clk domain. Therefore one
    // complete hit takes three accepted reads.
    //
    // The FIFO crosses from wr_clk to rd_clk as an asynchronous FIFO.  Only
    // the row pointers cross clock domains.  The pointers are converted to
    // Gray code and passed through two-flop synchronizers before use in the
    // opposite clock domain.
    //
    // The BRAM data themselves do not pass through synchronizers.  The three
    // memory banks are written with wr_clk and read with rd_clk.
    //
    // Logical read order:
    //   word 0 -> din[191:128]
    //   word 1 -> din[127: 64]
    //   word 2 -> din[ 63:  0]
    // ------------------------------------------------------------------------
    localparam int HIT_DEPTH      = 256;
    localparam int ROW_ADDR_WIDTH = $clog2(HIT_DEPTH);
    localparam int PTR_WIDTH      = ROW_ADDR_WIDTH + 1;

    // 256 x 64 bits fits in one RAMB36 per bank.  Three banks allow a complete
    // 192-bit hit to be written in parallel on one wr_clk edge.
    (* ram_style = "block" *)
    logic [63:0] mem0 [0:HIT_DEPTH-1];

    (* ram_style = "block" *)
    logic [63:0] mem1 [0:HIT_DEPTH-1];

    (* ram_style = "block" *)
    logic [63:0] mem2 [0:HIT_DEPTH-1];

    // ------------------------------------------------------------------------
    // Write-domain pointers.
    // wr_bin points to the next row to be written.
    // ------------------------------------------------------------------------
    logic [PTR_WIDTH-1:0] wr_bin;
    logic [PTR_WIDTH-1:0] wr_gray;
    logic [PTR_WIDTH-1:0] wr_bin_next;
    logic [PTR_WIDTH-1:0] wr_gray_next;

    // ------------------------------------------------------------------------
    // Read-domain pointers.
    // rd_bin points to the current hit row. rd_word selects one of the three
    // 64-bit words in that row. The row pointer advances only after word 2.
    // ------------------------------------------------------------------------
    logic [PTR_WIDTH-1:0] rd_bin;
    logic [PTR_WIDTH-1:0] rd_gray;
    logic [PTR_WIDTH-1:0] rd_bin_next;
    logic [PTR_WIDTH-1:0] rd_gray_next;
    logic [1:0]           rd_word;

    // Gray-code pointer synchronizers.
    // ASYNC_REG tells implementation tools that these registers form CDC
    // synchronizer chains.
    (* ASYNC_REG = "TRUE" *) logic [PTR_WIDTH-1:0] rd_gray_sync1;
    (* ASYNC_REG = "TRUE" *) logic [PTR_WIDTH-1:0] rd_gray_sync2;

    (* ASYNC_REG = "TRUE" *) logic [PTR_WIDTH-1:0] wr_gray_sync1;
    (* ASYNC_REG = "TRUE" *) logic [PTR_WIDTH-1:0] wr_gray_sync2;

    logic write_accept;
    logic read_accept;
    logic read_last_word;

    logic full_next;
    logic empty_next;

    assign write_accept  = wr_en && !full;
    assign read_accept   = rd_en && !empty;
    assign read_last_word = read_accept && (rd_word == 2'd2);

    // Advance the write pointer by one complete hit row.
    assign wr_bin_next  = wr_bin + write_accept;
    assign wr_gray_next = (wr_bin_next >> 1) ^ wr_bin_next;

    // Advance the read row pointer only after the third 64-bit word is read.
    assign rd_bin_next  = rd_bin + read_last_word;
    assign rd_gray_next = (rd_bin_next >> 1) ^ rd_bin_next;

    // Standard asynchronous-FIFO full test for a power-of-two depth.
    // In Gray code, a full FIFO is detected by comparing the next write
    // pointer with the synchronized read pointer with its top two bits
    // inverted.
    assign full_next =
        (wr_gray_next ==
         {~rd_gray_sync2[PTR_WIDTH-1:PTR_WIDTH-2],
           rd_gray_sync2[PTR_WIDTH-3:0]});

    // Empty when the next read-row pointer catches the synchronized write
    // pointer.  Synchronizer latency makes empty/full conservative, which is
    // safe: a newly written row may become visible to the read side a little
    // later, and a newly freed row may become visible to the write side a
    // little later.
    assign empty_next = (rd_gray_next == wr_gray_sync2);

    // ------------------------------------------------------------------------
    // Write clock domain
    // ------------------------------------------------------------------------
    always_ff @(posedge wr_clk) begin
        if (reset) begin
            wr_bin  <= '0;
            wr_gray <= '0;
            full    <= 1'b0;
        end else begin
            if (write_accept) begin
                mem0[wr_bin[ROW_ADDR_WIDTH-1:0]] <= din[191:128];
                mem1[wr_bin[ROW_ADDR_WIDTH-1:0]] <= din[127:64];
                mem2[wr_bin[ROW_ADDR_WIDTH-1:0]] <= din[63:0];
            end

            wr_bin  <= wr_bin_next;
            wr_gray <= wr_gray_next;
            full    <= full_next;
        end
    end

    // Synchronize read pointer into write clock domain.
    always_ff @(posedge wr_clk) begin
        if (reset) begin
            rd_gray_sync1 <= '0;
            rd_gray_sync2 <= '0;
        end else begin
            rd_gray_sync1 <= rd_gray;
            rd_gray_sync2 <= rd_gray_sync1;
        end
    end

    // ------------------------------------------------------------------------
    // Read clock domain
    // ------------------------------------------------------------------------
    always_ff @(posedge rd_clk) begin
        if (reset) begin
            rd_bin  <= '0;
            rd_gray <= '0;
            rd_word <= '0;
            dout    <= '0;
            empty   <= 1'b1;
        end else begin
            // BRAM read is synchronous. When read_accept is true at this edge,
            // dout updates after the edge and is therefore consumed by normal
            // rd_clk-domain logic on the following clock cycle.
            if (read_accept) begin
                case (rd_word)
                    2'd0:    dout <= mem0[rd_bin[ROW_ADDR_WIDTH-1:0]];
                    2'd1:    dout <= mem1[rd_bin[ROW_ADDR_WIDTH-1:0]];
                    default: dout <= mem2[rd_bin[ROW_ADDR_WIDTH-1:0]];
                endcase

                if (rd_word == 2'd2)
                    rd_word <= '0;
                else
                    rd_word <= rd_word + 1'b1;
            end

            rd_bin  <= rd_bin_next;
            rd_gray <= rd_gray_next;
            empty   <= empty_next;
        end
    end

    // Synchronize write pointer into read clock domain.
    always_ff @(posedge rd_clk) begin
        if (reset) begin
            wr_gray_sync1 <= '0;
            wr_gray_sync2 <= '0;
        end else begin
            wr_gray_sync1 <= wr_gray;
            wr_gray_sync2 <= wr_gray_sync1;
        end
    end

endmodule
