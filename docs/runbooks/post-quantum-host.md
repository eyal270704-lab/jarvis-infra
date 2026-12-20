# Post-quantum on the live host (M9 9.5), commands for Eyal

Tier 3: Eyal runs these on `jarvis-1`. Nothing here is applied by CI. The server is not rebuilt (`user_data` is ignored), so new cloud-init only reaches new servers.
Before anything on the host, read **Redeploys** in the vault note `Dashboard (VPS)`.

## Why only two things
- Key exchange is what "harvest now, decrypt later" targets, so that is what gets a hybrid post-quantum algorithm. Signatures (ECDSA, ed25519) stay: OpenSSH has no post-quantum signature keys yet. Review date: 2030 (NIST).
- Cloudflare Tunnel already uses X25519MLKEM768. Docker and GitHub pulls are not ours to change.
- Certificate key type is now a Terraform variable (`cert_key_type`, default `ECDSA_P256`, no plan change). Do not change it until the tls provider and Roles Anywhere accept ML-DSA; changing it replaces keys and certs, so treat it as a rotation.

## 1. sshd and ssh client key exchange (lockout risk)
Keep one SSH session open the whole time.
```
ssh -V                                  # Ubuntu 24.04: OpenSSH_9.6 (no mlkem768x25519; 9.9+ only)
ssh -Q kex | grep -E 'mlkem|sntrup'     # use only names listed here
sudo apt-get update && sudo apt-get install --only-upgrade openssh-server openssh-client
echo 'KexAlgorithms sntrup761x25519-sha512@openssh.com,curve25519-sha256' | sudo tee /etc/ssh/sshd_config.d/20-kex.conf
```
If `ssh -Q kex` lists `mlkem768x25519-sha256`, put it first: `mlkem768x25519-sha256,sntrup761x25519-sha512@openssh.com,curve25519-sha256`. A name the build does not know makes sshd fail to start, which is why the test comes next.
```
sudo sshd -t && sudo systemctl restart ssh.service
```
`restart ssh.service` is enough only because cloud-init disables `ssh.socket` on this host (check: `systemctl is-enabled ssh.socket` says `disabled`); with socket activation on, the socket would keep the old listener.
Test from a NEW connection before closing the old one (through the tunnel, as usual):
```
ssh -vv <host> true 2>&1 | grep -E 'kex: algorithm'
```
Pass: the line shows `sntrup761x25519-sha512@openssh.com` (or `mlkem768x25519-sha256`).
Undo: `sudo rm /etc/ssh/sshd_config.d/20-kex.conf && sudo sshd -t && sudo systemctl restart ssh.service`.
For outbound ssh from the server, the same line goes in `/etc/ssh/ssh_config.d/20-kex.conf`.

## 2. cloudflared update
It comes from Cloudflare's apt repo (set up by cloud-init).
```
cloudflared --version
sudo apt-get update && sudo apt-get install --only-upgrade cloudflared
cloudflared --version
sudo systemctl restart cloudflared.service && systemctl is-active cloudflared.service
```
Pass: the version is at or above the pinned release recorded in the inventory, and the service is `active`. The dashboard and SSH both ride this tunnel: if it fails, undo with `sudo apt-get install cloudflared=<old version>`; the Hetzner console is the fallback way in.

## Apply order
1. Merge the PR (plan shows no change). 2. Section 1. 3. Section 2. 4. Log the dates in the inventory.
