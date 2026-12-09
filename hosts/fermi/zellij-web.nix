{
  baseVars,
  config,
  lib,
  pkgs,
  selfPkgs,
  ...
}:
let
  name = "zellij-web";
  runtime = "/run/${name}";
  policy = "/var/lib/${name}";
  nginx = lib.getExe pkgs.nginx;
  tailscalePackage = config.services.tailscale.package;
  tailscale = lib.getExe' tailscalePackage "tailscale";
  zellij = lib.getExe selfPkgs.zellij;

  webAccess = pkgs.writeShellApplication {
    name = "zellij-web";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
      pkgs.systemd
      tailscalePackage
    ];
    text = ''
      usage() {
        cat <<'EOF'
      Usage: zellij-web [start | stop | status]
             zellij-web token create [LABEL] [--read-only]
             zellij-web token list
             zellij-web token revoke LABEL
             zellij-web token revoke-all
      EOF
      }

      case "''${1:-start}" in
        start)
          # Fermi leaves the system resolver alone. Read the tailnet name from
          # Tailscale and use its IP explicitly for the local HTTPS check.
          if ! host=$(tailscale status --json | jq -er '
            select(.BackendState == "Running") | .Self.DNSName | rtrimstr(".") | select(length > 0)
          '); then
            echo "Connect Fermi to Tailscale before starting Zellij web access." >&2
            exit 1
          fi
          ip=$(tailscale ip -4)
          systemctl --user start zellij-web.service
          /run/wrappers/bin/sudo systemctl start zellij-web-serve.service

          url="https://$host"
          # Wait for Serve to register the endpoint and, on first use, get its
          # certificate. Check the full path through the allowlist and backend.
          if ! curl --noproxy '*' --silent --show-error --fail --output /dev/null \
            --retry 6 --retry-delay 1 --retry-all-errors --retry-max-time 45 \
            --connect-timeout 8 --max-time 8 --resolve "$host:443:$ip" "$url/info/version"; then
            echo "The URL is not ready. Check zellij-web status and Fermi's allowlist." >&2
            exit 1
          fi
          printf 'Open %s/ on a device connected to your tailnet.\n' "$url"
          ;;
        stop)
          # Close remote access without terminating browser-created sessions.
          /run/wrappers/bin/sudo systemctl stop zellij-web-serve.service
          ;;
        status)
          systemctl --user status zellij-web.service --no-pager || true
          systemctl status zellij-web-serve.service zellij-web-gate.service --no-pager || true
          ;;
        token)
          # Run as the caller so Zellij uses the same database as their sessions.
          case "''${2:-}:$#" in
            create:2) exec ${zellij} web --create-token ;;
            create:3)
              if [[ "$3" == --read-only ]]; then
                exec ${zellij} web --create-read-only-token
              elif [[ -n "$3" && "$3" != -* ]]; then
                exec ${zellij} web --create-token --token-name "$3"
              fi
              ;;
            create:4)
              if [[ -n "$3" && "$3" != -* && "$4" == --read-only ]]; then
                exec ${zellij} web --create-read-only-token --token-name "$3"
              fi
              ;;
            list:2) exec ${zellij} web --list-tokens ;;
            revoke:3)
              if [[ -n "$3" ]]; then
                exec ${zellij} web --revoke-token="$3"
              fi
              ;;
            revoke-all:2) exec ${zellij} web --revoke-all-tokens ;;
          esac
          usage >&2
          exit 2
          ;;
        -h|--help|help)
          usage
          ;;
        *)
          usage >&2
          exit 2
          ;;
      esac
    '';
  };

  gateConfig = pkgs.writeText "zellij-web-gate.conf" ''
    daemon off;
    pid ${runtime}/nginx.pid;
    error_log stderr warn;
    events { worker_connections 128; }

    http {
      access_log off;
      client_body_temp_path ${runtime}/client;
      proxy_temp_path ${runtime}/proxy;
      fastcgi_temp_path ${runtime}/fastcgi;
      scgi_temp_path ${runtime}/scgi;
      uwsgi_temp_path ${runtime}/uwsgi;

      # Tailscale Serve strips caller-supplied identity headers. The gateway
      # socket is private to the daemon user and root, so there is no network
      # path that can bypass Serve and supply a forged identity.
      map $http_tailscale_user_login $zellij_allowed {
        "" 0;
        default 0;
        include ${policy}/allowed-logins.conf;
      }

      map $http_upgrade $connection_upgrade {
        default upgrade;
        "" close;
      }

      server {
        listen unix:${runtime}/https.sock;
        location / {
          if ($zellij_allowed = 0) { return 403; }

          proxy_pass http://127.0.0.1:8082;
          proxy_http_version 1.1;
          proxy_set_header Host $http_host;
          proxy_set_header X-Forwarded-Proto https;
          proxy_set_header Upgrade $http_upgrade;
          proxy_set_header Connection $connection_upgrade;
          proxy_cookie_flags session_token secure httponly samesite=strict;
          proxy_read_timeout 3600s;
        }
      }
    }
  '';
in
{
  services.tailscale = {
    enable = true;
    # Serve handles HTTPS inside tailscaled, before packets enter the host firewall.
    openFirewall = false;
    disableTaildrop = true;
  };

  environment.systemPackages = [ webAccess ];

  preferences.impermanence.persist.systemDirectories = [
    "/var/lib/tailscale"
    policy
  ];
  # SQLite stores both login tokens and browser login cookies here. Persist the
  # directory so SQLite can replace files and write journals alongside the DB.
  preferences.impermanence.persist.homeDirectories = [
    { directory = ".local/share/zellij"; mode = "0700"; }
  ];

  # Start with an empty allowlist. Only the administrator can edit it.
  systemd.tmpfiles.rules = [
    "d ${policy} 0755 root root -"
    "f ${policy}/allowed-logins.conf 0644 root root -"
  ];

  # Start on demand under the desktop user so the browser uses the same
  # session sockets and token database as the regular Zellij client.
  systemd.user.services.zellij-web = {
    description = "Zellij browser server on loopback";
    unitConfig.ConditionUser = baseVars.username;
    # New browser sessions need the same commands as local Nushell panes.
    environment.PATH = lib.mkForce "/run/wrappers/bin:/run/current-system/sw/bin";
    serviceConfig = {
      ExecStart = "${zellij} web --start --ip 127.0.0.1 --port 8082";
      Type = "exec";
      UMask = "0077";
    };
  };

  systemd.services.zellij-web-gate = {
    description = "Tailscale identity check for the Zellij browser server";
    partOf = [ "zellij-web-serve.service" ];
    serviceConfig = {
      ExecStart = "${nginx} -e stderr -p ${runtime}/ -c ${gateConfig}";
      Type = "exec";
      RuntimeDirectory = name;
      RuntimeDirectoryMode = "0700";
      UMask = "0077";
      DynamicUser = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      PrivateTmp = true;
      NoNewPrivileges = true;
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
    };
  };

  # Run foreground Serve under systemd so the terminal used to start it can
  # close. When this unit stops, Tailscale removes its foreground Serve route.
  systemd.services.zellij-web-serve = {
    description = "Private Tailscale HTTPS for Zellij";
    requires = [ "zellij-web-gate.service" ];
    bindsTo = [ "tailscaled.service" ];
    after = [ "tailscaled.service" "zellij-web-gate.service" ];
    serviceConfig = {
      ExecStart = "${tailscale} serve --https=443 unix:${runtime}/https.sock";
      Type = "exec";
    };
  };
}
