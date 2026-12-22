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
}
