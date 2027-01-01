# Hardening verify-suite (acceptance 3, spec 2026-11-07): scheduled
# effective-state audits of the hardening baseline, pushed to the central
# store via the local vmagent. Expectations are GENERATED from the same
# config attrs that configure the host (boot.kernel.sysctl,
# services.openssh.settings, ...) — expectations and config cannot drift
# apart; they move with the module or the build fails.
#
# Design laws (spec acceptance 3 wording):
# - "effective": probe what the RUNNING system enforces (sshd -T, nft list
#   ruleset, live sysctl, ss listeners), never the config files that claim it.
# - "declarative assertions": no hand-written expectations; every expected
#   value is read from `config` at build time (lib-derived strings below).
# - "reported centrally": one prometheus gauge per check
#   (harden_check_ok{check="..."} 0|1) + harden_last_run_unix, POSTed to the
#   local vmagent /api/v1/import/prometheus (loopback, no new listener — a
#   textfile-collector dir would light node_textfile_scrape_error=1 on every
#   lane host that has not adopted the suite). vmagent adds host external
#   labels and remote-writes; HostHardenCheckFailing / HostHardenSuiteStale
#   alert on it (kubernetes/utility vmalert host-scrape rules).
#
# Failure semantics: EVERY probe failure writes 0 — including a missing probe
# binary (rc 127). Absence is red, never silent.
#
# Polarity law for allowlist checks: an empty probe result is NOT success —
# every "nothing unexpected" check first requires the expected baseline to
# exist, so a nft flush or a dead ss cannot report green by having nothing
# to compare.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.hardenVerify;

  boolStr = v: if v == true then "1" else if v == false then "0" else builtins.toString v;

  # Empty-string sysctl values are other modules' placeholders, not
  # assertions — a probe with no expectation can only lie; skip the line.
  # Effective merged declaration: baseline keys from hardening.nix plus
  # host-specific keys such as zfs.zfs_arc_max/min on nas.
  sysctlExpected = lib.mapAttrsToList
    (k: v: { key = k; val = boolStr v; })
    (lib.filterAttrs (_: v: boolStr v != "") config.boot.kernel.sysctl);

  sshExpected = lib.mapAttrs'
    (k: v: lib.nameValuePair (lib.toLower k)
      (if v == true then "yes" else if v == false then "no" else builtins.toString v))
    (lib.filterAttrs (k: _: builtins.elem k cfg.sshdCheckKeys) config.services.openssh.settings);

  # Multi-value sysctls (printk, ping_group_range) read back whitespace-
  # separated lists: compare with whitespace SQUEEZED on both sides —
  # stripping it (tr -d) glued "4 4 1 7" to "4417" and lied red.
  sysctlLines = lib.concatMapStrings
    (e: ''
      probe_sysctl "sysctl_${lib.replaceStrings [ "." ] [ "_" ] e.key}" ${lib.escapeShellArg e.key} ${lib.escapeShellArg e.val}
    '')
    sysctlExpected;

  sshLines = lib.concatStringsSep "\n" (lib.mapAttrsToList
    (k: v: ''
      probe "ssh_${k}" bash -c "sshd -T 2>/dev/null | grep -qiE '^${k}[[:space:]]+${v}$'"
    '')
    sshExpected);

  kparamLines = lib.concatMapStrings
    (p: ''
      probe "kparam_${lib.replaceStrings [ "=" ] [ "_" ] p}" grep -qF ${lib.escapeShellArg p} /proc/cmdline
    '')
    config.boot.kernelParams;

  nftTableList = lib.concatStringsSep "|" cfg.nftAllowedTables;
  dportArgs = lib.concatStringsSep " " (map builtins.toString cfg.nftExpectedInputDports);
  loopArgs = lib.concatStringsSep " " (map builtins.toString cfg.loopbackAllowPorts);
  pubArgs = lib.concatStringsSep " " (map builtins.toString cfg.publicAllowPorts);
  expectedRoutesJoined = lib.concatStringsSep "," (lib.sort (a: b: a < b) cfg.tailscale.advertisedRoutes);
  auditLines = lib.concatStringsSep " && "
    (lib.mapAttrsToList (k: v: "auditctl -s | grep -q '^${k} ${v}$'") cfg.auditctlExpected);
  tunProbeLine = lib.optionalString cfg.tailscale.enable ''
    probe tun_loaded bash -c 'lsmod | grep -q "^tun "'
  '';
