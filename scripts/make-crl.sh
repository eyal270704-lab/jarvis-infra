#!/usr/bin/env bash
# OFFLINE. Make the certificate revocation list (CRL) for the offline CA (docs/adr/0008, M9 9.3).
# Run on the laptop only. openssl is the only dependency. Nothing here touches the network,
# Terraform or the repo: the CA key stays encrypted outside this repo and the vault, and
# openssl asks for its passphrase. The CRL is public (PEM). It is imported with the AWS CLI,
# not Terraform; the script prints the exact command at the end.
#
# Usage: scripts/make-crl.sh <ca-key.pem> <ca-cert.pem> <revoked-serials.txt> <out.crl.pem> [next-update-days]
#   revoked-serials.txt  one certificate serial in hex per line (openssl x509 -noout -serial),
#                        blank lines and # comments allowed. An empty file makes the first, empty CRL.
#                        Keep the whole history: every CRL lists every serial revoked so far.
#   next-update-days     1..365, default 30. AWS ignores nextUpdate (it reads the list once, on
#                        import), so this only matters to other tools; run update-crl after each new CRL.
set -euo pipefail

die() { echo "make-crl.sh: $*" >&2; exit 1; }

[ "$#" -ge 4 ] && [ "$#" -le 5 ] || die "usage: $0 <ca-key.pem> <ca-cert.pem> <revoked-serials.txt> <out.crl.pem> [next-update-days]"
ca_key=$1; ca_cert=$2; serials=$3; out=$4; days=${5:-30}
command -v openssl >/dev/null || die "openssl not found"
for f in "$ca_key" "$ca_cert" "$serials"; do [ -f "$f" ] || die "no such file: $f"; done
[[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] && [ "$days" -le 365 ] || die "next-update-days must be 1..365"
[ ! -e "$out" ] || die "$out exists: refusing to overwrite"

# The CA key must not live in a git work tree (repo or vault), and must be encrypted.
key_dir=$(cd "$(dirname "$ca_key")" && pwd)
if git -C "$key_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  die "CA key is inside a git work tree ($key_dir): move it out of the repo and the vault"
fi
grep -q "ENCRYPTED" "$ca_key" || die "CA key is not passphrase-encrypted: refusing"

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
: >"$tmp/index.txt"
echo 01 >"$tmp/crlnumber"
now=$(date -u +%y%m%d%H%M%SZ)
n=0
while IFS= read -r line || [ -n "$line" ]; do
  line=${line%%#*}; line=${line//[[:space:]]/}
  [ -n "$line" ] || continue
  [[ "$line" =~ ^[0-9A-Fa-f]+$ ]] || die "not a hex serial: $line"
  s=${line^^}; [ $(( ${#s} % 2 )) -eq 0 ] || s="0$s"
  # status, expiry (far), revocation time, serial, file, subject (the db only needs the serial)
  printf 'R\t491231235959Z\t%s\t%s\tunknown\t/CN=revoked\n' "$now" "$s" >>"$tmp/index.txt"
  n=$((n + 1))
done <"$serials"

cat >"$tmp/ca.cnf" <<EOF
[ ca ]
default_ca = jarvis
[ jarvis ]
database = $tmp/index.txt
crlnumber = $tmp/crlnumber
default_md = sha256
default_crl_days = $days
crl_extensions = crl_ext
[ crl_ext ]
authorityKeyIdentifier = keyid
EOF

# The passphrase is asked on the terminal. CA_PASSIN (an openssl -passin spec such as
# fd:3) exists for tests; never put the passphrase itself in an env var or a file.
passin=(); [ -z "${CA_PASSIN:-}" ] || passin=(-passin "$CA_PASSIN")
openssl ca -gencrl -config "$tmp/ca.cnf" -keyfile "$ca_key" -cert "$ca_cert" "${passin[@]}" -out "$tmp/out.crl" 2>/dev/null \
  || die "openssl could not sign the CRL (wrong passphrase, or the key does not match the certificate)"
mv "$tmp/out.crl" "$out"

openssl crl -in "$out" -noout -issuer -lastupdate -nextupdate
cat <<EOF
CRL with $n revoked serial(s) -> $out (public, PEM: the format Roles Anywhere requires).
Next (Eyal, tier 3; the CRL is not in Terraform). Needs the offline trust anchor ARN
(terraform output offline_trust_anchor_arn) and, on later runs, the CRL id.
  First time:
    aws rolesanywhere import-crl --name jarvis-offline-crl --crl-data fileb://$out --trust-anchor-arn <offline anchor ARN> --enabled
  Later (a new CRL replaces the old one):
    aws rolesanywhere update-crl --crl-id <id> --crl-data fileb://$out
  Find the id / check it:  aws rolesanywhere list-crls
EOF
