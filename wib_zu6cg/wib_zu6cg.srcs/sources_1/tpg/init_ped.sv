module init_ped (
    input  logic [tpg_types_pkg::ADC_WIDTH-1:0] adc_in,

    input  logic [tpg_types_pkg::INIT_PED_STATE_WIDTH-1:0] state_in,
    output logic [tpg_types_pkg::INIT_PED_STATE_WIDTH-1:0] state_out,

    // Input stream for the following raw-pedestal stage. While raw_init is
    // asserted, drive the learned initial pedestal; after raw_init is released,
    // pass the real ADC sample through with no added clock latency.
    output logic [tpg_types_pkg::ADC_WIDTH-1:0] adc_out,

    // Startup sequencing outputs.
    output logic                                raw_init,
    output logic                                absrs_init,
    output logic                                hit_enable
);

    import tpg_types_pkg::*;

    init_ped_state_u s_in;
    init_ped_state_u s_out;

    assign s_in.bits = state_in;
    assign state_out = s_out.bits;

    // ------------------------------------------------------------------------
    // Startup outputs.
    //
    // The three startup controls are persistent per-channel state bits. This
    // keeps the external interface simple and avoids decoding mode/counters in
    // the output path.
    //
    // raw_init = 1:
    //   adc_out carries the learned initial pedestal so the following raw
    //   pedestal stage remains in initialization mode.
    // raw_init = 0:
    //   adc_out is a transparent copy of adc_in.
    // ------------------------------------------------------------------------
    assign raw_init   = s_in.field.raw_init;
    assign absrs_init = s_in.field.absrs_init;
    assign hit_enable = s_in.field.hit_enable;

    assign adc_out = raw_init ? s_in.field.pedestal : adc_in;

    // ------------------------------------------------------------------------
    // Constants used by SEED/LOCK.
    // ------------------------------------------------------------------------
    localparam logic [INIT_PED_BLOCK_COUNT_WIDTH-1:0] BLOCK_LAST =
        INIT_PED_BLOCK_SIZE - 1;

    localparam logic [INIT_PED_LOCK_COUNT_WIDTH-1:0] LOCK_LAST =
        INIT_PED_LOCK_GOOD_BLOCKS - 1;

    localparam logic [INIT_PED_BAD_COUNT_WIDTH-1:0] BAD_LAST =
        INIT_PED_BAD_BLOCK_LIMIT - 1;

    logic [INIT_PED_BAD_COUNT_WIDTH-1:0] ready_block_next;
    assign ready_block_next = s_in.field.bad_streak + 1'b1;

    // ------------------------------------------------------------------------
    // ADC - integer pedestal difference. Used only by SEED/LOCK.
    // ------------------------------------------------------------------------
    logic signed [ADC_WIDTH:0] sample_s;
    logic signed [ADC_WIDTH:0] pedestal_s;
    logic signed [ADC_WIDTH:0] diff;
    logic                      out_of_window;

    assign sample_s   = $signed({1'b0, adc_in});
    assign pedestal_s = $signed({1'b0, s_in.field.pedestal});
    assign diff       = sample_s - pedestal_s;

    assign out_of_window =
        (diff > $signed(INIT_PED_WINDOW)) ||
        (diff < -$signed(INIT_PED_WINDOW));

    logic signed [INIT_PED_BLOCK_SUM_WIDTH-1:0] diff_for_sum;
    logic signed [INIT_PED_BLOCK_SUM_WIDTH-1:0] block_sum_trial;
    logic                                        block_bad_trial;

    assign diff_for_sum = diff[INIT_PED_BLOCK_SUM_WIDTH-1:0];
    assign block_bad_trial = s_in.field.block_bad || out_of_window;

    // Once a LOCK block is bad, still run to its fixed 64-sample boundary, but
    // there is no reason to continue changing the discarded block sum.
    assign block_sum_trial =
        (!s_in.field.block_bad && !out_of_window)
        ? (s_in.field.block_sum + diff_for_sum)
        : s_in.field.block_sum;

    // ------------------------------------------------------------------------
    // Signed round-to-nearest division by a power of two.
    // ------------------------------------------------------------------------
    function automatic logic signed [INIT_PED_BLOCK_SUM_WIDTH-1:0]
        round_shift_signed (
            input logic signed [INIT_PED_BLOCK_SUM_WIDTH-1:0] value,
            input int shift
        );
        logic signed [INIT_PED_BLOCK_SUM_WIDTH:0] mag;
        logic signed [INIT_PED_BLOCK_SUM_WIDTH:0] rounded_mag;
        begin
            if (value >= 0) begin
                rounded_mag = $signed({1'b0, value}) + (1 <<< (shift-1));
                round_shift_signed = rounded_mag >>> shift;
            end
            else begin
                mag = -$signed({value[INIT_PED_BLOCK_SUM_WIDTH-1], value});
                rounded_mag = mag + (1 <<< (shift-1));
                round_shift_signed = -(rounded_mag >>> shift);
            end
        end
    endfunction

    logic signed [INIT_PED_BLOCK_SUM_WIDTH-1:0] seed_step;
    logic signed [INIT_PED_BLOCK_SUM_WIDTH-1:0] lock_step;

    // SEED mean: P + D/64.
    assign seed_step = round_shift_signed(block_sum_trial, 6);

    // LOCK first-order filter alpha=1/2: P + D/(64*2).
    assign lock_step = round_shift_signed(block_sum_trial, 7);

    // Pedestal is stored as an unsigned ADC code, while seed_step/lock_step
    // are signed corrections.  Extend both operands to the same signed width
    // before addition so a negative correction is not reinterpreted unsigned.
    logic signed [ADC_WIDTH:0] pedestal_ext;
    logic signed [ADC_WIDTH:0] seed_step_ext;
    logic signed [ADC_WIDTH:0] lock_step_ext;
    logic signed [ADC_WIDTH:0] seed_pedestal_next;
    logic signed [ADC_WIDTH:0] lock_pedestal_next;

    assign pedestal_ext = $signed({1'b0, s_in.field.pedestal});

    assign seed_step_ext = {
        {(ADC_WIDTH + 1 - INIT_PED_BLOCK_SUM_WIDTH)
            {seed_step[INIT_PED_BLOCK_SUM_WIDTH-1]}},
        seed_step
    };

    assign lock_step_ext = {
        {(ADC_WIDTH + 1 - INIT_PED_BLOCK_SUM_WIDTH)
            {lock_step[INIT_PED_BLOCK_SUM_WIDTH-1]}},
        lock_step
    };

    assign seed_pedestal_next = pedestal_ext + seed_step_ext;
    assign lock_pedestal_next = pedestal_ext + lock_step_ext;

    // ------------------------------------------------------------------------
    // Pure combinational state transition. Persistent state lives outside this
    // module in the per-channel state memory.
    // ------------------------------------------------------------------------
    always_comb begin
        s_out = s_in;

        unique case (s_in.field.mode)

            // ------------------------------------------------------------
            // SEED
            // ------------------------------------------------------------
            INIT_PED_SEED: begin
                s_out.field.raw_init        = 1'b1;
                s_out.field.absrs_init      = 1'b1;
                s_out.field.hit_enable      = 1'b0;
                s_out.field.lock_good_count = '0;
                s_out.field.bad_streak      = '0;
                s_out.field.block_bad       = 1'b0;

                if (out_of_window) begin
                    s_out.field.pedestal     = adc_in;
                    s_out.field.sample_count = '0;
                    s_out.field.block_sum    = '0;
                end
                else if (s_in.field.sample_count == BLOCK_LAST) begin
                    s_out.field.pedestal =
                        seed_pedestal_next[ADC_WIDTH-1:0];
                    s_out.field.mode         = INIT_PED_LOCK;
                    s_out.field.sample_count = '0;
                    s_out.field.block_sum    = '0;
                end
                else begin
                    s_out.field.sample_count =
                        s_in.field.sample_count + 1'b1;
                    s_out.field.block_sum = block_sum_trial;
                end
            end

            // ------------------------------------------------------------
            // LOCK
            // ------------------------------------------------------------
            INIT_PED_LOCK: begin
                s_out.field.raw_init   = 1'b1;
                s_out.field.absrs_init = 1'b1;
                s_out.field.hit_enable = 1'b0;

                if (s_in.field.sample_count != BLOCK_LAST) begin
                    s_out.field.sample_count =
                        s_in.field.sample_count + 1'b1;
                    s_out.field.block_sum = block_sum_trial;
                    s_out.field.block_bad = block_bad_trial;
                end
                else begin
                    s_out.field.sample_count = '0;
                    s_out.field.block_sum    = '0;
                    s_out.field.block_bad    = 1'b0;

                    if (block_bad_trial) begin
                        if (s_in.field.bad_streak == BAD_LAST) begin
                            s_out.field.mode            = INIT_PED_SEED;
                            s_out.field.pedestal        = adc_in;
                            s_out.field.lock_good_count = '0;
                            s_out.field.bad_streak      = '0;
                        end
                        else begin
                            s_out.field.bad_streak =
                                s_in.field.bad_streak + 1'b1;
                        end
                    end
                    else begin
                        s_out.field.bad_streak = '0;

                        s_out.field.pedestal =
                            lock_pedestal_next[ADC_WIDTH-1:0];

                        if (s_in.field.lock_good_count == LOCK_LAST) begin
                            // Acquisition is finished. READY is a permanent
                            // startup-sequencing state; pedestal is held.
                            s_out.field.mode            = INIT_PED_READY;
                            s_out.field.sample_count    = '0;
                            s_out.field.block_sum       = '0;
                            s_out.field.block_bad       = 1'b0;
                            s_out.field.lock_good_count = '0;
                            s_out.field.bad_streak      = '0;
                            s_out.field.raw_init        = 1'b1;
                            s_out.field.absrs_init      = 1'b1;
                            s_out.field.hit_enable      = 1'b0;
                        end
                        else begin
                            s_out.field.lock_good_count =
                                s_in.field.lock_good_count + 1'b1;
                        end
                    end
                end
            end

            // ------------------------------------------------------------
            // READY: pedestal is frozen. sample_count still defines the
            // 64-sample block boundary. bad_streak is reused as the READY
            // block counter; lock_good_count is no longer used.
            //
            //   enter READY:       raw_init=1, absrs_init=1, hit_enable=0
            //   after 1 block:     raw_init=0   -> adc_out passes adc_in
            //   after 2 blocks:    absrs_init=0
            //   after 4 blocks:    hit_enable=1
            //
            // Once hit_enable is set, the complete init_ped state freezes.
            // ------------------------------------------------------------
            INIT_PED_READY: begin
                s_out.field.block_sum       = '0;
                s_out.field.block_bad       = 1'b0;
                s_out.field.lock_good_count = '0;

                if (!s_in.field.hit_enable) begin
                    if (s_in.field.sample_count == BLOCK_LAST) begin
                        s_out.field.sample_count = '0;
                        s_out.field.bad_streak   = ready_block_next;

                        if (ready_block_next == INIT_PED_RAW_INIT_BLOCKS)
                            s_out.field.raw_init = 1'b0;

                        if (ready_block_next == INIT_PED_ABSRS_INIT_BLOCKS)
                            s_out.field.absrs_init = 1'b0;

                        if (ready_block_next == INIT_PED_HIT_ENABLE_BLOCKS)
                            s_out.field.hit_enable = 1'b1;
                    end
                    else begin
                        s_out.field.sample_count =
                            s_in.field.sample_count + 1'b1;
                    end
                end
            end

            default: begin
                s_out = '0;
                s_out.field.mode       = INIT_PED_SEED;
                s_out.field.pedestal   = adc_in;
                s_out.field.raw_init   = 1'b1;
                s_out.field.absrs_init = 1'b1;
                s_out.field.hit_enable = 1'b0;
            end

        endcase
    end

endmodule
