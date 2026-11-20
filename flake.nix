{
  description = "AXI4-Stream to ESP32 PARLIO transmitter";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { nixpkgs, ... }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
      # 1.0.0 cannot open the Colorlight's CMSIS-DAP probe
      openfpgaloader = pkgs: pkgs.openfpgaloader.overrideAttrs (_: {
        version = "0.12.1";
        src = pkgs.fetchFromGitHub {
          owner = "trabucayre";
          repo = "openFPGALoader";
          rev = "v0.12.1";
          hash = "sha256-iJSTiOcW15q3mWmMhe5wmO11cu2xfAI9zCsoB33ujWQ=";
        };
      });
    in {
      devShells = forAll (pkgs: {
        # bsc and iverilog for make verilog and make test, the rest for the Colorlight example
        default = pkgs.mkShell {
          packages = with pkgs; [ gnumake bluespec iverilog yosys nextpnr trellis (openfpgaloader pkgs) ];
        };
      });
    };
}
