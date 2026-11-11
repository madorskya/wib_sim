`timescale 1ns/1ps

module tb_hit_fifo;

    localparam time WR_CLK_PERIOD = 8ns;    // 125 MHz
    localparam time RD_CLK_PERIOD = 16ns;   // 62.5 MHz
    localparam time RD_CLK_PHASE  = 2ns;    // avoid coincident clock edges

    localparam int HIT_DEPTH          = 256;
    localparam int PTR_WIDTH          = $clog2(HIT_DEPTH) + 1;
    localparam int SMALL_BURST_HITS   = 4;
    localparam int POST_EMPTY_HITS    = 32;
    localparam int RANDOM_WR_CYCLES   = 4000;
    localparam int RANDOM_RD_CYCLES   = 2000;
    localparam int FLAG_TIMEOUT_CYCLES = 16;

    logic         wr_clk;
    logic         rd_clk;
    logic         reset;

    logic [191:0] din;
    logic         wr_en;

    logic         rd_en;
    logic [63:0]  dout;

    logic         empty;
    logic         full;

    // ------------------------------------------------------------------------
    // DUT
    // ------------------------------------------------------------------------
    hit_fifo dut (
        .wr_clk (wr_clk),
        .rd_clk (rd_clk),
        .reset  (reset),

        .din    (din),
        .wr_en  (wr_en),

        .rd_en  (rd_en),
        .dout   (dout),

        .empty  (empty),
        .full   (full)
    );

    // ------------------------------------------------------------------------
    // Independent clocks.
    // The phase offset makes the RTL test independent of coincident edges.
    // ------------------------------------------------------------------------
    initial begin
        wr_clk = 1'b0;
        forever #(WR_CLK_PERIOD/2) wr_clk = ~wr_clk;
    end

    initial begin
        rd_clk = 1'b0;
        #(RD_CLK_PHASE);
        forever #(RD_CLK_PERIOD/2) rd_clk = ~rd_clk;
    end

    // ------------------------------------------------------------------------
    // Counter-stream scoreboard.
    //
    // Every accepted 192-bit write contains three consecutive 64-bit values:
    //
    //     din[191:128] = N
    //     din[127: 64] = N + 1
    //     din[ 63:  0] = N + 2
    //
    // The next accepted hit starts at N + 3.  Therefore accepted FIFO reads
    // must produce the continuous sequence 0, 1, 2, 3, ... with no missing,
    // duplicated, or reordered words, even across FULL and EMPTY intervals.
    // ------------------------------------------------------------------------
    logic [63:0] next_write_word;
    logic [63:0] expected_read_word;

    longint unsigned accepted_hit_writes;
    longint unsigned accepted_word_reads;
    longint unsigned blocked_write_attempts;
    longint unsigned blocked_read_attempts;

    logic sampled_write_accept;
    logic sampled_read_accept;

    // Write-side scoreboard.  The source counter advances only when the FIFO
    // actually accepts a complete hit.
    always @(posedge wr_clk) begin
        if (reset) begin
            next_write_word       = 64'd0;
            accepted_hit_writes   = 0;
            blocked_write_attempts = 0;
            sampled_write_accept  = 1'b0;
        end else begin
            sampled_write_accept = wr_en && !full;

            if (wr_en && full)
                blocked_write_attempts = blocked_write_attempts + 1;

            if (sampled_write_accept) begin
                if (din[191:128] !== next_write_word ||
                    din[127:64]  !== (next_write_word + 64'd1) ||
                    din[63:0]    !== (next_write_word + 64'd2)) begin
                    $fatal(1,
                        "[%0t] WRITE DATA ERROR: expected {%0d,%0d,%0d}, got {%0d,%0d,%0d}",
                        $time,
                        next_write_word,
                        next_write_word + 64'd1,
                        next_write_word + 64'd2,
                        din[191:128], din[127:64], din[63:0]);
                end

                next_write_word      = next_write_word + 64'd3;
                accepted_hit_writes  = accepted_hit_writes + 1;
            end
        end
    end

    // Read-side scoreboard.  hit_fifo has a synchronous/registered BRAM read.
    // If rd_en && !empty is sampled at this rd_clk edge, dout updates after
    // this edge.  #1ps places the check after the DUT nonblocking assignment.
    always @(posedge rd_clk) begin
        if (reset) begin
            expected_read_word   = 64'd0;
            accepted_word_reads  = 0;
            blocked_read_attempts = 0;
            sampled_read_accept  = 1'b0;
        end else begin
            sampled_read_accept = rd_en && !empty;

            if (rd_en && empty)
                blocked_read_attempts = blocked_read_attempts + 1;

            #1ps;

            if (sampled_read_accept) begin
                if (dout !== expected_read_word) begin
                    $fatal(1,
                        "[%0t] FIFO DATA ERROR: expected word %0d (0x%016h), got %0d (0x%016h)",
                        $time,
                        expected_read_word, expected_read_word,
                        dout, dout);
                end

                expected_read_word  = expected_read_word + 64'd1;
                accepted_word_reads = accepted_word_reads + 1;
            end
        end
    end

    // ------------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------------
    task automatic prepare_next_hit;
        begin
            din = {
                next_write_word,
                next_write_word + 64'd1,
                next_write_word + 64'd2
            };
        end
    endtask

    task automatic wait_until_not_empty;
        int n;
        begin
            n = 0;
            while (empty) begin
                @(posedge rd_clk);
                #1ps;
                n = n + 1;
                if (n > FLAG_TIMEOUT_CYCLES)
                    $fatal(1, "[%0t] Timeout waiting for EMPTY to deassert", $time);
            end
        end
    endtask

    task automatic wait_until_not_full;
        int n;
        begin
            n = 0;
            while (full) begin
                @(posedge wr_clk);
                #1ps;
                n = n + 1;
                if (n > FLAG_TIMEOUT_CYCLES)
                    $fatal(1, "[%0t] Timeout waiting for FULL to deassert", $time);
            end
        end
    endtask

    task automatic wait_until_full;
        int n;
        begin
            n = 0;
            while (!full) begin
                @(posedge wr_clk);
                #1ps;
                n = n + 1;
                if (n > FLAG_TIMEOUT_CYCLES)
                    $fatal(1, "[%0t] Timeout waiting for FULL to assert", $time);
            end
        end
    endtask

    task automatic drain_to_empty;
        begin
            @(negedge rd_clk);
            rd_en = 1'b1;

            while (!empty)
                @(negedge rd_clk);

            rd_en = 1'b0;

            // The last accepted read has already been checked just after the
            // preceding rd_clk rising edge.  Confirm the final flag state.
            @(posedge rd_clk);
            #1ps;
            if (!empty)
                $fatal(1, "[%0t] FIFO failed to remain EMPTY after drain", $time);
        end
    endtask

    // ------------------------------------------------------------------------
    // Main test
    // ------------------------------------------------------------------------
    initial begin : stimulus
        int i;
        longint unsigned writes_before;
        longint unsigned reads_before;
        longint unsigned blocked_writes_before;
        longint unsigned blocked_reads_before;
        logic [63:0] write_counter_before;
        logic [63:0] read_counter_before;
        logic [63:0] dout_before;
        logic [PTR_WIDTH-1:0] wr_ptr_before;
        logic [PTR_WIDTH-1:0] rd_ptr_before;
        logic [1:0] rd_word_before;

        reset = 1'b1;
        wr_en = 1'b0;
        rd_en = 1'b0;
        din   = '0;

        // Synchronous reset in both domains.  Holding reset through several
        // rd_clk edges also guarantees many wr_clk reset edges.
        repeat (5) @(posedge rd_clk);
        @(negedge wr_clk);
        reset = 1'b0;

        // Let both domains execute once after reset release.
        @(posedge wr_clk);
        @(posedge rd_clk);
        #1ps;

        if (full)
            $fatal(1, "[%0t] FULL asserted after reset", $time);
        if (!empty)
            $fatal(1, "[%0t] EMPTY not asserted after reset", $time);

        // --------------------------------------------------------------------
        // Phase 1: EMPTY blocks reads.
        // Keep rd_en asserted while no data exist.  No read may be accepted,
        // read pointer/word selector must stop, and dout must not change.
        // --------------------------------------------------------------------
        $display("[%0t] Phase 1: EMPTY blocks reads", $time);

        reads_before         = accepted_word_reads;
        blocked_reads_before = blocked_read_attempts;
        read_counter_before  = expected_read_word;
        rd_ptr_before        = dut.rd_bin;
        rd_word_before       = dut.rd_word;
        dout_before          = dout;

        @(negedge rd_clk);
        rd_en = 1'b1;

        repeat (10) begin
            @(posedge rd_clk);
            #1ps;
            if (!empty)
                $fatal(1, "[%0t] FIFO unexpectedly left EMPTY state", $time);
            if (dut.rd_bin !== rd_ptr_before || dut.rd_word !== rd_word_before)
                $fatal(1, "[%0t] Read pointer advanced while FIFO was EMPTY", $time);
            if (dout !== dout_before)
                $fatal(1, "[%0t] dout changed while FIFO was EMPTY", $time);
        end

        @(negedge rd_clk);
        rd_en = 1'b0;

        if (accepted_word_reads != reads_before)
            $fatal(1, "[%0t] A read was accepted while FIFO was EMPTY", $time);
        if (expected_read_word !== read_counter_before)
            $fatal(1, "[%0t] Read counter advanced while FIFO was EMPTY", $time);
        if (blocked_read_attempts == blocked_reads_before)
            $fatal(1, "[%0t] EMPTY test did not exercise blocked read attempts", $time);

        // --------------------------------------------------------------------
        // Phase 2: resume after EMPTY and verify data integrity.
        // Write a small burst.  EMPTY may stay high for a few rd_clk cycles
        // because the write pointer crosses a two-FF synchronizer.  Once it
        // clears, read everything back and verify the continuous counter.
        // --------------------------------------------------------------------
        $display("[%0t] Phase 2: write/read resume after EMPTY", $time);

        writes_before = accepted_hit_writes;

        for (i = 0; i < SMALL_BURST_HITS; i = i + 1) begin
            @(negedge wr_clk);
            prepare_next_hit();
            wr_en = 1'b1;
        end

        @(negedge wr_clk);
        wr_en = 1'b0;

        // Allow the final write edge to occur before checking the count.
        @(posedge wr_clk);
        #1ps;

        if (accepted_hit_writes != writes_before + SMALL_BURST_HITS)
            $fatal(1, "[%0t] Small-burst write count mismatch", $time);

        wait_until_not_empty();
        drain_to_empty();

        if (expected_read_word !== next_write_word)
            $fatal(1,
                "[%0t] Stream mismatch after EMPTY restart: wrote through %0d, read through %0d",
                $time, next_write_word, expected_read_word);

        // --------------------------------------------------------------------
        // Phase 3: fill the FIFO completely.
        // Start from EMPTY, disable reads, and continuously present new hits.
        // Exactly HIT_DEPTH hits must be accepted before FULL asserts.
        // --------------------------------------------------------------------
        $display("[%0t] Phase 3: fill FIFO to FULL", $time);

        if (!empty)
            $fatal(1, "[%0t] FIFO must be EMPTY before full-depth test", $time);

        writes_before = accepted_hit_writes;

        @(negedge wr_clk);
        prepare_next_hit();
        wr_en = 1'b1;

        while (!full) begin
            @(negedge wr_clk);
            if (!full)
                prepare_next_hit();
        end

        // FULL asserted after the write edge that accepted the final row.
        if (accepted_hit_writes != writes_before + HIT_DEPTH)
            $fatal(1,
                "[%0t] FIFO depth error: accepted %0d hits, expected %0d",
                $time,
                accepted_hit_writes - writes_before,
                HIT_DEPTH);

        // --------------------------------------------------------------------
        // Phase 4: FULL blocks writes.
        // Deliberately KEEP wr_en asserted while FULL.  The source counter and
        // DUT write pointer must stop.  No hit may be lost: the same pending
        // counter value will be used again when writing resumes.
        // --------------------------------------------------------------------
        $display("[%0t] Phase 4: FULL blocks writes", $time);

        write_counter_before   = next_write_word;
        writes_before          = accepted_hit_writes;
        blocked_writes_before  = blocked_write_attempts;
        wr_ptr_before          = dut.wr_bin;

        // Present the next candidate hit but intentionally request writes
        // while full.  It must not be accepted.
        @(negedge wr_clk);
        prepare_next_hit();
        wr_en = 1'b1;

        repeat (10) begin
            @(posedge wr_clk);
            #1ps;
            if (!full)
                $fatal(1, "[%0t] FIFO unexpectedly deasserted FULL with no reads", $time);
            if (dut.wr_bin !== wr_ptr_before)
                $fatal(1, "[%0t] Write pointer advanced while FIFO was FULL", $time);
            if (next_write_word !== write_counter_before)
                $fatal(1, "[%0t] Source counter advanced while FIFO was FULL", $time);
        end

        @(negedge wr_clk);
        wr_en = 1'b0;

        if (accepted_hit_writes != writes_before)
            $fatal(1, "[%0t] A write was accepted while FIFO was FULL", $time);
        if (blocked_write_attempts == blocked_writes_before)
            $fatal(1, "[%0t] FULL test did not exercise blocked write attempts", $time);

        // --------------------------------------------------------------------
        // Phase 5: free exactly one hit, then resume writing.
        // One row is not released until all three 64-bit words are read.
        // FULL must stay asserted through the first two reads.  After the third
        // read, FULL clears only after the read pointer crosses into wr_clk.
        // Then one pending hit is written and the FIFO becomes FULL again.
        // --------------------------------------------------------------------
        $display("[%0t] Phase 5: FULL -> read one hit -> resume write", $time);

        for (i = 0; i < 3; i = i + 1) begin
            @(negedge rd_clk);
            rd_en = 1'b1;
            @(posedge rd_clk);
            #1ps;

            if ((i < 2) && !full)
                $fatal(1,
                    "[%0t] FULL cleared before all three words of one hit were read",
                    $time);
        end

        @(negedge rd_clk);
        rd_en = 1'b0;

        wait_until_not_full();

        writes_before = accepted_hit_writes;

        // next_write_word still points to the hit that could not be written
        // while FULL.  Write exactly that hit now.
        @(negedge wr_clk);
        prepare_next_hit();
        wr_en = 1'b1;

        @(posedge wr_clk);
        #1ps;

        if (accepted_hit_writes != writes_before + 1)
            $fatal(1, "[%0t] Write did not resume correctly after FULL", $time);

        if (!full)
            wait_until_full();

        @(negedge wr_clk);
        wr_en = 1'b0;

        // --------------------------------------------------------------------
        // Phase 6: drain from FULL all the way to EMPTY.
        // Data must remain continuous across the blocked-write interval and
        // the resumed write.  At EMPTY, reads must equal all written words.
        // --------------------------------------------------------------------
        $display("[%0t] Phase 6: drain FIFO to EMPTY and verify stream", $time);

        drain_to_empty();

        if (expected_read_word !== next_write_word)
            $fatal(1,
                "[%0t] End-of-stream mismatch after FULL cycle: wrote through %0d, read through %0d",
                $time, next_write_word, expected_read_word);

        if (accepted_word_reads != 3 * accepted_hit_writes)
            $fatal(1,
                "[%0t] Count mismatch after FULL cycle: writes=%0d hits, reads=%0d words",
                $time, accepted_hit_writes, accepted_word_reads);

        // --------------------------------------------------------------------
        // Phase 7: EMPTY blocks reads again after a complete FULL->EMPTY cycle.
        // This explicitly checks that read control stops after substantial
        // pointer movement/wraparound, not just immediately after reset.
        // --------------------------------------------------------------------
        $display("[%0t] Phase 7: EMPTY blocks reads after full drain", $time);

        reads_before         = accepted_word_reads;
        blocked_reads_before = blocked_read_attempts;
        read_counter_before  = expected_read_word;
        rd_ptr_before        = dut.rd_bin;
        rd_word_before       = dut.rd_word;
        dout_before          = dout;

        @(negedge rd_clk);
        rd_en = 1'b1;

        repeat (10) begin
            @(posedge rd_clk);
            #1ps;
            if (!empty)
                $fatal(1, "[%0t] FIFO unexpectedly left EMPTY state", $time);
            if (dut.rd_bin !== rd_ptr_before || dut.rd_word !== rd_word_before)
                $fatal(1, "[%0t] Read pointer advanced while FIFO was EMPTY", $time);
            if (dout !== dout_before)
                $fatal(1, "[%0t] dout changed during EMPTY hold", $time);
        end

        @(negedge rd_clk);
        rd_en = 1'b0;

        if (accepted_word_reads != reads_before ||
            expected_read_word !== read_counter_before)
            $fatal(1, "[%0t] Read state changed while FIFO was EMPTY", $time);

        if (blocked_read_attempts == blocked_reads_before)
            $fatal(1, "[%0t] Final EMPTY test did not exercise blocked reads", $time);

        // --------------------------------------------------------------------
        // Phase 8: restart after EMPTY with another burst.
        // The scoreboard counters are intentionally NOT reset, so the first
        // word after the EMPTY interval must continue exactly where the stream
        // stopped.  This catches stale data and restart/order errors.
        // --------------------------------------------------------------------
        $display("[%0t] Phase 8: resume again after EMPTY", $time);

        writes_before = accepted_hit_writes;

        for (i = 0; i < POST_EMPTY_HITS; i = i + 1) begin
            @(negedge wr_clk);
            prepare_next_hit();
            wr_en = 1'b1;
        end

        @(negedge wr_clk);
        wr_en = 1'b0;

        @(posedge wr_clk);
        #1ps;

        if (accepted_hit_writes != writes_before + POST_EMPTY_HITS)
            $fatal(1, "[%0t] Post-EMPTY refill write-count mismatch", $time);

        wait_until_not_empty();
        drain_to_empty();

        if (expected_read_word !== next_write_word)
            $fatal(1,
                "[%0t] Stream mismatch after second EMPTY restart: wrote through %0d, read through %0d",
                $time, next_write_word, expected_read_word);

        // --------------------------------------------------------------------
        // Phase 9: asynchronous randomized traffic.
        // The two drivers operate on their own clock domains.  The same
        // counter-stream scoreboard checks ordering and integrity throughout.
        // --------------------------------------------------------------------
        $display("[%0t] Phase 9: randomized dual-clock traffic", $time);

        fork
            begin : random_writer
                for (i = 0; i < RANDOM_WR_CYCLES; i = i + 1) begin
                    @(negedge wr_clk);
                    if ($urandom_range(0, 99) < 12) begin
                        prepare_next_hit();
                        wr_en = 1'b1;
                    end else begin
                        wr_en = 1'b0;
                    end
                end
                @(negedge wr_clk);
                wr_en = 1'b0;
            end

            begin : random_reader
                int j;
                for (j = 0; j < RANDOM_RD_CYCLES; j = j + 1) begin
                    @(negedge rd_clk);
                    rd_en = ($urandom_range(0, 99) < 65);
                end
                @(negedge rd_clk);
                rd_en = 1'b0;
            end
        join

        // Stop writes and drain whatever remains.  If the FIFO is temporarily
        // reporting EMPTY because the last write pointer has not crossed the
        // synchronizer yet, allow enough rd_clk cycles for it to become visible.
        @(negedge wr_clk);
        wr_en = 1'b0;

        repeat (4) @(posedge rd_clk);
        #1ps;

        if (!empty)
            drain_to_empty();
        else begin
            // One more synchronizer margin before declaring the stream done.
            repeat (3) @(posedge rd_clk);
            #1ps;
            if (!empty)
                drain_to_empty();
        end

        if (expected_read_word !== next_write_word)
            $fatal(1,
                "[%0t] Final stream mismatch: wrote through %0d, read through %0d",
                $time, next_write_word, expected_read_word);

        if (accepted_word_reads != 3 * accepted_hit_writes)
            $fatal(1,
                "[%0t] Final count mismatch: writes=%0d hits, reads=%0d words",
                $time, accepted_hit_writes, accepted_word_reads);

        $display("");
        $display("============================================================");
        $display("PASS: dual-clock hit_fifo test completed successfully");
        $display("      accepted hit writes    : %0d", accepted_hit_writes);
        $display("      accepted word reads    : %0d", accepted_word_reads);
        $display("      blocked write attempts : %0d", blocked_write_attempts);
        $display("      blocked read attempts  : %0d", blocked_read_attempts);
        $display("      final counter          : %0d", next_write_word);
        $display("============================================================");
        $display("");

        $finish;
    end

    // ------------------------------------------------------------------------
    // Watchdog
    // ------------------------------------------------------------------------
    initial begin
        #2ms;
        $fatal(1, "Simulation watchdog timeout");
    end

endmodule
