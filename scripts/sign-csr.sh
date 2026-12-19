#!/usr/bin/env bash
# OFFLINE. Sign one Roles Anywhere client CSR with the offline CA (docs/adr/0008).
# Run on the laptop only. openssl is the only dependency. Nothing here touches the
# network, Terraform or the repo: the CA key stays encrypted on the laptop, outside
# this repo and outside the vault, and openssl asks for its passphrase.
#
# Usage: scripts/sign-csr.sh <ca-key.pem> <ca-cert.pem> <host.csr> <days|default> [out.crt]
#   ca-key.pem   the encrypted CA private key (outside the repo)
#   ca-cert.pem  the CA certificate (CN jarvis-rolesanywhere-ca)
#   host.csr     the request made on the host (scripts/make-csr.sh)
#   days         1..180, or "default" (180). Q-401: 180 days is the most any leaf gets.
# Output: the leaf certificate, default <host>.crt next to the CSR. Public.
set -euo pipefail

MAX_DAYS=180   # Q-401 (M9 9.3): default and ceiling
ALLOWED_CNS=(jarvis-1 jarvis-pcbridge jarvis-pc jarvis-agent jarvis-drill)

die() { echo "sign-csr.sh: $*" >&2; exit 1; }

[ "$#" -ge 4 ] && [ "$#" -le 5 ] || die "usage: $0 <ca-key.pem> <ca-cert.pem> <host.csr> <days> [out.crt]"
ca_key=$1; ca_cert=$2; csr=$3; days=$4
[ "$days" != "default" ] || days=$MAX_DAYS
command -v openssl >/dev/null || die "openssl not found"
for f in "$ca_key" "$ca_cert" "$csr"; do [ -f "$f" ] || die "no such file: $f"; done
[[ "$days" =~ ^[0-9]+$ ]] && [ "$days" -ge 1 ] && [ "$days" -le "$MAX_DAYS" ] || die "days must be 1..$MAX_DAYS (or default)"

# The CA key must not live in a git work tree (repo or vault).
key_dir=$(cd "$(dirname "$ca_key")" && pwd)
# Fail closed: only an exact "false", or git saying "not a git repository", passes.
command -v git >/dev/null || die "git not found: cannot check the work-tree guard"
if inside=$(git -C "$key_dir" rev-parse --is-inside-work-tree 2>/dev/null); then
  [ "$inside" = "false" ] || die "CA key is inside a git work tree ($key_dir): move it out of the repo and the vault"
else
  case "$(git -C "$key_dir" rev-parse --git-dir 2>&1)" in
    *"not a git repository"*) ;;
    *) die "git work-tree check failed for $key_dir: refusing" ;;
  esac
fi
grep -q "ENCRYPTED" "$ca_key" || die "CA key is not passphrase-encrypted: refusing"

# The request must be self-consistent and carry exactly one allowed CN.
openssl req -in "$csr" -noout -verify 2>/dev/null || die "CSR signature does not verify"
subject=$(openssl req -in "$csr" -noout -subject -nameopt multiline)
cn=$(printf '%s\n' "$subject" | sed -n 's/^ *commonName *= *//p')
[ "$(printf '%s\n' "$cn" | wc -l)" -eq 1 ] && [ -n "$cn" ] || die "CSR must carry exactly one CN"
ok=0; for a in "${ALLOWED_CNS[@]}"; do [ "$cn" = "$a" ] && ok=1; done
[ "$ok" -eq 1 ] || die "CN '$cn' is not in the allow-list (${ALLOWED_CNS[*]})"

# Only EC P-256 / P-384 request keys (make-csr.sh makes P-256); no RSA, no odd curves.
csr_text=$(openssl req -in "$csr" -noout -text)
printf '%s\n' "$csr_text" | grep -q "Public Key Algorithm: id-ecPublicKey" || die "CSR key is not an EC key"
printf '%s\n' "$csr_text" | grep -Eq "ASN1 OID: (prime256v1|secp384r1)" || die "CSR key curve must be P-256 or P-384"

out=${5:-${csr%.csr}.crt}
[ ! -e "$out" ] || die "$out exists: refusing to overwrite"

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# Extensions are set here, never copied from the CSR.
cat >"$tmp/ext.cnf" <<'EXT'
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = clientAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
EXT

# The passphrase is asked on the terminal. CA_PASSIN (an openssl -passin spec such as
# fd:3) exists for tests; never put the passphrase itself in an env var or a file.
passin=(); [ -z "${CA_PASSIN:-}" ] || passin=(-passin "$CA_PASSIN")
openssl x509 -req -in "$csr" -CA "$ca_cert" -CAkey "$ca_key" "${passin[@]}" -CAcreateserial \
  -CAserial "$tmp/serial" -days "$days" -sha256 -extfile "$tmp/ext.cnf" -out "$tmp/leaf.crt"
mv "$tmp/leaf.crt" "$out"

# Show what was signed.
openssl x509 -in "$out" -noout -subject -issuer -dates -serial -ext basicConstraints,keyUsage,extendedKeyUsage
echo "signed CN=$cn for $days days -> $out (public; install on the host, then give it to Terraform as a variable)"
