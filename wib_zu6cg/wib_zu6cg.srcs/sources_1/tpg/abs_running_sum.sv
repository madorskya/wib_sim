module abs_running_sum (
    input  logic [tpg_types_pkg::ADC_WIDTH-1:0] adc_in,
    input  logic                                raw_init,
    input  logic                                absrs_init,

    input  logic [tpg_types_pkg::ABS_RUNNING_SUM_STATE_WIDTH-1:0] state_in,
    output logic [tpg_types_pkg::ABS_RUNNING_SUM_STATE_WIDTH-1:0] state_out,

    output logic signed [tpg_types_pkg::HIT_IN_WIDTH-1:0] filtered_out
);

    import tpg_types_pkg::*;

    // Local structured view of the flat state-vector interface.
    typedef union packed {
        abs_running_sum_state_t                    field;
        logic [ABS_RUNNING_SUM_STATE_WIDTH-1:0]    bits;
    } state_u;

    state_u s_in;
    state_u s_out;

    logic signed [ABSR_WIDTH-1:0] raw_pedsub;
    logic        [ABSR_WIDTH-1:0] absr_state_out;
    logic        [ABSR_WIDTH-1:0] absr_value;

    logic [RAW_PED_STATE_WIDTH-1:0]  raw_state_out;
    logic [FILT_PED_STATE_WIDTH-1:0] filt_state_out;

    assign s_in.bits = state_in;
    assign state_out = s_out.bits;

    // Raw ADC pedestal estimation and subtraction.
    frugal_pedestal #(
        .IN_WIDTH    (ADC_WIDTH),
        .OUT_WIDTH   (ABSR_WIDTH),
        .ACCUM_LIMIT (PED_ACCUM_LIMIT)
    ) raw_pedestal_inst (
        .init        (raw_init),
        .sample_in   (adc_in),
        .state_in    (s_in.field.raw),
        .state_out   (raw_state_out),
        .pedsub_out  (raw_pedsub)
    );

    // Absolute running sum.
    absR_core absR_core_inst (
        .pedsub_in  (raw_pedsub),
        .state_in   (s_in.field.absr),
        .state_out  (absr_state_out),
        .absrs_out  (absr_value)
    );

    // Pedestal estimation and subtraction on the ABSR output.
    frugal_pedestal #(
        .IN_WIDTH    (ABSR_WIDTH),
        .OUT_WIDTH   (HIT_IN_WIDTH),
        .ACCUM_LIMIT (PED_ACCUM_LIMIT)
    ) absr_pedestal_inst (
        .init        (absrs_init),
        .sample_in   (absr_value),
        .state_in    (s_in.field.filt),
        .state_out   (filt_state_out),
        .pedsub_out  (filtered_out)
    );

    always_comb begin
        s_out.field.raw  = raw_state_out;
        s_out.field.absr = absr_state_out;
        s_out.field.filt = filt_state_out;
    end

endmodule
