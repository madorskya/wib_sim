module absR_core (
    input  logic signed [tpg_types_pkg::ABSR_WIDTH-1:0] pedsub_in,

    input  logic        [tpg_types_pkg::ABSR_WIDTH-1:0] state_in,
    output logic        [tpg_types_pkg::ABSR_WIDTH-1:0] state_out,
    output logic        [tpg_types_pkg::ABSR_WIDTH-1:0] absrs_out
);

    import tpg_types_pkg::*;

    // ABS running-sum algorithm:
    //
    //   next = R * state + abs(sample) / S
    //
    // Current constants:
    //   R = 0.55 ~= 141 / 256 = 0.55078125
    //   S = 2
    //
    // Keep these as fixed constants for now. R uses a Q8 representation and
    // S=2 is implemented by a one-bit right shift.
    localparam int R_NUM   = 141;
    localparam int R_SHIFT = 8;
    localparam int S_SHIFT = 1;

    localparam int R_BITS     = $clog2(R_NUM + 1);
    localparam int CALC_WIDTH = ABSR_WIDTH + R_BITS + 1;

    localparam logic [ABSR_WIDTH-1:0] ABSRS_MAX = {ABSR_WIDTH{1'b1}};

    logic [ABSR_WIDTH-1:0]  abs_sample;
    logic [CALC_WIDTH-1:0]  decay_mult;
    logic [CALC_WIDTH-1:0]  decay_term;
    logic [CALC_WIDTH-1:0]  sample_term;
    logic [CALC_WIDTH-1:0]  next_absrs;

    always_comb begin
        if (pedsub_in < 0)
            abs_sample = -pedsub_in;
        else
            abs_sample = pedsub_in;

        decay_mult = state_in * R_NUM;
        decay_term = decay_mult >> R_SHIFT;

        sample_term = abs_sample >> S_SHIFT;

        next_absrs = decay_term + sample_term;

        if (next_absrs > ABSRS_MAX)
            state_out = ABSRS_MAX;
        else
            state_out = next_absrs[ABSR_WIDTH-1:0];
    end

    // Feed the newly calculated running sum directly to the second pedestal.
    assign absrs_out = state_out;

endmodule
