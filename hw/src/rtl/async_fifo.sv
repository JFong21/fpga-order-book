module async_fifo #(
    parameter int WIDTH = 8,
    parameter int DEPTH = 16
)(
    // Write domain
    input  logic             wr_clk,
    input  logic             wr_rst,
    input  logic             wr_en,
    input  logic [WIDTH-1:0] wr_data,
    output logic             full,
    // Read domain
    input  logic             rd_clk,
    input  logic             rd_rst,
    input  logic             rd_en,
    output logic [WIDTH-1:0] rd_data,
    output logic             empty
);
    reg [DATA_WIDTH-1:0] fifo_mem [0:FIFO_DEPTH-1];
    reg [$clog2(FIFO_DEPTH)-1:0] write_ptr;
    reg [$clog2(FIFO_DEPTH)-1:0] read_ptr;
    reg [$clog2(FIFO_DEPTH):0] write_ptr_gray;
    reg [$clog2(FIFO_DEPTH):0] read_ptr_gray;

    assign write_ptr_gray = (write_ptr >> 1) ^ write_ptr;
    assign read_ptr_gray = (read_ptr >> 1) ^ read_ptr;

    assign empty = (rd_ptr_gray == wr_ptr_gray_sync2);
    assign full = ((write_ptr_gray_sync2[($clog2(FIFO_DEPTH))] != read_ptr_gray[($clog2(FIFO_DEPTH))]) &&
                   (write_ptr_gray_sync2[($clog2(FIFO_DEPTH)-1):0] == read_ptr_gray[($clog2(FIFO_DEPTH)-1):0]));

    //sync write pointer to read clock domain
    reg [$clog2(FIFO_DEPTH):0] write_ptr_gray_sync1;
    reg [$clog2(FIFO_DEPTH):0] write_ptr_gray_sync2;
    always_ff @( posedge rd_clk ) begin
        write_ptr_gray_sync1 <= write_ptr_gray;
        write_ptr_gray_sync2 <= write_ptr_gray_sync1;
    end

    // Write logic
    always @(posedge wr_clk or negedge wr_rst) begin
        if(wr_rst) begin
            write_ptr <= 0;
        end else if(wr_en & !full) begin
            write_ptr <= write_ptr + 1;
            fifo_mem[write_ptr_gray_sync2] <= wr_data;
        end else begin
            fifo_mem[write_ptr_gray_sync2] <= fifo_mem[write_ptr_gray_sync2]; // Hold value
        end
    end

    // Read logic
    always @(posedge rd_clk or negedge rd_rst) begin
        if(rd_rst) begin
            read_ptr <= 0;
        end else if(rd_en & !empty) begin
            read_ptr <= read_ptr + 1;
            rd_data <= fifo_mem[read_ptr_gray];
        end else begin
        end
    end

endmodule