# Hardening baseline for docker-lane hosts (phase A per research 2026-11-15).
# Scope: sshd policy, nftables default-deny input, kernel sysctl/params.
# Deliberately NOT here: forward-chain policy (Docker owns FORWARD today),
# egress filtering (monitor-only until designed), modules_disabled/lockdown
# (brick risk without preloaded-module audit), LUKS/TPM + impermanence (phases B/C).
{ lib, config, pkgs, ... }:
let
  # One dport declaration serves both the ruleset below and verify.nix
  # (security.hardening.inputDports), so the live-set expectation cannot
  # drift from the installed rules.
  sshPort = 22;
  hairpinDports = [ 443 9000 9001 ];
  nfsPort = 2049;
  nfsDports = lib.optional config.services.nfs.server.enable nfsPort;
  inputDports = lib.unique ([ sshPort ] ++ hairpinDports ++ nfsDports);

  # knfsd speaks on exactly one port when the fleet speaks NFSv4: the CSI
  # storage class pins nfsvers=4.2 and kubelet inline volumes default to v4,
  # so the v3 portmap trio (111/20048/32803) stays closed. The export list
  # (services.nfs.server.exports) already scopes WHO per dataset; this names
  # the single port and mirrors the export net.
  nfsInputRule = lib.optionalString (nfsDports != [ ]) ''
          ip saddr 192.168.100.0/24 tcp dport ${toString nfsPort} ct state new accept

'';
  # journald's render path flipped between the locked rev (26.05.x) and
  # nixos-unstable (now 26.11.x): `storage` renamed into `settings.Journal`
  # and `extraConfig` removed outright — a hard assert, silently dropping
  # Seal=yes (build gate caught it, run 43771273732). Version is monotonic
  # and pure to evaluate; probing `options` from a module of the same
  # evalModules pass instead would recurse.
  # If a hand-picked pin ever lands between the remap merge and the
  # 26.11 version bump, the old branch misroutes LOUD — assert at gate
  # time, never silently.
  journaldSettingsRender = lib.versionAtLeast lib.version "26.11";

  # SSH door policy. Default keeps today's any-source accept (LAN is
  # edge-protected by the gateway). A host whose sole admin path is one
  # workstation can pin security.hardening.sshAllowFrom to that address
  # list, so scans never reach sshd at all. Escape lane when narrowing:
  # the initrd SSH on :2222 runs before this ruleset loads.
  sshSrc = config.security.hardening.sshAllowFrom;
  sshSrcPrefix =
    if sshSrc == [ "0.0.0.0/0" ] then ""
    else "ip saddr { ${lib.concatStringsSep ", " sshSrc} } ";
