# Option declarations for the hardening baseline. Separate file because
# hardening.nix is a pure config module; a module with top-level `options`
# must also wrap all config in an explicit `config` attribute.
{ lib, ... }:
{
  options.security.hardening.sshAllowFrom = lib.mkOption {
    type = with lib.types; listOf str;
    default = [ "0.0.0.0/0" ];
    example = [ "192.168.30.100" ];
    description = "Source addresses accepted for tcp/22. The default keeps every source (LAN trust). Narrow it on hosts with one admin workstation.";
  };

  options.security.hardening.inputDports = lib.mkOption {
    type = with lib.types; listOf port;
    default = [ ];
    description = "TCP dports accepted in the inet filter input chain. hardening.nix declares this list for the ruleset and verify.nix compares it against the live chain.";
  };
}
