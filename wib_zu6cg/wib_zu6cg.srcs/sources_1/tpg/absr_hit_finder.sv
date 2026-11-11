module absr_hit_finder #(
    parameter int HIT_THRESHOLD_WIDTH = 8,
    parameter int MIN_WIDTH           = 1
)(
    input  logic signed [tpg_types_pkg::HIT_IN_WIDTH-1:0] filtered_in,
    input  logic                                                hit_enable,
    input  logic        [HIT_THRESHOLD_WIDTH-1:0]               hit_threshold,
    input  logic [tpg_types_pkg::HIT_START_TIME_WIDTH-1:0]       timestamp_low,
    input  logic [tpg_types_pkg::HIT_STATE_WIDTH-1:0]           state_in,
    output logic [tpg_types_pkg::HIT_STATE_WIDTH-1:0]           state_out,
    output logic                                                hit_valid
);

    import tpg_types_pkg::*;

    localparam logic [HIT_TIME_WIDTH-1:0] MIN_WIDTH_S = MIN_WIDTH;

    typedef union packed {
        hit_state_t                   field;
        logic [HIT_STATE_WIDTH-1:0]   bits;
    } hit_state_u;

    hit_state_u s_in;
    hit_state_u s_out;

    logic signed [HIT_IN_WIDTH-1:0] hit_threshold_s;
    logic                           hit_now;
    logic                           hit_start;
    logic                           hit_end;

    assign s_in.bits = state_in;
    assign state_out = s_out.bits;

    assign hit_threshold_s = $signed({1'b0, hit_threshold});

    assign hit_now   = hit_enable && (filtered_in > hit_threshold_s);
    assign hit_start = hit_now && !s_in.field.isHit;
    assign hit_end   = s_in.field.isHit && !hit_now;

    assign hit_valid = hit_end &&
                       (s_in.field.width_accum >= MIN_WIDTH_S);

    always_comb begin
        s_out.field.isHit = hit_now;

        // First sample above threshold.
        if (hit_start) begin
            s_out.field.sadc_accum           = filtered_in;
            s_out.field.peak_accum           = filtered_in;
            s_out.field.width_accum          = {{(HIT_TIME_WIDTH-1){1'b0}}, 1'b1};
            s_out.field.peak_time_from_start = '0;
            s_out.field.start_time_low       = timestamp_low;

        end

        // Additional sample in the same hit.
        else if (hit_now && s_in.field.isHit) begin
            s_out.field.sadc_accum  = s_in.field.sadc_accum + filtered_in;
            s_out.field.width_accum = s_in.field.width_accum + 1'b1;
            s_out.field.start_time_low = s_in.field.start_time_low;

            if (filtered_in > s_in.field.peak_accum) begin
                s_out.field.peak_accum = filtered_in;
                s_out.field.peak_time_from_start = s_in.field.width_accum;
            end else begin
                s_out.field.peak_accum = s_in.field.peak_accum;
                s_out.field.peak_time_from_start =
                    s_in.field.peak_time_from_start;
            end
        end

        // No active hit. Retain the completed hit fields so the TPG can
        // register hit_valid and expose the matching data on the same cycle.
        // The next hit start overwrites the completed hit information.        
        else begin
            s_out.field.start_time_low       = s_in.field.start_time_low;
            s_out.field.sadc_accum           = s_in.field.sadc_accum;
            s_out.field.peak_accum           = s_in.field.peak_accum;
            s_out.field.width_accum          = s_in.field.width_accum;
            s_out.field.peak_time_from_start = s_in.field.peak_time_from_start;
        end
    end

endmodule
