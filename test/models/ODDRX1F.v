// Simulation model of the ECP5 ODDRX1F cell, wrapped by src/ecp5/Ecp5Primitives.bsv.
module ODDRX1F #(parameter GSR = "DISABLED")
    (input SCLK, RST, D0, D1, output reg Q);
    reg falling_data;
    always @(posedge SCLK or posedge RST)
        if (RST) falling_data <= 0;
        else falling_data <= D1;
    always @(posedge SCLK or negedge SCLK or posedge RST)
        if (RST) Q <= 0;
        else Q <= SCLK ? D0 : falling_data;
endmodule
