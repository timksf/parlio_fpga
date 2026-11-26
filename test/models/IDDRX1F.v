// Simulation model of the ECP5 IDDRX1F cell, wrapped by src/ecp5/Ecp5Primitives.bsv.
// Q0 is D at a rising SCLK edge, Q1 is D at the falling edge after it, both appear at the next rising edge.
module IDDRX1F #(parameter GSR = "DISABLED")
    (input D, SCLK, RST, output reg Q0, Q1);
    reg rising_data, falling_data;
    always @(posedge SCLK or posedge RST)
        if (RST) rising_data <= 0;
        else rising_data <= D;
    always @(negedge SCLK or posedge RST)
        if (RST) falling_data <= 0;
        else falling_data <= D;
    always @(posedge SCLK or posedge RST)
        if (RST) begin
            Q0 <= 0;
            Q1 <= 0;
        end
        else begin
            Q0 <= rising_data;
            Q1 <= falling_data;
        end
endmodule
