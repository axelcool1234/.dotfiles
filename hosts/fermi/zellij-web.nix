{
  baseVars,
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
  zellij = lib.getExe selfPkgs.zellij;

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

  preferences.impermanence.persist.systemDirectories = [
    "/var/lib/tailscale"
    policy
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
}
