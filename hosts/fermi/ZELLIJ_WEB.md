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
to the file. If browser access is running, reload the allowlist with
`sudo systemctl try-restart zellij-web-serve.service`.
[Tailscale device sharing](https://tailscale.com/docs/features/sharing)

## Start browser access

From your normal account on Fermi, run `zellij-web start`. It starts the
services and prints the HTTPS URL once it can reach the login page. You can
close the terminal that started it. If you previously ran `tailscale serve`
in a terminal, stop that command with Ctrl+C before switching to this one.

Create a login token once and keep it somewhere private.

```sh
zellij-web token create
```

Open the printed URL on your phone or computer and enter the token. Zellij's
login token lasts until you revoke it. The browser login lasts up to four
weeks with **Remember me**. Without it, Zellij expires the browser credential
after five minutes. You can enter the same login token again.

After a reboot, Tailscale reconnects and the allowlist and tokens are still
available. Log into Fermi and run `zellij-web start` again. Running shell
processes end when Fermi reboots. Tailscale device enrollment has its own
key expiry, which you can check in the Tailscale Machines page.

Use the Zellij Share menu to enable sharing on a session you already have open.
To join the same session, open the same URL with its name appended,
such as `/pairing`. Create a separate token for each collaborator. For
example, `zellij-web token create pairing-guest` labels a write token
`pairing-guest`. Add `--read-only` after the label when they only need to
watch. Give them the generated secret after the colon. Keep the label so
you can revoke the token later.
Run `zellij-web token list` to see the labels, creation dates, and read-only
status. Token secrets are only shown when created.

## Revoke access or stop the browser server

Remove the person's entry from the allowlist, revoke their token, and
restart the service to disconnect existing browser connections.

```sh
zellij-web token revoke pairing-guest
sudo systemctl try-restart zellij-web-serve.service
```

Run `zellij-web token revoke-all` to revoke every token and clear its saved
browser logins. Existing browser connections can stay open until they disconnect.

Run `zellij-web status` to see the services. Run `zellij-web stop` to end
remote access while keeping your Zellij sessions running.

You can also run `systemctl --user stop zellij-web.service` to stop the
loopback server. This also ends Zellij sessions started by that service.
