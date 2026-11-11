module frugal_pedestal #(
    parameter int IN_WIDTH    = 14,
    parameter int OUT_WIDTH   = 15,
    parameter int ACCUM_LIMIT = 10,

    parameter int ACCUM_WIDTH = $clog2(ACCUM_LIMIT + 2) + 1,
    parameter int STATE_WIDTH = OUT_WIDTH + ACCUM_WIDTH
)(
    input  logic                         init,
    input  logic [IN_WIDTH-1:0]          sample_in,

    input  logic [STATE_WIDTH-1:0]       state_in,
    output logic [STATE_WIDTH-1:0]       state_out,

    output logic signed [OUT_WIDTH-1:0]  pedsub_out
);

    localparam logic signed [ACCUM_WIDTH-1:0] ACCUM_LIMIT_S = ACCUM_LIMIT;

    // Local implementation view of the pedestal state.  The packed-vector
    // interface keeps this primitive generic and independent of tpg_types_pkg.
    typedef struct packed {
        logic signed [OUT_WIDTH-1:0]   pedestal;
        logic signed [ACCUM_WIDTH-1:0] accum;
    } state_fields_t;

    typedef union packed {
        state_fields_t          field;
        logic [STATE_WIDTH-1:0] bits;
    } state_u;

    state_u s_in;
    state_u s_out;

    logic signed [OUT_WIDTH-1:0]   sample;
    logic signed [OUT_WIDTH-1:0]   pedestal_next;
    logic signed [ACCUM_WIDTH-1:0] accum_trial;
    logic signed [ACCUM_WIDTH-1:0] accum_next;

    assign s_in.bits = state_in;
    assign state_out = s_out.bits;
    assign sample = $signed({{(OUT_WIDTH-IN_WIDTH){1'b0}}, sample_in});

    always_comb begin
        if (init) begin
            pedestal_next = sample;
            accum_next    = '0;
            pedsub_out    = '0;
        end else begin
            accum_trial =
                (sample > s_in.field.pedestal) ? s_in.field.accum + 1'b1 :
                (sample < s_in.field.pedestal) ? s_in.field.accum - 1'b1 :
                                                 s_in.field.accum;

            if (accum_trial > ACCUM_LIMIT_S) begin
                pedestal_next = s_in.field.pedestal + 1'b1;
                accum_next    = '0;
            end else if (accum_trial < -ACCUM_LIMIT_S) begin
                pedestal_next = s_in.field.pedestal - 1'b1;
                accum_next    = '0;
            end else begin
                pedestal_next = s_in.field.pedestal;
                accum_next    = accum_trial;
            end

            // Pedestal is updated first, then subtracted from the same sample.
            pedsub_out = sample - pedestal_next;
        end

        s_out.field.pedestal = pedestal_next;
        s_out.field.accum    = accum_next;
    end

endmodule
