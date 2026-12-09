# Zellij in the browser on Fermi

The browser uses your normal Zellij account and sessions. To connect, a
person needs access to Fermi through Tailscale, a login on the local
allowlist, and a Zellij token. A write token grants a shell as your user.
Issue write tokens only to people you trust with your files and credentials.
A read-only token can observe sessions you have made available.
Browser access starts on demand and needs to be started again after a reboot.

## Enroll Fermi and authorize your login

After activating the Fermi configuration, enroll the machine.

```sh
sudo tailscale up --accept-dns=false --accept-routes=false --ssh=false --netfilter-mode=off
tailscale status --json
sudoedit /var/lib/zellij-web/allowed-logins.conf
```

Enable HTTPS certificates in your tailnet and sign in to Tailscale on
your phone or other machine. In the status output, find the `LoginName`
under `User` for `Self.UserID`. Copy that login to the allowlist. Use one
entry per person, as shown here.

```nginx
"you@example.com" 1;
```

The file starts empty. Add your own login first. For collaborators on
another tailnet, share Fermi with their Tailscale account and restrict
their access to Fermi on TCP 443 in the tailnet policy. Add their login
to the file and restart the gate when you want to grant access.
[Tailscale device sharing](https://tailscale.com/docs/features/sharing)

## Start browser access

Run these commands from your normal account on Fermi.

```sh
systemctl --user start zellij-web.service
zellij web --create-token
sudo systemctl start zellij-web-gate.service
sudo tailscale serve --https=443 unix:/run/zellij-web/https.sock
```

Keep Serve running in the foreground while using the browser. Open its
HTTPS URL on your phone or computer, then enter your token. Use the
Zellij Share menu to enable sharing on a session you already have open.
To join the same session, open the same URL with its name appended,
such as `/pairing`. Create a separate token for each collaborator and
use `zellij web --create-read-only-token` when they only need to watch.
Keep track of the token name Zellij prints so you can revoke it later.

## Revoke access or stop the browser server

Remove the person's entry from the allowlist, revoke their token, and
restart the gate to disconnect existing browser connections.

```sh
zellij web --revoke-token TOKEN_NAME
sudo systemctl restart zellij-web-gate.service
```

To end remote access, stop Serve with Ctrl+C and stop the gate.

```sh
sudo systemctl stop zellij-web-gate.service
```

You can also run `systemctl --user stop zellij-web.service` to stop the
loopback server. This also ends Zellij sessions started by that service.
