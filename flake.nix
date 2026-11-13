{
  description = "AXI4-Stream to ESP32 PARLIO transmitter";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { nixpkgs, ... }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in {
      devShells = forAll (pkgs: {
        # bsc and iverilog for make verilog and make test, the rest for the Colorlight example
        default = pkgs.mkShell {
          packages = with pkgs; [ gnumake bluespec iverilog yosys nextpnr trellis openfpgaloader ];
        };
      });
    };
}
