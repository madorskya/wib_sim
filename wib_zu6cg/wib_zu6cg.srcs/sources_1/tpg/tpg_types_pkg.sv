package tpg_types_pkg;

    // ------------------------------------------------------------------------
    // Fixed data widths used by the TPG algorithm.
    // ------------------------------------------------------------------------
    localparam int ADC_WIDTH        = 14;
    localparam int ABSR_WIDTH       = 15;
    localparam int HIT_IN_WIDTH     = 16;
    localparam int HIT_SUM_WIDTH    = 32;
    localparam int HIT_TIME_WIDTH         = 16;
    localparam int TIMESTAMP_WIDTH        = 64;

    localparam int HIT_START_TIME_WIDTH     = 16;
    localparam int GROUP_ID_WIDTH   = 3;
    localparam int BOARD_ID_WIDTH   = 3;    
    localparam int CHANNEL_INDEX_WIDTH = 6;

    // TP output format.
    localparam int TP_ID_WIDTH              = 8;
    localparam int TP_VERSION_WIDTH         = 8;
    localparam int TP_DETID_WIDTH           = 8;
    localparam int TP_CHANNEL_WIDTH         = 16;
    localparam int TP_FLAG_WIDTH            = 8;
    localparam int TPG_HIT_WIDTH            = 192;

    // Fixed TP marker used to identify the TP/frame boundary.
    localparam logic [TP_ID_WIDTH-1:0] TP_ID = 8'h5C;

    // ------------------------------------------------------------------------
    // Initial raw-ADC pedestal acquisition / startup sequencing.
    //
    // The pedestal itself is always an integer ADC code and therefore has
    // exactly ADC_WIDTH bits. Fractional information from each 64-sample block
    // exists only in block_sum while SEED/LOCK are active.
    //
    // Once INIT_PED_READY is reached, pedestal acquisition is complete and
    // never restarts. In READY, sample_count keeps the 64-sample boundary and
    // bad_streak is reused as a simple startup block counter:
    //   1 completed READY block  -> clear raw_init
    //   2 completed READY blocks -> clear absrs_init
    //   4 completed READY blocks -> set hit_enable
    //
    // raw_init, absrs_init, and hit_enable are persistent per-channel state
    // bits. While raw_init is asserted, init_ped drives its learned pedestal on
    // adc_out. After raw_init is cleared, adc_out becomes a transparent copy of
    // adc_in.
    // ------------------------------------------------------------------------
    localparam int INIT_PED_BLOCK_SIZE        = 64;
    localparam int INIT_PED_WINDOW            = 56;  // +/-3.5 sigma, sigma = 16
    localparam int INIT_PED_LOCK_GOOD_BLOCKS  = 4;
    localparam int INIT_PED_BAD_BLOCK_LIMIT   = 10;

    // Total number of completed READY blocks before each startup transition.
    localparam int INIT_PED_RAW_INIT_BLOCKS    = 1;
    localparam int INIT_PED_ABSRS_INIT_BLOCKS  = 2;
    localparam int INIT_PED_HIT_ENABLE_BLOCKS  = 4;

    // 0..63 samples within a 64-sample block.
    localparam int INIT_PED_BLOCK_COUNT_WIDTH = $clog2(INIT_PED_BLOCK_SIZE);

    // For a good block each sample is within +/-56 codes of the pedestal.
    // 64 * 56 = 3584, so a signed 13-bit accumulator is sufficient.
    localparam int INIT_PED_BLOCK_SUM_WIDTH =
        $clog2(INIT_PED_BLOCK_SIZE * INIT_PED_WINDOW + 1) + 1;

    // 0..3 accepted good blocks during LOCK. It is held at zero in READY.
    localparam int INIT_PED_LOCK_COUNT_WIDTH =
        $clog2(INIT_PED_LOCK_GOOD_BLOCKS);

    // 0..9 consecutive bad blocks during LOCK. In READY this field is
    // reused as the 0..4 startup block counter.
    localparam int INIT_PED_BAD_COUNT_WIDTH =
        $clog2(INIT_PED_BAD_BLOCK_LIMIT);

    // READY means the initial pedestal has been acquired. Startup controls are
    // stored explicitly in init_ped_state_t rather than decoded from mode and
    // counters.
    typedef enum logic [1:0] {
        INIT_PED_SEED  = 2'b00,
        INIT_PED_LOCK  = 2'b01,
        INIT_PED_READY = 2'b10
    } init_ped_mode_t;

    typedef struct packed {
        init_ped_mode_t                                mode;
        logic        [ADC_WIDTH-1:0]                   pedestal;
        logic        [INIT_PED_BLOCK_COUNT_WIDTH-1:0] sample_count;
        logic signed [INIT_PED_BLOCK_SUM_WIDTH-1:0]   block_sum;
        logic                                          block_bad;
        logic        [INIT_PED_LOCK_COUNT_WIDTH-1:0]  lock_good_count;
        logic        [INIT_PED_BAD_COUNT_WIDTH-1:0]   bad_streak;

        // Per-channel startup-control registers.
        logic                                          raw_init;
        logic                                          absrs_init;
        logic                                          hit_enable;
    } init_ped_state_t;

    localparam int INIT_PED_STATE_WIDTH = $bits(init_ped_state_t);

    // Initial state presented by the top-level on the first visit to a channel.
    // The state RAM itself does not need a reset or a valid bit.

    typedef union packed {
        init_ped_state_t                 field;
        logic [INIT_PED_STATE_WIDTH-1:0] bits;
    } init_ped_state_u;

    // Assignment patterns apply to the packed struct, not directly to the
    // packed union.  Cast the completed struct constant to the union so the
    // top-level can still use INIT_PED_STATE_INITIAL.bits.
    localparam init_ped_state_t INIT_PED_STATE_INITIAL_FIELD = '{
        mode:             INIT_PED_SEED,
        pedestal:         '0,
        sample_count:     '0,
        block_sum:        '0,
        block_bad:        1'b0,
        lock_good_count:  '0,
        bad_streak:       '0,
        raw_init:         1'b1,
        absrs_init:       1'b1,
        hit_enable:       1'b0
    };

    localparam init_ped_state_u INIT_PED_STATE_INITIAL =
        init_ped_state_u'(INIT_PED_STATE_INITIAL_FIELD);

    // Frugal-pedestal accumulator configuration.
    // The accumulator must represent +/- (PED_ACCUM_LIMIT + 1), because the
    // pedestal moves only after the updated accumulator exceeds the limit.
    localparam int PED_ACCUM_LIMIT  = 10;
    localparam int PED_ACCUM_WIDTH  = $clog2(PED_ACCUM_LIMIT + 2) + 1;

    // ------------------------------------------------------------------------
    // ABS running-sum state.
    //
    // raw pedestal: 15-bit pedestal + accumulator
    // ABSR state:    15-bit unsigned running sum
    // ABSR pedestal: 16-bit pedestal + accumulator
    // ------------------------------------------------------------------------
    typedef struct packed {
        logic signed [ABSR_WIDTH-1:0]      pedestal;
        logic signed [PED_ACCUM_WIDTH-1:0] accum;
    } raw_pedestal_state_t;

    typedef struct packed {
        logic signed [HIT_IN_WIDTH-1:0]    pedestal;
        logic signed [PED_ACCUM_WIDTH-1:0] accum;
    } absr_pedestal_state_t;

    typedef struct packed {
        absr_pedestal_state_t              filt;
        logic        [ABSR_WIDTH-1:0]       absr;
        raw_pedestal_state_t               raw;
    } abs_running_sum_state_t;

    localparam int RAW_PED_STATE_WIDTH = $bits(raw_pedestal_state_t);
    localparam int FILT_PED_STATE_WIDTH = $bits(absr_pedestal_state_t);
    localparam int ABS_RUNNING_SUM_STATE_WIDTH = $bits(abs_running_sum_state_t);

    // ------------------------------------------------------------------------
    // Persistent hit-finder state.
    // hit_start and hit_valid are transient event signals and are not stored.
    // ------------------------------------------------------------------------
    typedef struct packed {
        logic                                 isHit;
        logic [HIT_START_TIME_WIDTH-1:0]       start_time_low;
        logic signed [HIT_SUM_WIDTH-1:0]      sadc_accum;
        logic signed [HIT_IN_WIDTH-1:0]       peak_accum;
        logic        [HIT_TIME_WIDTH-1:0]     width_accum;
        logic        [HIT_TIME_WIDTH-1:0]     peak_time_from_start;
    } hit_state_t;

    localparam int HIT_STATE_WIDTH = $bits(hit_state_t);

    // ------------------------------------------------------------------------
    // 192-bit Trigger Primitive output format.
    //
    // Packed struct declaration order is MSB -> LSB.
    //
    // Word 0 / bits [191:128]:
    // [63:56] TP_ID
    // [55:48] version
    // [47:40] detid
    // [39:24] channel
    // [23:16] flag
    // [15: 0] time_over_threshold    
    //
    // Word 1 / bits [127:64]:
    //   [63: 0] time_start
    //
    // Word 2 / bits [63:0]:
    //   [63:32] SADC
    //   [31:16] peak_time
    //   [15: 0] peak_charge
    // ------------------------------------------------------------------------

    typedef struct packed {
        logic        [TP_ID_WIDTH-1:0]       tp_id;
        logic        [TP_VERSION_WIDTH-1:0]  version;
        logic        [TP_DETID_WIDTH-1:0]    detid;
        logic        [TP_CHANNEL_WIDTH-1:0]  channel;
        logic        [TP_FLAG_WIDTH-1:0]     flag;
        logic        [HIT_TIME_WIDTH-1:0]    time_over_threshold;

        logic        [TIMESTAMP_WIDTH-1:0]   time_start;

        logic signed [HIT_SUM_WIDTH-1:0]     sadc;
        logic        [HIT_TIME_WIDTH-1:0]    peak_time;
        logic signed [HIT_IN_WIDTH-1:0]      peak_charge;
    } tpg_hit_t;

    typedef union packed {
        tpg_hit_t                         field;
        logic [TPG_HIT_WIDTH-1:0]         bits;
    } tpg_hit_u;

    localparam int TPG_HIT_STRUCT_WIDTH = $bits(tpg_hit_t);

endpackage
