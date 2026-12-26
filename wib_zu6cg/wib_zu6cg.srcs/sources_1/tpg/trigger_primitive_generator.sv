module trigger_primitive_generator #(
    parameter int HIT_THRESHOLD_WIDTH = 8,
    parameter int MIN_WIDTH           = 1
)(
    input  logic clk125,   // retained for interface compatibility; engines run on clk62p5
    input  logic clk62p5,  // engine processing clock / FIFO clock
    input  logic reset,

    // One aligned ADC frame: 64 channels sampled at the same detector time.
    input  logic [tpg_types_pkg::ADC_WIDTH-1:0] adc_in [0:63],
    input  logic                                aligned,
    input  logic [tpg_types_pkg::TIMESTAMP_WIDTH-1:0] timestamp_in,

    input  logic [tpg_types_pkg::TP_VERSION_WIDTH-1:0] version,
    input  logic [tpg_types_pkg::TP_DETID_WIDTH-1:0]   detid,

    // WIB location of this 64-channel TPG instance. The 6-bit local
    // channel_id is generated internally from the serializer index.
    input  logic [tpg_types_pkg::BOARD_ID_WIDTH-1:0]   boardid,
    input  logic [tpg_types_pkg::GROUP_ID_WIDTH-1:0]   groupid,

    input  logic [HIT_THRESHOLD_WIDTH-1:0]      hit_threshold,

    // Hit FIFO readout. fifo_rd_en is synchronous to clk62p5.
    input  logic                                fifo_rd_en,
    output logic [63:0]                         fifo_data,
    output logic                                fifo_empty,
    output logic                                fifo_full
);

    import tpg_types_pkg::*;

    localparam int NUM_CHANNELS        = 64;
    localparam int NUM_ENGINES         = 2;
    localparam int CHANNELS_PER_ENGINE = NUM_CHANNELS / NUM_ENGINES;

    // Split the 64-channel frame into two 32-channel halves.
    logic [ADC_WIDTH-1:0] adc_in_e0 [0:CHANNELS_PER_ENGINE-1];
    logic [ADC_WIDTH-1:0] adc_in_e1 [0:CHANNELS_PER_ENGINE-1];

    generate
        for (genvar gi = 0; gi < CHANNELS_PER_ENGINE; gi++) begin : gen_adc_split
            assign adc_in_e0[gi] = adc_in[gi];
            assign adc_in_e1[gi] = adc_in[gi + CHANNELS_PER_ENGINE];
        end
    endgenerate

    logic [63:0] fifo_data_e0;
    logic [63:0] fifo_data_e1;
    logic        fifo_empty_e0;
    logic        fifo_empty_e1;
    logic        fifo_full_e0;
    logic        fifo_full_e1;
    logic        fifo_rd_en_e0;
    logic        fifo_rd_en_e1;

    trigger_primitive_generator_engine #(
        .HIT_THRESHOLD_WIDTH (HIT_THRESHOLD_WIDTH),
        .MIN_WIDTH           (MIN_WIDTH),
        .CHANNEL_BASE        (0),
        .NUM_CHANNELS        (CHANNELS_PER_ENGINE)
    ) u_engine0 (
        .clk62p5       (clk62p5),
        .reset         (reset),
        .adc_in        (adc_in_e0),
        .aligned       (aligned),
        .timestamp_in  (timestamp_in),
        .version       (version),
        .detid         (detid),
        .boardid       (boardid),
        .groupid       (groupid),
        .hit_threshold (hit_threshold),
        .fifo_rd_en    (fifo_rd_en_e0),
        .fifo_data     (fifo_data_e0),
        .fifo_empty    (fifo_empty_e0),
        .fifo_full     (fifo_full_e0)
    );

    trigger_primitive_generator_engine #(
        .HIT_THRESHOLD_WIDTH (HIT_THRESHOLD_WIDTH),
        .MIN_WIDTH           (MIN_WIDTH),
        .CHANNEL_BASE        (CHANNELS_PER_ENGINE),
        .NUM_CHANNELS        (CHANNELS_PER_ENGINE)
    ) u_engine1 (
        .clk62p5       (clk62p5),
        .reset         (reset),
        .adc_in        (adc_in_e1),
        .aligned       (aligned),
        .timestamp_in  (timestamp_in),
        .version       (version),
        .detid         (detid),
        .boardid       (boardid),
        .groupid       (groupid),
        .hit_threshold (hit_threshold),
        .fifo_rd_en    (fifo_rd_en_e1),
        .fifo_data     (fifo_data_e1),
        .fifo_empty    (fifo_empty_e1),
        .fifo_full     (fifo_full_e1)
    );

    // ------------------------------------------------------------------------
    // Merge the two per-engine hit FIFOs into the single readout stream.
    // A hit is three 64-bit words, so reads are kept on one FIFO until all
    // three words have been consumed.
    // ------------------------------------------------------------------------
    logic       rd_sel;
    logic [1:0] rd_word;
    logic       rr_sel;
    logic       sel_for_read;
    logic       read_accept;

    always_comb begin
        if (rd_word != 2'd0) begin
            sel_for_read = rd_sel;
        end else if (!fifo_empty_e0 && !fifo_empty_e1) begin
            sel_for_read = rr_sel;
        end else if (!fifo_empty_e0) begin
            sel_for_read = 1'b0;
        end else begin
            sel_for_read = 1'b1;
        end
    end

    assign fifo_empty    = (rd_word != 2'd0) ? 1'b0
                                             : (fifo_empty_e0 && fifo_empty_e1);
    assign read_accept   = fifo_rd_en && !fifo_empty;
    assign fifo_rd_en_e0 = read_accept && (sel_for_read == 1'b0);
    assign fifo_rd_en_e1 = read_accept && (sel_for_read == 1'b1);

    always_ff @(posedge clk62p5) begin
        if (reset) begin
            rd_sel  <= 1'b0;
            rd_word <= 2'd0;
            rr_sel  <= 1'b0;
        end else if (read_accept) begin
            rd_sel <= sel_for_read;
            if (rd_word == 2'd2) begin
                rd_word <= 2'd0;
                rr_sel  <= ~sel_for_read;
            end else begin
                rd_word <= rd_word + 2'd1;
            end
        end
    end

    assign fifo_data = rd_sel ? fifo_data_e1 : fifo_data_e0;
    assign fifo_full = fifo_full_e0 | fifo_full_e1;

endmodule


module trigger_primitive_generator_engine #(
    parameter int HIT_THRESHOLD_WIDTH = 8,
    parameter int MIN_WIDTH           = 1,
    parameter int CHANNEL_BASE        = 0,
    parameter int NUM_CHANNELS        = 32
)(
    input  logic clk62p5,  // engine processing / FIFO write clock
    input  logic reset,

    // Half of the aligned ADC frame: NUM_CHANNELS channels.
    input  logic [tpg_types_pkg::ADC_WIDTH-1:0] adc_in [0:NUM_CHANNELS-1],
    input  logic                                aligned,
    input  logic [tpg_types_pkg::TIMESTAMP_WIDTH-1:0] timestamp_in,

    input  logic [tpg_types_pkg::TP_VERSION_WIDTH-1:0] version,
    input  logic [tpg_types_pkg::TP_DETID_WIDTH-1:0]   detid,

    input  logic [tpg_types_pkg::BOARD_ID_WIDTH-1:0]   boardid,
    input  logic [tpg_types_pkg::GROUP_ID_WIDTH-1:0]   groupid,

    input  logic [HIT_THRESHOLD_WIDTH-1:0]      hit_threshold,

    input  logic                                fifo_rd_en,
    output logic [63:0]                         fifo_data,
    output logic                                fifo_empty,
    output logic                                fifo_full
);

    import tpg_types_pkg::*;

    localparam int TP_CHANNEL_PAD_WIDTH =
        TP_CHANNEL_WIDTH - BOARD_ID_WIDTH - GROUP_ID_WIDTH - CHANNEL_INDEX_WIDTH;

    localparam logic [CHANNEL_INDEX_WIDTH-1:0] CHANNEL_BASE_S = CHANNEL_BASE;

    // init_ped now owns the per-channel startup sequence. This single bit is
    // used only to make the first complete channel sweep independent of LUTRAM
    // power-up contents.
    logic state_initialized;

    // processing is the frame-valid state for the shared engine.
    // It prevents any LUTRAM write before the first real aligned frame has
    // been loaded and stops processing cleanly if input frames stop.
    logic processing;

    logic raw_init;
    logic absrs_init;
    logic hit_enable;
    // ------------------------------------------------------------------------
    // Per-channel persistent state.
    // ------------------------------------------------------------------------
    typedef struct packed {
        logic [HIT_STATE_WIDTH-1:0]              hit;
        logic [ABS_RUNNING_SUM_STATE_WIDTH-1:0]  absr;
    } channel_state_t;

    localparam int CHANNEL_STATE_WIDTH = $bits(channel_state_t);

    typedef union packed {
        channel_state_t                    field;
        logic [CHANNEL_STATE_WIDTH-1:0]     bits;
    } channel_state_u;

    typedef union packed {
        hit_state_t                        field;
        logic [HIT_STATE_WIDTH-1:0]         bits;
    } hit_state_u;

    (* ram_style = "distributed" *)
    logic [CHANNEL_STATE_WIDTH-1:0] state_mem [0:NUM_CHANNELS-1];

    // init_ped has a different state lifetime from the continuously running
    // processing chain, so keep its per-channel context in a separate LUTRAM.
    (* ram_style = "distributed" *)
    logic [INIT_PED_STATE_WIDTH-1:0] init_ped_state_mem [0:NUM_CHANNELS-1];

    channel_state_u state_current;
    channel_state_u state_next;

    init_ped_state_u init_ped_state_current;
    logic [INIT_PED_STATE_WIDTH-1:0] init_ped_state_next;


    logic [ABS_RUNNING_SUM_STATE_WIDTH-1:0] absr_state_next;
    logic [HIT_STATE_WIDTH-1:0]             hit_state_next_bits;

    hit_state_u hit_state_current;

    // ------------------------------------------------------------------------
    // Channel serializer.
    // ------------------------------------------------------------------------
    logic [ADC_WIDTH-1:0] adc_frame [0:NUM_CHANNELS-1];
    logic [TIMESTAMP_WIDTH-1:0]     frame_timestamp;

    logic [CHANNEL_INDEX_WIDTH-1:0] channel_index;
    logic [CHANNEL_INDEX_WIDTH-1:0] channel_id;

    logic [ADC_WIDTH-1:0] adc_selected;

    // The serializer address plus the engine's channel base forms the 6-bit
    // local channel identifier.
    assign channel_id   = CHANNEL_BASE_S + channel_index;
    assign adc_selected = adc_frame[channel_index];

    // The first complete channel pass after reset does not depend on LUTRAM
    // power-up values.  The normal processing state starts from zero; init_ped
    // starts from the explicit package-defined initial state.
    assign state_current.bits = state_initialized
                              ? state_mem[channel_index]
                              : '0;

    assign init_ped_state_current.bits = state_initialized
                                       ? init_ped_state_mem[channel_index]
                                       : INIT_PED_STATE_INITIAL.bits;

    assign hit_state_current.bits = state_current.field.hit;

    // ------------------------------------------------------------------------
    // Shared combinational algorithm engine.
    // ------------------------------------------------------------------------
    logic [ADC_WIDTH-1:0]          adc_after_init;
    logic signed [HIT_IN_WIDTH-1:0] filtered;
    logic                            hit_valid_comb;

    // Initial pedestal acquisition and per-channel startup controller.  There
    // is no register between adc_selected and adc_after_init, so the selected
    // channel remains aligned with the downstream per-channel state.
    init_ped u_init_ped (
        .adc_in      (adc_selected),
        .state_in    (init_ped_state_current.bits),
        .state_out   (init_ped_state_next),
        .adc_out     (adc_after_init),
        .raw_init    (raw_init),
        .absrs_init  (absrs_init),
        .hit_enable  (hit_enable)
    );

    abs_running_sum u_abs_running_sum (
        .adc_in       (adc_after_init),
        .raw_init     (raw_init),
        .absrs_init   (absrs_init),
        .state_in     (state_current.field.absr),
        .state_out    (absr_state_next),
        .filtered_out (filtered)
    );

    absr_hit_finder #(
        .HIT_THRESHOLD_WIDTH (HIT_THRESHOLD_WIDTH),
        .MIN_WIDTH           (MIN_WIDTH)
    ) u_hit_finder (
        .filtered_in   (filtered),
        .hit_enable    (hit_enable),
        .timestamp_low (frame_timestamp[HIT_START_TIME_WIDTH-1:0]),
        .hit_threshold (hit_threshold),
        .state_in      (state_current.field.hit),
        .state_out     (hit_state_next_bits),
        .hit_valid     (hit_valid_comb)
    );

    always_comb begin
        state_next.field.absr = absr_state_next;
        state_next.field.hit  = hit_state_next_bits;
    end

    // ------------------------------------------------------------------------
    // Completed-hit timestamp reconstruction and TP record construction.
    // ------------------------------------------------------------------------

    //
    // Only the low HIT_START_TIME_WIDTH bits of the hit-start timestamp are
    // stored per channel. At hit_end, frame_timestamp is later than the hit
    // start. Assuming the hit duration is less than one 16-bit timestamp wrap,
    // the upper bits are either the current upper bits or one less.
    //
    logic [TIMESTAMP_WIDTH-HIT_START_TIME_WIDTH-1:0] hit_start_time_high;
    logic [TIMESTAMP_WIDTH-1:0]                      hit_start_time;

    always_comb begin
        hit_start_time_high =
            frame_timestamp[TIMESTAMP_WIDTH-1:HIT_START_TIME_WIDTH];

        if (hit_state_current.field.start_time_low >
            frame_timestamp[HIT_START_TIME_WIDTH-1:0])
            hit_start_time_high = hit_start_time_high - 1'b1;

        hit_start_time = {
            hit_start_time_high,
            hit_state_current.field.start_time_low
        };
    end

    // The 192-bit TP format is defined in tpg_types_pkg.sv.
    // Fill named fields, then use the union bit view for the FIFO.
    tpg_hit_u tpg_hit_record;

    logic [TPG_HIT_WIDTH-1:0] fifo_din;
    logic                     fifo_wr_en;

    always_comb begin
        tpg_hit_record.bits = '0;

        tpg_hit_record.field.tp_id               = TP_ID;
        tpg_hit_record.field.version             = version;
        tpg_hit_record.field.detid               = detid;

        // 16-bit channel field:
        //   [15:12] reserved = 0
        //   [11: 9] board_id
        //   [ 8: 6] group_id
        //   [ 5: 0] channel_id
        tpg_hit_record.field.channel = {
            {TP_CHANNEL_PAD_WIDTH{1'b0}},
            boardid,
            groupid,
            channel_id
        };

        tpg_hit_record.field.time_over_threshold =
            hit_state_current.field.width_accum;

        tpg_hit_record.field.time_start =
            hit_start_time;

        tpg_hit_record.field.sadc =
            hit_state_current.field.sadc_accum;
        tpg_hit_record.field.peak_time =
            hit_state_current.field.peak_time_from_start;
        tpg_hit_record.field.peak_charge =
            hit_state_current.field.peak_accum;
    end

    assign fifo_din   = tpg_hit_record.bits;
    assign fifo_wr_en = processing && hit_valid_comb;

    hit_fifo u_hit_fifo (
        .wr_clk (clk62p5),
        .rd_clk (clk62p5),
        .reset  (reset),

        .din   (fifo_din),
        .wr_en (fifo_wr_en),

        .rd_en (fifo_rd_en),
        .dout  (fifo_data),

        .empty (fifo_empty),
        .full  (fifo_full)
    );

    // ------------------------------------------------------------------------
    // Context write-back and frame control.
    // ------------------------------------------------------------------------
    // The LUTRAMs are intentionally not reset. processing stays low until the
    // first real aligned ADC frame is captured, so no undefined adc_frame data
    // can be written into either state RAM. During that first complete sweep,
    // state_current is forced to zero and init_ped_state_current is forced to
    // INIT_PED_STATE_INITIAL. After the last channel is committed, normal
    // LUTRAM readback is enabled with state_initialized.
    always_ff @(posedge clk62p5) begin
        if (reset) begin
            channel_index     <= '0;
            frame_timestamp   <= '0;
            processing        <= 1'b0;
            state_initialized <= 1'b0;
        end else begin
            if (processing) begin
                state_mem[channel_index]          <= state_next.bits;
                init_ped_state_mem[channel_index] <= init_ped_state_next;

                if (channel_index == NUM_CHANNELS-1) begin
                    // All entries now contain defined state.
                    state_initialized <= 1'b1;

                    // aligned is expected here for continuous frame input.
                    // The current channel result is committed while the
                    // next frame is loaded.
                    if (aligned) begin
                        for (int i = 0; i < NUM_CHANNELS; i++) begin
                            adc_frame[i] <= adc_in[i];
                        end

                        frame_timestamp <= timestamp_in;
                        channel_index   <= '0;
                        processing      <= 1'b1;
                    end else begin
                        channel_index <= '0;
                        processing    <= 1'b0;
                    end
                end else begin
                    channel_index <= channel_index + 1'b1;
                end
            end else if (aligned) begin
                // First frame after reset, or restart after an input gap.
                // Capture only; processing begins on the following clock.
                for (int i = 0; i < NUM_CHANNELS; i++) begin
                    adc_frame[i] <= adc_in[i];
                end

                frame_timestamp <= timestamp_in;
                channel_index   <= '0;
                processing      <= 1'b1;
            end
        end
    end

endmodule