in
{
  options.services.hardenVerify = {
    enable = lib.mkEnableOption "hardening verify-suite (effective-state audits pushed via vmagent)" // {
      default = true; # docker-lane baseline: every lane host audits itself unless explicitly disabled
    };

    interval = lib.mkOption {
      type = lib.types.str;
      default = "10min";
      description = "OnUnitActiveSec of the audit timer.";
    };

    sshdCheckKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "PermitRootLogin" "PasswordAuthentication" "KbdInteractiveAuthentication"
        "AuthenticationMethods" "MaxAuthTries" "MaxStartups" "LoginGraceTime"
        "X11Forwarding"
      ];
      description = "Keys of services.openssh.settings to pin against sshd -T (effective config).";
    };

    nftAllowedTables = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "inet filter"            # the hardening ruleset (hardening.nix)
        "ip nat" "ip filter" "ip mangle" "ip raw"
        "ip6 nat" "ip6 filter" "ip6 mangle"
        "inet tailscale"         # TS_DEBUG_FIREWALL_MODE=nftables (PR 12113)
      ];
      description = "Exact nft table set. Any table outside this list is red (rogue firewall state).";
    };

    nftExpectedInputDports = lib.mkOption {
      type = lib.types.listOf lib.types.port;
      default = config.security.hardening.inputDports;
      description = "The ONLY tcp dports accepted in inet filter input, taken from the hardening module declaration. An empty input chain is ALSO red (polarity law).";
    };

    publicAllowPorts = lib.mkOption {
      type = lib.types.listOf lib.types.port;
      default = [ 22 5355 ]; # sshd; systemd-resolved LLMNR
      description = "TCP ports allowed to listen on non-loopback addresses.";
    };

    loopbackAllowPorts = lib.mkOption {
      type = lib.types.listOf lib.types.port;
      default = [ 8429 9100 9500 9633 9120 8080 53 5355 ]; # exporters, tailscale healthz, systemd-resolved stub
      description = "TCP ports allowed to listen on loopback only.";
    };

    tailscale = lib.mkOption {
      type = lib.types.submodule {
        options = {
          enable = lib.mkEnableOption "tailscale router-contract checks";
          container = lib.mkOption { type = lib.types.str; default = "tailscale"; };
          advertisedRoutes = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = ''
              The ONE declared advertisement set, compared against
              'tailscale debug prefs' AdvertiseRoutes. Empty = endpoint
              posture (the #12055 coexistence rule: hosts advertise
              nothing while bifrost owns the LAN prefixes; filling this
              on an endpoint makes double-announcement machine-red).
            '';
          };
        };
      };
      default = { };
    };

    auditctlExpected = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { enabled = "1"; failure = "1"; }; # NixOS auditd defaults; keep in sync if the baseline changes
      description = "auditctl -s fields pinned exactly (enabled, failure).";
    };

    hostLabel = lib.mkOption {
      type = lib.types.str;
      default = config.networking.hostName; # vmagent adds external_labels to scrapes only, never to /api/v1/import payloads — the line must carry its own host
      description = "host label stamped on every emitted series.";
    };

    pushUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:8429/api/v1/import/prometheus";
      description = "Prometheus import endpoint of the local vmagent (loopback).";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.harden-verify = {
      description = "Hardening verify-suite: effective-state audit of the docker-lane baseline";
      path = [ pkgs.bash pkgs.procps pkgs.iproute2 pkgs.audit pkgs.docker pkgs.gnugrep pkgs.coreutils
        pkgs.openssh pkgs.utillinux pkgs.jq pkgs.curl pkgs.kmod pkgs.nftables pkgs.getent ];
      serviceConfig = {
        Type = "oneshot";
        StateDirectory = "harden-verify";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
      script = ''
        # StateDirectory survives ProtectSystem=strict; /run was the mktemp
        # casualty at activation (switch-to-configuration exit 4, gen60).
        OUT=/var/lib/harden-verify/harden.prom
        : > "$OUT"
        probe() {
          name="$1"; shift
          rc=0
          # 60s: journalctl --verify on a full journal is the slowest legitimate probe.
          timeout 60 "$@" >/dev/null 2>&1 || rc=$?
          ok=0; [ "$rc" -eq 0 ] && ok=1
          [ "$rc" -ne 0 ] && echo "harden-verify RED $name rc=$rc cmd: $*" >&2
          printf 'harden_check_ok{host="${cfg.hostLabel}",check="%s"} %s\n' "$name" "$ok" >> "$OUT"
        }
        probe_sysctl() {
          # Normalize whitespace; compare the declared value as LEADING TOKENS
          # of the live readback — the kernel expands scalar writes (e.g.
          # kernel.printk=4) into tuple form ("4 4 1 7") on read.
          local want live i
          want=$(printf "%s" "$3" | tr -s "[:space:]" " "); want="''${want# }"; want="''${want% }"
          # NixOS maps boot.kernel.sysctl "zfs.*" keys to ZFS module parameters
          # under /sys/module/zfs/parameters — sysctl(8) cannot read them.
          case "$2" in
            zfs.*) live=$(cat "/sys/module/zfs/parameters/''${2#zfs.}" 2>/dev/null | tr -s "[:space:]" " ") ;;
            *) live=$(sysctl -n "$2" 2>/dev/null | tr -s "[:space:]" " ") ;;
          esac
          live="''${live# }"; live="''${live% }"
          local -a w l
          read -r -a w <<< "$want"; read -r -a l <<< "$live"
          [ "''${#l[@]}" -ge "''${#w[@]}" ] || { probe "$1" false; return; }
          for ((i=0; i<"''${#w[@]}"; i++)); do
            [ "''${w[i]}" = "''${l[i]}" ] || { probe "$1" false; return; }
          done
          probe "$1" true
        }

        # ---- sysctl: every declared value, read live ----------------------
        ${sysctlLines}
        # ---- kernel boot params --------------------------------------------
        ${kparamLines}
        # ---- sshd effective config (the daemon's own answer) ---------------
        ${sshLines}

        # ---- nftables live shape --------------------------------------------
        # baseline-exists first (polarity law), then no-unknown-tables.
        probe nft_baseline bash -c 'nft list chain inet filter input 2>/dev/null | grep -q "policy drop"'
        probe nft_no_unknown_tables bash -c '! nft list ruleset 2>/dev/null | grep "^table " | sed -e "s/^table //" -e "s/ *{.*//" | grep -qvE "^(${nftTableList})$"'
        # the accepted-dport set must equal the declared set exactly:
        # unexpected ports present -> red; declared ports missing -> red too.
        # Both forms parse: single `tcp dport N` and set `tcp dport { A, B }`.
        probe nft_input_dports bash -c '
          actual=$(nft list chain inet filter input 2>/dev/null | grep -E "accept" | grep -E "tcp dport" | sed -E -e "s/.*tcp dport //" -e "s/(ct state|accept).*//" | tr -d "{}" | tr "," "\n" | grep -oE "[0-9]+" | sort -u)
          expected=$(printf "%s\n" ${dportArgs} | sort -u)
          [ -n "$actual" ] && [ "$actual" = "$expected" ]'

        # ---- docker posture ---------------------------------------------------
        probe docker_data_root test "$(docker info -f "{{.DockerRootDir}}")" = ${lib.escapeShellArg (config.virtualisation.docker.daemon.settings."data-root" or "/var/lib/docker")}
        probe docker_no_tcp_listen bash -c '! ss -tln | grep -qE ":237[56][[:space:]]"'
        probe docker_group_members test "$(getent group docker | cut -d: -f4 | tr "," "\n" | grep -v "^$" | sort -u | paste -sd, -)" = "${lib.concatStringsSep "," (config.users.groups.docker.members or [])}"
        probe docker_socket_only test -S /var/run/docker.sock
        # Docker's iptables-nft shim must exist: an nftables service restart
        # deletes recorded tables including ip nat, which strands every
        # published port while ports_allow still reads green (PR #12696
        # incident class). Absent shim tables = the DNAT path is gone.
        probe docker_nft_tables bash -c 'nft list tables | grep -q "^table ip nat$"'

        # ---- listener allowlist (fail closed) ---------------------------------
        # baseline-exists: sshd must be listening, or the audit saw a dead
        # network stack and green would be a lie.
        probe ports_allow bash -c '
          ss -tln | grep -q ":22[[:space:]]" || exit 1
          while read -r addr; do
            port="''${addr##*:}"
            host="''${addr%:*}"
            iface=""
            case "$host" in *%*) iface="''${host##*%}";; esac
            case "$iface" in tailscale0) continue;; esac
            case "$host" in
              127.*|::1|localhost)
                case " ${loopArgs} " in *" $port "*) ;; *) exit 1;; esac ;;
              0.0.0.0|\[::\]|::)
                case " ${pubArgs} " in *" $port "*) ;; *) exit 1;; esac ;;
              *)
                # bound to a specific interface address (tailscale CGNAT etc.):
                # only allowed if the port is declared and on its own net.
                case "$host" in 100.*|fd7a:*|fd*) continue;; esac
                case " ${loopArgs} ${pubArgs} " in *" $port "*) ;; *) exit 1;; esac ;;
            esac
          done < <(ss -tlnH | awk "{print \$4}")'

        # ---- audit / integrity / memory guards ---------------------------------
        probe auditctl bash -c '${auditLines}'
        # Seal live-proven: fail only on corruption in files journald has NOT
        # itself quarantined. `.journal~` archives are journald's own
        # delete-pending rejects (expected fallout of boot-time root wipes);
        # treating them as failures would pin the check red and mask real
        # tamper evidence in the active stream.
        probe journald_seal bash -c 'out=$(journalctl --verify 2>&1 | grep -iE "FAIL|corrupt" | grep -v "\.journal~:"); [ -z "$out" ]'
        probe earlyoom_active systemctl is-active --quiet earlyoom
        ${tunProbeLine}

        # ---- tailscale router contract ------------------------------------------
        ${lib.optionalString cfg.tailscale.enable ''
        probe ts_advertised_routes bash -c '
          got=$(docker exec ${lib.escapeShellArg cfg.tailscale.container} tailscale debug prefs 2>/dev/null | jq -r "(.AdvertiseRoutes // []) | sort | unique | join(\",\")") || exit 1
          [ -n "$got" ] || [ "${expectedRoutesJoined}" = "" ] || exit 1
          [ "$got" = "${expectedRoutesJoined}" ]'
        ''}

        printf 'harden_last_run_unix{host="${cfg.hostLabel}"} %s\n' "$(date +%s)" >> "$OUT"
        curl -fsS --max-time 10 -X POST --data-binary @"$OUT" ${lib.escapeShellArg cfg.pushUrl}
      '';
    };

    systemd.timers.harden-verify = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        # 300s, not 90s: the suite audits published container ports
        # (ports_allow), and at 90s the docker stacks had not finished
        # binding — the boot run passed while a red violation existed
        # (bifrost, 2026-12-19). Late enough for restart=unless-stopped
        # containers to converge, early enough to alert before the
        # first OnUnitActiveSec pass.
        OnBootSec = "300s";
        OnUnitActiveSec = cfg.interval;
        RandomizedDelaySec = "60s";
      };
    };
  };
}
