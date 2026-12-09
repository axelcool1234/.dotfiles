# Zellij in the browser on Fermi

The browser uses your regular Zellij sessions on Fermi. Access requires a
Tailscale connection, an allowlisted Tailscale login, and a Zellij token.

## Everyday use

Run `zellij-web` or `zellij-web start` as your normal user on Fermi. It starts
the services, may prompt for sudo, and prints the HTTPS URL after it verifies
that Zellij responds. You can close the terminal after startup. Open the URL
on a device connected to Tailscale and sign in with your token.

| Command | What it does |
| --- | --- |
| `zellij-web start` | Start private browser access and print the URL. |
| `zellij-web status` | Show the status of Zellij, the allowlist gateway, and Tailscale Serve. |
| `zellij-web stop` | End remote access and keep Zellij sessions running. |
| `zellij-web token create phone` | Create a write token labeled `phone`. |
| `zellij-web token create pairing-guest --read-only` | Create a read-only token for a guest. |
| `zellij-web token list` | Show labels, creation dates, and read-only status. |
| `zellij-web token revoke pairing-guest` | Revoke one token and its saved browser logins. |
| `zellij-web token revoke-all` | Revoke every token and clear all saved browser logins. |

## One-time setup

From the dotfiles directory on Fermi, activate the configuration and enroll
the machine. Open the sign-in link that `tailscale up` prints.

```sh
nh os switch .
sudo tailscale up --accept-dns=false --accept-routes=false --ssh=false --netfilter-mode=off
```

Enable MagicDNS and HTTPS certificates in the Tailscale admin console. Install
Tailscale on your phone or computer and sign in to the same tailnet.
[Tailscale HTTPS setup](https://tailscale.com/docs/how-to/set-up-https-certificates)

Use Nushell to look up the login Tailscale reports for Fermi. This value
depends on your sign-in provider.

```nu
let status = ^tailscale status --json | from json
$status.User | get ($status.Self.UserID | into string) | get LoginName
```

Run `sudoedit /var/lib/zellij-web/allowed-logins.conf` and add your exact login.
The file starts empty. Use one quoted entry per person, with `1;` after the
login. A GitHub login can look like this.

```nginx
"your-github-name@github" 1;
```

Create a personal token once and save its secret. If you still have an older
foreground `tailscale serve` command running, stop it with Ctrl+C before using
the script.

```sh
zellij-web token create phone
zellij-web start
```

Paste the generated secret after the colon into the browser. The label `phone`
is what you use to find or revoke the token later. Zellij shows the secret only
when you create it.

## Share a session or remove access

In an existing Zellij session, press `Ctrl+o`, then `s`, to open the Share menu
and enable browser sharing. Append the session name to the URL to join it
directly, for example `/pairing`.

For each collaborator, add their Tailscale login to the allowlist and issue a
separate labeled token. A write token grants a shell as your Fermi user, so
give it only to someone you trust with that account. Use `--read-only` for
someone who only needs to watch. For a collaborator on another tailnet, share
Fermi with their Tailscale account and restrict their access to TCP 443 in the
tailnet policy. [Tailscale device sharing](https://tailscale.com/docs/features/sharing)

When they're done, run `zellij-web token revoke pairing-guest`, using their
label. For a permanent removal, also delete their login from the allowlist.
To reload allowlist changes or disconnect browser connections that are still
open, run `sudo systemctl try-restart zellij-web-serve.service`. This interrupts
everyone's browser connection while the gateway restarts.

## Reboots and expiry

Zellij login tokens last until revoked. **Remember me** keeps the browser
signed in for up to four weeks. Without it, the browser credential expires
after five minutes. You can sign in again with the same token.

After a reboot, Tailscale reconnects and the allowlist and tokens are still
available. Log into Fermi and run `zellij-web start` again. Running shell
processes end when Fermi reboots. Tailscale device enrollment has its own
key expiry, which you can check in the Tailscale Machines page.