in
{
  imports = [
    ./hardening-options.nix
    # journald: survive reboots, and prove the log was not edited afterwards.
    (lib.optionalAttrs journaldSettingsRender {
      services.journald.settings.Journal = {
        Storage = "persistent";
        Seal = "yes";
      };
    })
    (lib.optionalAttrs (!journaldSettingsRender) {
      services.journald.storage = "persistent";
      services.journald.extraConfig = ''
        Seal=yes
      '';
    })
  ];

  security.hardening.inputDports = inputDports;

  # ---- sshd: complete the key-only lane --------------------------------
  # Do not pin ciphers/KEX: OpenSSH 10.x defaults are post-quantum hybrid;
  # hand-curated lists are downgrades in disguise.
  services.openssh.settings = {
    PermitRootLogin = "prohibit-password";
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
    AuthenticationMethods = "publickey";
    MaxAuthTries = 3;
    LoginGraceTime = 30;
    MaxStartups = "10:30:100";
    ClientAliveInterval = 300;
    ClientAliveCountMax = 3;
    X11Forwarding = false;
  };

  # ---- nftables: default-deny input, self-owned ruleset -----------------
  # NixOS firewall module off; this ruleset is the only input policy.
  # Docker's published-port DNAT path traverses PREROUTING/FORWARD in its own
  # tables (iptables-nft shim) and is unaffected by this input hook; the
  # forward chain stays accept until the DOCKER-USER policy phase.
  # NOTE: an nftables SERVICE RESTART mid-run flushes the whole ruleset,
  # including Docker's shim tables — `systemctl restart docker` right after
  # to re-sync published ports. Cold boot has no such race (dockerd starts
  # after nftables) — proven on bifrostix 2026-11-15.
  networking.firewall.enable = false;
  # Automates the NOTE above. The deletions path wipes Docker's shim tables
  # on any mid-run restart, stranding every published port while containers
  # still look healthy and ports_allow stays green (PR #12696 incident:
  # gateway died under an nft rule edit; ssh was the only survivor). The
  # restart fires only when docker is already active — cold boot keeps the
  # ordering the NOTE describes. Cost: containers blink ~10s per reload.
  systemd.services.nftables.serviceConfig.ExecStartPost = lib.mkAfter [
    (pkgs.writeShellScript "nftables-reload-docker" ''
      if ${pkgs.systemd}/bin/systemctl is-active --quiet docker.service; then
        ${pkgs.systemd}/bin/systemctl restart docker.service
      fi
    '')
  ];

  networking.nftables = {
    enable = true;
    ruleset = ''
      table inet filter {
        chain input {
          type filter hook input priority 0; policy drop;

          ct state established,related accept
          ct state invalid drop
          iif "lo" accept

          # ICMP: keep error + NDP types or IPv6 silently breaks
          icmp type { destination-unreachable, time-exceeded, parameter-problem, echo-request } accept
          icmpv6 type { destination-unreachable, packet-too-big, time-exceeded, parameter-problem, nd-neighbor-solicit, nd-neighbor-advert, nd-router-solicit, nd-router-advert } accept
          meta l4proto icmpv6 icmpv6 type nd-redirect drop

          # SSH: throttled; source set by security.hardening.sshAllowFrom
          ${sshSrcPrefix}tcp dport ${toString sshPort} ct state new limit rate 30/minute burst 20 packets accept

          # Container hairpin: an in-bridge reverse proxy (traefik) reaches
          # host-published backends via the docker0 gateway address, so those
          # new flows land in INPUT, not FORWARD. Compose project bridges are
          # hashed (br-XXXX), so the source range names the docker space and
          # the ports name exactly what may be reached: silo API + console
          # (9000, 9001) and the host ingress itself (443), which containers
          # like the silo console call by public URL for STS login tokens.
          ip saddr 172.16.0.0/12 tcp dport { ${lib.concatMapStringsSep ", " toString hairpinDports} } ct state new accept

          ${nfsInputRule}# Rate-limited log of new drops, then fall through to policy drop
          ct state new counter limit rate 10/minute log prefix "nft-input-drop: "
        }

        chain forward {
          type filter hook forward priority 0; policy accept;
          # Docker traffic (overlay2 bridge + published ports) lives here.
          # Tighten in the egress/forward policy phase, not before.
        }

        chain output {
          type filter hook output priority 0; policy accept;
        }
      }
    '';
  };

  # ---- kernel: sysctl baseline (CIS-L1/kspp consensus, Docker-safe) ----
  # rp_filter=2 (loose): strict mode can drop correctly-NAT'd container
  # return paths. Forwarding is declared, not left to Docker's runtime
  # flip — Tailscale relay needs BOTH v4 and v6 forwarding on.
  # unprivileged BPF off (BPF loader needs CAP_BPF); perf_event_paranoid 3.
  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv6.conf.all.forwarding" = 1;
    "kernel.dmesg_restrict" = 1;
    "kernel.kptr_restrict" = 2;
    "kernel.yama.ptrace_scope" = 1;
    "kernel.perf_event_paranoid" = 3;
    "kernel.unprivileged_bpf_disabled" = 1;
    "net.core.bpf_jit_harden" = 2;
    "kernel.randomize_va_space" = 2;
    "fs.protected_symlinks" = 1;
    "fs.protected_hardlinks" = 1;
    "fs.protected_fifos" = 2;
    "fs.protected_regular" = 2;
    "vm.mmap_min_addr" = 65536;
    "dev.tty.ldisc_autoload" = 0;
    "net.ipv4.tcp_syncookies" = 1;
    "net.ipv4.conf.all.accept_redirects" = 0;
    "net.ipv4.conf.default.accept_redirects" = 0;
    "net.ipv6.conf.all.accept_redirects" = 0;
    "net.ipv6.conf.default.accept_redirects" = 0;
    "net.ipv4.conf.all.secure_redirects" = 0;
    "net.ipv4.conf.all.send_redirects" = 0;
    "net.ipv4.conf.default.send_redirects" = 0;
    "net.ipv4.conf.all.accept_source_route" = 0;
    "net.ipv6.conf.all.accept_source_route" = 0;
    "net.ipv4.conf.all.rp_filter" = 2;
    "net.ipv4.conf.default.rp_filter" = 2;
    "net.ipv4.conf.all.log_martians" = 1;
    # Headless doctrine: panic is recovery on an unattended box.
    "kernel.softlockup_panic" = 1;
    "kernel.panic" = 30;
    # NOT set: kernel.modules_disabled (write-once, breaks overlay2/nft
    # autoloading), hung_task_panic (a wedged volume would panic the host),
    # user.max_user_namespaces=0 (kills runc).
  };

  boot.kernelParams = [
    "slab_nomerge"
    "page_poison=1"
    "page_alloc.shuffle=1"
    "debugfs=off"
  ];

  # ---- integrity + audit (phase A2, 2026-11-15) --------------------------
  # journald persistent + Seal render per-pin below (option-shape flipped
  # between the locked rev and current nixos-unstable).

  # auditd: the second channel journald lacks — execve/euid attribution.
  # -w watches + only two cheap syscall families (time change, module load).
  # Deliberately absent: syscall-level execve tracing (CIS L2 noise),
  # -e 2 immutable mode and failure=panic (brick-adjacent on a remote box),
  # watches under /var/lib/docker (fires on every pull/build — audit the
  # control plane, not the data plane).
  # NixOS quirk: /etc files are materialized store symlinks; a store-path
  # change means a rebuild happened, which is visible in generations anyway.
  security.auditd.enable = true;
  security.audit.rules = [
    "-b 8192"
    "-w /etc/passwd -p wa -k identity"
    "-w /etc/shadow -p wa -k identity"
    "-w /etc/group -p wa -k identity"
    "-w /etc/sudoers -p wa -k identity"
    "-w /etc/sudoers.d -p wa -k identity"
    "-w /etc/ssh/sshd_config.d -p wa -k sshd"
    "-w /etc/audit/ -p wa -k auditconfig"
    "-w /var/log/audit/ -p wa -k logchange"
    "-a always,exit -F arch=b64 -S adjtimex,settimeofday,clock_settime -k time-change"
    "-w /etc/localtime -p wa -k time-change"
    "-a always,exit -F arch=b64 -S init_module,finit_module,delete_module -k modules"
    "-w /etc/modprobe.d -p wa -k modules"
    "-w /run/current-system/sw/bin/sudo -p x -k privesc"
    "-w /run/current-system/sw/bin/su -p x -k privesc"
    "-w /etc/docker -p wa -k docker"
    "-w /run/docker.sock -p wa -k docker"
  ];

  # OOM doctrine: zram (already on) buys time; earlyoom spends it — kills the
  # runaway before global thrash. Not paired with systemd-oomd (never both).
  services.earlyoom = {
    enable = true;
    # Kill container-y offenders slightly earlier than default thresholds.
    freeMemThreshold = 5;
  };

  # polkit: harden-before-present. Polkit is currently disabled on this
  # headless host (enable evaluates false), so this block is not a live
  # surface today — it is the pin for the day something pulls it in:
  # setuid pkexec wrapper stays opt-in, auth-reuse window 300 s -> 30 s
  # (upstream default). Options verified at pin d5cc68339997:
  # nixos/modules/security/polkit.nix (moved out of services/security in
  # the 26.11 restructure; enablePkexecWrapper :31, Polkitd.ExpirationSeconds :42).
  security.polkit = {
    enablePkexecWrapper = false;
    settings.Polkitd.ExpirationSeconds = 30;
  };
}
