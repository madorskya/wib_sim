`timescale 1ns/1ps

module tb_trigger_primitive_generator;

    import tpg_types_pkg::*;

    // ------------------------------------------------------------------------
    // Parameters
    // ------------------------------------------------------------------------
    localparam int HIT_THRESHOLD_WIDTH = 8;
    localparam int HIT_THRESHOLD       = 51;
    localparam int MIN_WIDTH           = 1;

    localparam int NUM_CHANNELS        = 64;
    localparam int NUM_DATA_FRAMES     = 5000;
    localparam int FLUSH_FRAMES        = 200;

    localparam time CLK125_PERIOD       = 8ns;   // 125 MHz
    localparam time CLK62P5_PERIOD      = 16ns;  // 62.5 MHz

    // Keep a fixed non-zero phase offset between the two clocks in RTL
    // simulation. The async FIFO must not depend on their relative phase.
    localparam time CLK62P5_PHASE       = 2ns;

    // Constant TP metadata used by this testbench.
    localparam logic [TP_VERSION_WIDTH-1:0] VERSION  = 8'h03;
    localparam logic [TP_DETID_WIDTH-1:0]   DETID    = 8'hA5;
    localparam logic [GROUP_ID_WIDTH-1:0]   GROUPID  = 3'd5;
    localparam logic [BOARD_ID_WIDTH-1:0]   BOARDID  = 3'd3;

    localparam logic [TIMESTAMP_WIDTH-1:0] TIMESTAMP_START =
        64'h1234_5678_9ABC_F380;
    localparam logic [TIMESTAMP_WIDTH-1:0] TIMESTAMP_FRAME_STEP =
        64'd32;

    // ADC64.dat was generated with:
    //   baseline(channel) = 4992 + 100*channel
    localparam int BASELINE_0          = 4992;
    localparam int BASELINE_STEP       = 100;

    // Easy-to-recognize value used on adc_in when aligned = 0.
    // This value is never supposed to be latched by the TPG.
    localparam logic [ADC_WIDTH-1:0] INVALID_ADC_MARKER = 14'h3A5A;

    // ------------------------------------------------------------------------
    // DUT signals
    // ------------------------------------------------------------------------
    logic clk125;
    logic clk62p5;
    logic reset;

    logic [ADC_WIDTH-1:0] adc_in [0:NUM_CHANNELS-1];
    logic                 aligned;
    logic [TIMESTAMP_WIDTH-1:0] timestamp_in;

    logic [TIMESTAMP_WIDTH-1:0]          timestamp_counter;
    logic [TP_VERSION_WIDTH-1:0]         version;
    logic [TP_DETID_WIDTH-1:0]           detid;
    logic [GROUP_ID_WIDTH-1:0]           groupid;
    logic [BOARD_ID_WIDTH-1:0]           boardid;

    logic [HIT_THRESHOLD_WIDTH-1:0] hit_threshold;

    logic                 fifo_rd_en;
    logic [63:0]          fifo_data;
    logic                 fifo_empty;
    logic                 fifo_full;
    logic                 fifo_read_accepted_tb;

    // ------------------------------------------------------------------------
    // Reconstructed hit outputs, one set for each ADC channel.
    //
    // hit_valid[ch] is a one-clock pulse when one complete 3-word hit record
    // for channel ch has been reconstructed from the FIFO.
    // ------------------------------------------------------------------------
    logic                                hit_valid [0:NUM_CHANNELS-1];
    logic [7:0]                          hit_version [0:NUM_CHANNELS-1];
    logic [TIMESTAMP_WIDTH-1:0]          hit_timestamp [0:NUM_CHANNELS-1];
    logic signed [HIT_SUM_WIDTH-1:0]     hit_SADC [0:NUM_CHANNELS-1];
    logic        [HIT_TIME_WIDTH-1:0]    hit_peakTime [0:NUM_CHANNELS-1];
    logic        [HIT_TIME_WIDTH-1:0]    hit_width [0:NUM_CHANNELS-1];
    logic signed [HIT_IN_WIDTH-1:0]      hit_peakCharge [0:NUM_CHANNELS-1];

    integer hit_count [0:NUM_CHANNELS-1];

`define DEBUG
`ifdef DEBUG
    // ------------------------------------------------------------------------
    // Per-channel debug waveforms
    //
    // The TPG contains one shared combinational processing engine. Each clock
    // processes the channel selected by dut.channel_index. The arrays below
    // convert those serialized signals into 64 ordinary per-channel waveforms.
    //
    // init_ped debug fields are captured from init_ped_state_next, so they show
    // the stored state after the current ADC sample is processed. raw_init,
    // absrs_init, hit_enable, and adc_after_init are captured directly from the
    // DUT and therefore show the controls/data actually applied on that sample.
    // ------------------------------------------------------------------------

    // ADC / init_ped startup trace.
    logic [ADC_WIDTH-1:0]                    debug_adc_in [0:NUM_CHANNELS-1];
    logic [ADC_WIDTH-1:0]                    debug_adc_after_init [0:NUM_CHANNELS-1];

    logic [INIT_PED_STATE_WIDTH-1:0]         debug_init_state [0:NUM_CHANNELS-1];
    init_ped_mode_t                          debug_init_mode [0:NUM_CHANNELS-1];
    logic [ADC_WIDTH-1:0]                    debug_init_pedestal [0:NUM_CHANNELS-1];
    logic [INIT_PED_BLOCK_COUNT_WIDTH-1:0]   debug_init_sample_count [0:NUM_CHANNELS-1];
    logic signed [INIT_PED_BLOCK_SUM_WIDTH-1:0]
                                               debug_init_block_sum [0:NUM_CHANNELS-1];
    logic                                    debug_init_block_bad [0:NUM_CHANNELS-1];
    logic [INIT_PED_LOCK_COUNT_WIDTH-1:0]    debug_init_lock_good_count [0:NUM_CHANNELS-1];
    logic [INIT_PED_BAD_COUNT_WIDTH-1:0]     debug_init_bad_streak [0:NUM_CHANNELS-1];

    logic                                    debug_raw_init [0:NUM_CHANNELS-1];
    logic                                    debug_absrs_init [0:NUM_CHANNELS-1];
    logic                                    debug_hit_enable [0:NUM_CHANNELS-1];

    // Existing downstream-processing trace.
    logic signed [ABSR_WIDTH-1:0]            debug_raw_pedsub [0:NUM_CHANNELS-1];
    logic        [ABSR_WIDTH-1:0]            debug_absr_value [0:NUM_CHANNELS-1];
    logic signed [HIT_IN_WIDTH-1:0]          debug_filtered_out [0:NUM_CHANNELS-1];

    logic                                    debug_hit_active [0:NUM_CHANNELS-1];
    logic                                    debug_hit_valid [0:NUM_CHANNELS-1];
    logic [HIT_START_TIME_WIDTH-1:0]         debug_hit_start_time_low [0:NUM_CHANNELS-1];
    logic signed [HIT_SUM_WIDTH-1:0]         debug_hit_SADC [0:NUM_CHANNELS-1];
    logic        [HIT_TIME_WIDTH-1:0]        debug_hit_peakTime [0:NUM_CHANNELS-1];
    logic        [HIT_TIME_WIDTH-1:0]        debug_hit_width [0:NUM_CHANNELS-1];
    logic signed [HIT_IN_WIDTH-1:0]          debug_hit_peakCharge [0:NUM_CHANNELS-1];

    init_ped_state_u                         debug_init_state_next;
    hit_state_t                              debug_hit_state_next;

    // Structured views of the combinational next states.
    assign debug_init_state_next.bits = dut.init_ped_state_next;
    assign debug_hit_state_next = hit_state_t'(dut.hit_state_next_bits);

    always @(posedge clk125) begin : debug_capture
        integer debug_ch;

        if (reset) begin
            for (debug_ch = 0; debug_ch < NUM_CHANNELS; debug_ch = debug_ch + 1) begin
                debug_adc_in[debug_ch]               <= '0;
                debug_adc_after_init[debug_ch]       <= '0;

                debug_init_state[debug_ch]           <= INIT_PED_STATE_INITIAL.bits;
                debug_init_mode[debug_ch]            <= INIT_PED_STATE_INITIAL.field.mode;
                debug_init_pedestal[debug_ch]        <= INIT_PED_STATE_INITIAL.field.pedestal;
                debug_init_sample_count[debug_ch]    <= INIT_PED_STATE_INITIAL.field.sample_count;
                debug_init_block_sum[debug_ch]       <= INIT_PED_STATE_INITIAL.field.block_sum;
                debug_init_block_bad[debug_ch]       <= INIT_PED_STATE_INITIAL.field.block_bad;
                debug_init_lock_good_count[debug_ch] <= INIT_PED_STATE_INITIAL.field.lock_good_count;
                debug_init_bad_streak[debug_ch]      <= INIT_PED_STATE_INITIAL.field.bad_streak;

                debug_raw_init[debug_ch]             <= INIT_PED_STATE_INITIAL.field.raw_init;
                debug_absrs_init[debug_ch]           <= INIT_PED_STATE_INITIAL.field.absrs_init;
                debug_hit_enable[debug_ch]           <= INIT_PED_STATE_INITIAL.field.hit_enable;

                debug_raw_pedsub[debug_ch]           <= '0;
                debug_absr_value[debug_ch]           <= '0;
                debug_filtered_out[debug_ch]         <= '0;

                debug_hit_active[debug_ch]           <= 1'b0;
                debug_hit_valid[debug_ch]            <= 1'b0;
                debug_hit_start_time_low[debug_ch]   <= '0;
                debug_hit_SADC[debug_ch]             <= '0;
                debug_hit_peakTime[debug_ch]         <= '0;
                debug_hit_width[debug_ch]            <= '0;
                debug_hit_peakCharge[debug_ch]       <= '0;
            end
        end
        else if (dut.processing) begin
            // init_ped state after processing the currently selected sample.
            debug_init_state[dut.channel_index] <= debug_init_state_next.bits;
            debug_init_mode[dut.channel_index] <= debug_init_state_next.field.mode;
            debug_init_pedestal[dut.channel_index] <= debug_init_state_next.field.pedestal;
            debug_init_sample_count[dut.channel_index] <= debug_init_state_next.field.sample_count;
            debug_init_block_sum[dut.channel_index] <= debug_init_state_next.field.block_sum;
            debug_init_block_bad[dut.channel_index] <= debug_init_state_next.field.block_bad;
            debug_init_lock_good_count[dut.channel_index] <=
                debug_init_state_next.field.lock_good_count;
            debug_init_bad_streak[dut.channel_index] <= debug_init_state_next.field.bad_streak;

            // Actual startup controls/data applied to the downstream chain on
            // this sample. These come from the current init_ped state.
            debug_adc_in[dut.channel_index]         <= dut.adc_selected;
            debug_adc_after_init[dut.channel_index] <= dut.adc_after_init;
            debug_raw_init[dut.channel_index]       <= dut.raw_init;
            debug_absrs_init[dut.channel_index]     <= dut.absrs_init;
            debug_hit_enable[dut.channel_index]     <= dut.hit_enable;

            // Existing downstream algorithm trace.
            debug_raw_pedsub[dut.channel_index]   <= dut.u_abs_running_sum.raw_pedsub;
            debug_absr_value[dut.channel_index]   <= dut.u_abs_running_sum.absr_value;
            debug_filtered_out[dut.channel_index] <= dut.filtered;

            debug_hit_active[dut.channel_index] <= debug_hit_state_next.isHit;
            debug_hit_valid[dut.channel_index]  <= dut.hit_valid_comb;
            debug_hit_start_time_low[dut.channel_index] <=
                debug_hit_state_next.start_time_low;
            debug_hit_SADC[dut.channel_index] <= debug_hit_state_next.sadc_accum;
            debug_hit_peakTime[dut.channel_index] <=
                debug_hit_state_next.peak_time_from_start;
            debug_hit_width[dut.channel_index] <= debug_hit_state_next.width_accum;
            debug_hit_peakCharge[dut.channel_index] <= debug_hit_state_next.peak_accum;
        end
    end
`endif

    // ------------------------------------------------------------------------
    // File I/O and counters
    // ------------------------------------------------------------------------
    integer adc_file;
    integer hit_file;

    integer scan_status;
    integer sample_value [0:NUM_CHANNELS-1];

    integer data_frame_count;
    integer flush_frame_count;
    integer frame_count;
    integer total_hit_count;

    integer phase;
    integer fifo_word_index;
    integer fifo_error_count;
    integer fifo_full_count;
    integer drain_timeout;

    tpg_hit_u read_tp_record;

    function automatic logic [TP_CHANNEL_WIDTH-1:0] expected_tp_channel(
        input logic [CHANNEL_INDEX_WIDTH-1:0] local_channel
    );
        expected_tp_channel = {
            {(TP_CHANNEL_WIDTH
              - BOARD_ID_WIDTH
              - GROUP_ID_WIDTH
              - CHANNEL_INDEX_WIDTH){1'b0}},
            BOARDID,
            GROUPID,
            local_channel
        };
    endfunction

    // ------------------------------------------------------------------------
    // Clock generation
    //
    // clk125 drives the TPG processing and FIFO write side.
    // clk62p5 drives the FIFO read side.  The clocks are frequency-related
    // (2:1), but the testbench deliberately gives clk62p5 a non-zero phase
    // offset so the FIFO logic is not relying on coincident clock edges.
    // ------------------------------------------------------------------------
    initial begin
        clk125 = 1'b0;
        forever #(CLK125_PERIOD/2) clk125 = ~clk125;
    end

    initial begin
        clk62p5 = 1'b0;
        #(CLK62P5_PHASE);
        forever #(CLK62P5_PERIOD/2) clk62p5 = ~clk62p5;
    end

    // ------------------------------------------------------------------------
    // DUT
    // ------------------------------------------------------------------------
    trigger_primitive_generator #(
        .HIT_THRESHOLD_WIDTH (HIT_THRESHOLD_WIDTH),
        .MIN_WIDTH           (MIN_WIDTH)
    ) dut (
        .clk125        (clk125),
        .clk62p5       (clk62p5),
        .reset         (reset),

        .adc_in        (adc_in),
        .aligned       (aligned),
        .timestamp_in  (timestamp_in),

        // >>> CHANGED 2026-08-21
        .version       (version),
        .detid         (detid),
        .groupid       (groupid),
        .boardid       (boardid),

        .hit_threshold (hit_threshold),

        .fifo_rd_en    (fifo_rd_en),
        .fifo_data     (fifo_data),
        .fifo_empty    (fifo_empty),
        .fifo_full     (fifo_full)
    );

    // ------------------------------------------------------------------------
    // FIFO read control.
    //
    // hit_fifo has a registered output. rd_en is established on the falling
    // edge and remains stable through the following rising edge. fifo_data is
    // then valid just after that rising edge.
    // ------------------------------------------------------------------------
    always @(negedge clk62p5) begin
        if (reset)
            fifo_rd_en = 1'b0;
        else
            fifo_rd_en = !fifo_empty;
    end

    // ------------------------------------------------------------------------
    // FIFO hit reconstruction.
    //
    // ------------------------------------------------------------------------
    always @(posedge clk62p5) begin : fifo_reconstruct
        integer ch;
        logic [CHANNEL_INDEX_WIDTH-1:0] local_channel;

        // Capture the read decision seen by the FIFO at this rd_clk edge.
        // fifo_data is a registered BRAM output and updates just after this
        // edge; the #1ps below lets the DUT nonblocking assignment settle.
        fifo_read_accepted_tb = fifo_rd_en && !fifo_empty;
        #1ps;

        if (reset) begin
            fifo_word_index    = 0;
            read_tp_record.bits = '0;

            total_hit_count  = 0;
            fifo_error_count = 0;

            for (ch = 0; ch < NUM_CHANNELS; ch = ch + 1) begin
                hit_valid[ch]      = 1'b0;
                hit_version[ch]    = '0;
                hit_timestamp[ch]  = '0;
                hit_SADC[ch]       = '0;
                hit_peakTime[ch]   = '0;
                hit_width[ch]      = '0;
                hit_peakCharge[ch] = '0;
                hit_count[ch]      = 0;
            end
        end
        else begin
            // hit_valid is a one-clock pulse for the channel whose third FIFO
            // word has just been received.
            for (ch = 0; ch < NUM_CHANNELS; ch = ch + 1)
                hit_valid[ch] = 1'b0;

            if (fifo_read_accepted_tb) begin
                case (fifo_word_index)

                    // Header / first 64 bits of the packed TP.
                    0: begin
                        read_tp_record.bits[191:128] = fifo_data;

                        // The first byte is deliberately checked here so a lost
                        // FIFO word is detected at the TP boundary immediately.
                        if (read_tp_record.field.tp_id !== TP_ID) begin
                            $display("[%0t] ERROR: TP_ID mismatch. Expected 0x%02h, got 0x%02h",
                                     $time, TP_ID, read_tp_record.field.tp_id);
                            fifo_error_count = fifo_error_count + 1;
                        end

                        if (read_tp_record.field.version !== VERSION) begin
                            $display("[%0t] ERROR: version mismatch. Expected 0x%02h, got 0x%02h",
                                     $time, VERSION, read_tp_record.field.version);
                            fifo_error_count = fifo_error_count + 1;
                        end

                        if (read_tp_record.field.detid !== DETID) begin
                            $display("[%0t] ERROR: detid mismatch. Expected 0x%02h, got 0x%02h",
                                     $time, DETID, read_tp_record.field.detid);
                            fifo_error_count = fifo_error_count + 1;
                        end

                        if (read_tp_record.field.flag !== '0) begin
                            $display("[%0t] ERROR: TP flag is not zero: 0x%02h",
                                     $time, read_tp_record.field.flag);
                            fifo_error_count = fifo_error_count + 1;
                        end

                        fifo_word_index = 1;
                    end

                    // Full reconstructed hit-start timestamp.
                    1: begin
                        read_tp_record.bits[127:64] = fifo_data;
                        fifo_word_index = 2;
                    end

                    // Hit information / final 64 bits.
                    2: begin
                        read_tp_record.bits[63:0] = fifo_data;

                        local_channel =
                            read_tp_record.field.channel[CHANNEL_INDEX_WIDTH-1:0];
                        ch = local_channel;

                        // Verify board/group/local-channel packing in the
                        // 16-bit TP channel field.
                        if (read_tp_record.field.channel !==
                            expected_tp_channel(local_channel)) begin
                            $display("[%0t] ERROR: channel field mismatch. Expected 0x%04h, got 0x%04h",
                                     $time,
                                     expected_tp_channel(local_channel),
                                     read_tp_record.field.channel);
                            fifo_error_count = fifo_error_count + 1;
                        end

                        hit_version[ch]    = read_tp_record.field.version;
                        hit_timestamp[ch]  = read_tp_record.field.time_start;
                        hit_SADC[ch]       = read_tp_record.field.sadc;
                        hit_peakTime[ch]   = read_tp_record.field.peak_time;
                        hit_width[ch]      = read_tp_record.field.time_over_threshold;
                        hit_peakCharge[ch] = read_tp_record.field.peak_charge;
                        hit_valid[ch]      = 1'b1;

                        hit_count[ch]     = hit_count[ch] + 1;
                        total_hit_count   = total_hit_count + 1;

                        $fwrite(hit_file,
                                "%0d %0h %0h %0h %0h %0d %0d %0d %0d %0d\n",
                                total_hit_count,
                                read_tp_record.field.tp_id,
                                read_tp_record.field.version,
                                read_tp_record.field.detid,
                                read_tp_record.field.channel,
                                read_tp_record.field.time_start,
                                read_tp_record.field.sadc,
                                read_tp_record.field.peak_time,
                                read_tp_record.field.time_over_threshold,
                                read_tp_record.field.peak_charge);

                        fifo_word_index = 0;
                    end
                    // <<< CHANGED 2026-08-21

                    default: begin
                        fifo_word_index = 0;
                        fifo_error_count = fifo_error_count + 1;
                    end
                endcase
            end
        end
    end

    // ------------------------------------------------------------------------
    // FIFO-full monitor.
    //
    // The FIFO is continuously drained in this TB, so full is not expected
    // under normal test conditions. If it occurs, report it because a hit
    // arriving while full could be rejected by the FIFO.
    // ------------------------------------------------------------------------
    always @(posedge clk125) begin
        if (reset) begin
            fifo_full_count <= 0;
        end
        else if (fifo_full) begin
            fifo_full_count <= fifo_full_count + 1;
        end
    end

    // ------------------------------------------------------------------------
    // Main stimulus
    //
    // TPG expects aligned once every 64 clk125 cycles. Between aligned pulses adc_in
    // carries INVALID_ADC_MARKER. On an aligned cycle, one complete row from
    // ADC64.dat is presented.
    //
    // ------------------------------------------------------------------------
    initial begin : main_stimulus
        integer ch;
        integer generation_done;

        reset             = 1'b1;
        aligned           = 1'b0;

        timestamp_counter = TIMESTAMP_START;
        timestamp_in      = TIMESTAMP_START;

        version           = VERSION;
        detid             = DETID;
        groupid           = GROUPID;
        boardid           = BOARDID;

        hit_threshold     = HIT_THRESHOLD;
        fifo_rd_en        = 1'b0;

        data_frame_count  = 0;
        flush_frame_count = 0;
        frame_count       = 0;
        fifo_full_count   = 0;
        generation_done   = 0;

        for (ch = 0; ch < NUM_CHANNELS; ch = ch + 1)
            adc_in[ch] = INVALID_ADC_MARKER;

        adc_file = $fopen("./data/ADC64.dat", "r");
        if (adc_file == 0) begin
            $display("[%0t] ERROR: cannot open ./data/ADC64.dat", $time);
            $finish;
        end

        hit_file = $fopen("./data/hit_output.txt", "w");
        if (hit_file == 0) begin
            $display("[%0t] ERROR: cannot open hit_output.txt", $time);
            $finish;
        end

        $fwrite(hit_file,
                "hit_count tp_id version detid channel timestamp SADC peakTime hit_width peakCharge\n");

        // Reset for 10 clk125 cycles. This is long enough to be sampled by
        // both clock domains several times.
        repeat (10) @(posedge clk125);
        @(negedge clk125);
        reset = 1'b0;

        // The first post-reset rising edge already occurs with aligned=0 and
        // channel_index=0. Therefore phase starts at 1. This causes the first
        // aligned pulse to occur when the DUT reaches channel_index=63.
        phase = 1;

        while (!generation_done) begin
            @(negedge clk125);

            if (phase == 63) begin
                // ------------------------------------------------------------
                // One aligned frame every 64 clk125 cycles.
                // ------------------------------------------------------------
                if (data_frame_count < NUM_DATA_FRAMES) begin
                    // Read exactly one row = 64 ADC values.
                    for (ch = 0; ch < NUM_CHANNELS; ch = ch + 1) begin
                        scan_status = $fscanf(adc_file, "%d", sample_value[ch]);

                        if (scan_status != 1) begin
                            $display("[%0t] ERROR: ADC64.dat ended early at frame %0d channel %0d",
                                     $time, data_frame_count, ch);
                            $finish;
                        end

                        if ((sample_value[ch] < 0) ||
                            (sample_value[ch] > ((1 << ADC_WIDTH) - 1))) begin
                            $display("[%0t] ERROR: ADC value out of range at frame %0d channel %0d: %0d",
                                     $time, data_frame_count, ch, sample_value[ch]);
                            $finish;
                        end

                        adc_in[ch] = sample_value[ch][ADC_WIDTH-1:0];
                    end

                    aligned      = 1'b1;

                    timestamp_in      = timestamp_counter;
                    timestamp_counter = timestamp_counter + TIMESTAMP_FRAME_STEP;

                    data_frame_count = data_frame_count + 1;
                    frame_count      = frame_count + 1;
                end
                else if (flush_frame_count < FLUSH_FRAMES) begin
                    // --------------------------------------------------------
                    // Flush with the nominal shifted baseline of each channel.
                    // This lets a hit near the end of the input waveform close
                    // naturally without creating a large artificial step.
                    // --------------------------------------------------------
                    for (ch = 0; ch < NUM_CHANNELS; ch = ch + 1)
                        adc_in[ch] = BASELINE_0 + BASELINE_STEP * ch;

                    aligned      = 1'b1;

                    timestamp_in      = timestamp_counter;
                    timestamp_counter = timestamp_counter + TIMESTAMP_FRAME_STEP;

                    flush_frame_count = flush_frame_count + 1;
                    frame_count       = frame_count + 1;
                end
                else begin
                    // No more input frames. Leave aligned low. The final
                    // previously-latched frame will finish processing on the
                    // following rising edge.
                    aligned = 1'b0;

                    for (ch = 0; ch < NUM_CHANNELS; ch = ch + 1)
                        adc_in[ch] = INVALID_ADC_MARKER;

                    generation_done = 1;
                end

                phase = 0;
            end
            else begin
                aligned = 1'b0;

                for (ch = 0; ch < NUM_CHANNELS; ch = ch + 1)
                    adc_in[ch] = INVALID_ADC_MARKER;

                phase = phase + 1;
            end
        end

        // The last channel of the last latched frame is processed on the next
        // clk125 rising edge.  First let the write side finish, then allow the
        // final write pointer to pass through the two rd_clk synchronizer stages
        // before deciding that the FIFO is completely drained.
        repeat (2) @(posedge clk125);
        repeat (4) @(posedge clk62p5);

        drain_timeout = 0;
        while ((!fifo_empty || (fifo_word_index != 0) || fifo_rd_en) &&
               (drain_timeout < 10000)) begin
            @(posedge clk62p5);
            drain_timeout = drain_timeout + 1;
        end

        if (drain_timeout >= 10000) begin
            $display("[%0t] ERROR: timeout while draining FIFO", $time);
            fifo_error_count = fifo_error_count + 1;
        end

        repeat (2) @(posedge clk62p5);

        // --------------------------------------------------------------------
        // Finish
        // --------------------------------------------------------------------
        $fclose(adc_file);
        $fclose(hit_file);

        $display("");
        $display("Simulation finished.");
        $display("  Data frames       = %0d", data_frame_count);
        $display("  Flush frames      = %0d", flush_frame_count);
        $display("  Total hit records = %0d", total_hit_count);
        $display("  FIFO error count  = %0d", fifo_error_count);
        $display("  FIFO full cycles  = %0d", fifo_full_count);

        for (ch = 0; ch < NUM_CHANNELS; ch = ch + 1)
            $display("  Channel %0d hits = %0d", ch, hit_count[ch]);

        $finish;
    end

endmodule
