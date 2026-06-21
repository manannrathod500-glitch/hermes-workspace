# Deploy Hermes Workspace 24/7 on AWS EC2 (Free Tier)

Run the full stack — **Hermes Workspace + Hermes Agent** — on an AWS EC2
**free-tier** VM, reachable over HTTPS from anywhere via a **Cloudflare Tunnel**.
No domain purchase, no open security-group ports, no load balancer.

```
Internet ──HTTPS──▶ Cloudflare edge ──tunnel──▶ cloudflared ──▶ hermes-workspace:3000
                                                                       │
                                                              hermes-agent:8642
```

**What you'll need (all free):**
- An AWS account (the free tier covers a `t3.micro` for 750 h/month for 12
  months — enough to run one instance continuously).
- A Cloudflare account.
- ~20 minutes.

> **Heads-up on RAM:** the free-tier `t3.micro` has only **1 GiB**. That's tight
> for workspace + agent + cloudflared. The bootstrap script adds a **4 GiB swap
> file** so the stack survives memory spikes instead of getting OOM-killed.
> Expect it to be usable but not snappy; if you outgrow it, bump to `t3.small`
> (2 GiB) or `t3.medium` (4 GiB) — same runbook, just a bigger instance.

---

## 1. Launch the EC2 instance

1. Sign in to the [AWS Console](https://console.aws.amazon.com/) and pick a
   region near you (top-right; e.g. *Asia Pacific (Mumbai) ap-south-1*).
2. **EC2 → Instances → Launch instances**.
3. Configure:
   - **Name:** `hermes`.
   - **AMI:** *Ubuntu Server 24.04 LTS* (free-tier eligible). x86_64 (64-bit).
   - **Instance type:** **`t3.micro`** (free-tier eligible). *(If your account
     defaults to `t2.micro`, that's fine too — both are 1 GiB.)*
   - **Key pair:** create or select one and download the `.pem` (for SSH).
   - **Network settings → Edit:**
     - **Allow SSH (port 22)** — restrict the source to **My IP** (you only need
       SSH for setup; the app itself needs no inbound rule thanks to the tunnel).
     - Leave HTTP/HTTPS **unchecked** — the Cloudflare Tunnel dials outbound, so
       no inbound web ports are required.
   - **Storage:** the default 8 GiB is enough to start; bump to **20–30 GiB**
     (still free-tier, up to 30 GiB) for image + volume headroom.
4. **Launch instance.** Note its **Public IPv4 address** (for SSH).

> **Tip:** allocate an **Elastic IP** and associate it with the instance if you
> want the public IP to survive stop/start — not required, since the tunnel
> doesn't depend on the IP, but it makes SSH predictable.

---

## 2. SSH in and prep the host

```bash
chmod 400 your-key.pem
ssh -i your-key.pem ubuntu@<public-ip>

git clone https://github.com/manannrathod500-glitch/hermes-workspace.git
cd hermes-workspace
git checkout deploy/aws-24-7      # the branch with the deploy files
chmod +x scripts/aws-bootstrap.sh
./scripts/aws-bootstrap.sh
newgrp docker         # so docker works without sudo (or just log out/in)
```

`aws-bootstrap.sh` installs Docker + the Compose plugin, enables it on boot, and
creates a **4 GiB swap file** (essential on the 1 GiB t3.micro). It opens **no**
inbound ports — the tunnel only needs outbound 443.

---

## 3. Configure secrets

```bash
cp .env.prod.example .env
nano .env
```

Fill in:

| Variable | What | How to generate |
| --- | --- | --- |
| one provider key | e.g. `OPENROUTER_API_KEY` | from the provider dashboard ([OpenRouter has a free tier](https://openrouter.ai/keys)) |
| `HERMES_PASSWORD` | web-UI login password | `openssl rand -base64 24` |
| `API_SERVER_KEY` | workspace ⇄ agent secret | `openssl rand -hex 32` |
| `CF_TUNNEL_TOKEN` | Cloudflare tunnel token | from step 5 below |

Leave `COOKIE_SECURE=1` and `TRUST_PROXY=1` as-is — correct for the HTTPS tunnel.

---

## 4. (Optional) point the Hermes Agent at your model

The agent picks its provider from its config. On first run it uses defaults; to
change provider/model later:

```bash
docker compose -f docker-compose.yml -f docker-compose.prod.yml exec hermes-agent hermes setup
```

This persists to the `hermes-agent-data` volume, so it survives restarts.

---

## 5. Create the Cloudflare Tunnel

1. Go to <https://one.dash.cloudflare.com/> → **Networks → Tunnels → Create a
   tunnel** → **Cloudflared**. Name it e.g. `hermes`.
2. On the install screen, **copy the token** — the long string after `--token`
   in the shown command. Paste it as `CF_TUNNEL_TOKEN` in your `.env`.
   (You don't run that command manually; our `cloudflared` container uses the
   token.)
3. Click **Next** to the **Public Hostname** step and add a route:
   - **Subdomain / domain:** pick a hostname.
     - Have a domain on Cloudflare? Use e.g. `hermes.yourdomain.com`.
     - No domain? Add a free one to Cloudflare first, or use a
       [Cloudflare-provided] domain you control.
   - **Service:** **Type** `HTTP`, **URL** `hermes-workspace:3000`
     *(the Docker service name — cloudflared reaches it over the compose network).*
4. Save.

---

## 6. Launch the stack

```bash
docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d
docker compose -f docker-compose.yml -f docker-compose.prod.yml ps
docker compose -f docker-compose.yml -f docker-compose.prod.yml logs -f
```

The free-tier t3.micro is **x86_64**, so the prebuilt images
(`ghcr.io/outsourc-e/hermes-workspace`, `nousresearch/hermes-agent`) pull and run
directly — no source build needed.

Wait for `hermes-agent` to become **healthy**, the workspace to log
`running at http://0.0.0.0:3000`, and `cloudflared` to log
`Registered tunnel connection`. Then open your tunnel hostname in a browser and
log in with `HERMES_PASSWORD`.

> **If the first start is slow or a container exits:** on 1 GiB RAM the initial
> image pull + boot can briefly exhaust memory. Confirm swap is active
> (`swapon --show` should list `/swapfile`), then re-run the `up -d`. If the
> agent keeps dying under load, that's the signal to move to `t3.small`.

---

## Alternative: free Quick Tunnel (no domain, no token)

Want to skip steps 5's Cloudflare dashboard setup entirely? Use a **Cloudflare
Quick Tunnel** — it hands you a random `*.trycloudflare.com` URL with zero config.
Good for a quick demo; **not** for anything permanent (the URL changes on every
restart and there's no auth in front of it beyond `HERMES_PASSWORD`).

Add the `docker-compose.quick.yml` override on top of the prod stack:

```bash
docker compose -f docker-compose.yml -f docker-compose.prod.yml -f docker-compose.quick.yml up -d
docker compose -f docker-compose.yml -f docker-compose.prod.yml -f docker-compose.quick.yml logs -f cloudflared
```

You can leave `CF_TUNNEL_TOKEN` blank in `.env` for this path. Grab your public
URL from the cloudflared logs — look for the line:

```
https://<random-words>.trycloudflare.com
```

The override also binds the agent **dashboard** on the private Docker network
(`HERMES_DASHBOARD_HOST=0.0.0.0` + `HERMES_DASHBOARD_INSECURE=1`) so the
workspace can reach the sessions/skills/config/jobs APIs. Port `9119` is never
published to the host or routed by the tunnel — only the workspace container can
reach it over the compose network.

To switch to the stable named-tunnel path later, do steps 5–6 and drop the
`-f docker-compose.quick.yml` flag.

---

## 7. Operate it

```bash
# define an alias to save typing the -f flags
alias hcw='docker compose -f docker-compose.yml -f docker-compose.prod.yml'

hcw ps                 # status
hcw logs -f            # tail logs
hcw restart            # restart everything
hcw pull && hcw up -d  # update to latest images
hcw down               # stop (volumes/data preserved)
```

- **Auto-start on reboot:** `restart: unless-stopped` is set on every service,
  so the stack comes back after a VM reboot automatically.
- **Data persistence:** agent config, sessions, memory, and workspace files live
  in named Docker volumes (`hermes-agent-data`, `hermes-workspace-files`) and
  survive `down` / recreation. Only `hcw down -v` deletes them.
- **Update the app code:** `git pull` then `hcw pull && hcw up -d`.

---

## Cost & free-tier notes

- **`t3.micro` 750 h/month** covers one always-on instance for the first 12
  months. After that (or if you run multiple instances) it bills hourly —
  roughly **$7–9/month** for a t3.micro in most regions.
- **EBS storage:** up to 30 GiB is free-tier; beyond that bills per GiB-month.
- **Data transfer:** the tunnel's outbound traffic counts toward EC2 egress;
  100 GB/month is free, which is far more than this UI will use.
- Set a **Billing → Budgets** alert (e.g. $1) so a surprise charge pings you.

---

## Security notes

- The instance exposes **no inbound web ports** — the tunnel dials out, so the
  attack surface is just Cloudflare-fronted HTTPS gated by `HERMES_PASSWORD`.
  Lock the SSH (22) rule to **My IP** and you're done.
- Keep `HERMES_PASSWORD` and `API_SERVER_KEY` strong and out of git (`.env` is
  git-ignored).
- For an extra layer, add a **Cloudflare Access** policy (email OTP / SSO) in
  front of the tunnel hostname — free, and means a login wall before the app.
