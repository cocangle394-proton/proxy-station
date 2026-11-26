# proxy-station

One command turns any Linux box into a **SOCKS5 proxy** and prints its address.

```bash
git clone https://github.com/cocangle394-proton/proxy-station.git
cd proxy-station
bash run.sh
```

It prints one line at the end:

```
PROXY=socks5://100.85.218.86:1080
```

Use that address wherever a SOCKS5 proxy is accepted (a browser, `curl
--socks5-hostname`, an app's per-account proxy setting, ...). The address is
also saved to `proxy.txt` in this directory. Re-running the script is safe:
it reuses a proxy that is already running.

## How it exposes the proxy

`run.sh` picks the best exposure it can, in this order:

1. **Tailscale (tailnet)** — if Tailscale is installed and logged in, the
   proxy is served on the tailnet (`tailscale serve`). The printed address
   is the node's Tailscale IP, reachable only from devices on the same
   tailnet. No username/password is needed, because the tailnet is private.
   If Tailscale is installed but not logged in and `TAILSCALE_AUTHKEY` is
   set, the script joins the tailnet with that key first.
2. **Public IP** — if the machine has a public IP, the proxy is reachable
   on it, with a randomly generated username/password printed in the URL
   (`socks5://user:pass@IP:1080`). Open the port in the machine's firewall.
3. **Localhost only** — if nothing can expose it, the proxy still runs and
   the local address is printed.

## Platforms

| Platform | Notes |
| --- | --- |
| GitHub Codespace | Works out of the box. Tailscale is usually already up; the proxy comes up on the tailnet. |
| Google Colab | Run `bash run.sh` in a cell or the terminal. Set `TAILSCALE_AUTHKEY` first (a Colab secret, or `export TAILSCALE_AUTHKEY=...`) so the proxy is exposed on the tailnet. The proxy dies with the Colab session (12 h max). |
| Google Cloud Shell | Same as Colab, but sessions end after 40 minutes idle, so it is a poor proxy host. |
| VPS / any Linux | Works. With a public IP it prints a password-protected public proxy. |

Options: `bash run.sh --port 1080` (default 1080), `--auth` to force a
username/password, `--auth-user USER --auth-pass PASS` to choose them.

## Using the proxy

```bash
# Check your exit IP through the proxy:
curl --socks5-hostname 100.85.218.86:1080 https://api.ipify.org

# With auth:
curl --socks5-hostname 1.2.3.4:1080 --proxy-user user:pass https://api.ipify.org
```

## Stopping it

```bash
pkill microsocks
tailscale serve --bg --tcp 1080 off   # only if it was exposed via Tailscale
```

## Security

A tailnet proxy is private by design. A public-IP proxy is protected by a
random password, but it is still a proxy on the open internet: do not share
its URL, and stop it when you no longer need it.
