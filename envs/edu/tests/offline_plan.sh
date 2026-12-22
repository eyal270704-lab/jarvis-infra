#!/usr/bin/env bash
# Plans envs/edu with no credentials and runs the policies on the result, twice:
# the first apply (no image yet) and the full stack with every option on.
#
# It works because the stack has no data sources and the state is empty: with
# nothing to read, the providers never call their APIs. It proves that the code
# plans and obeys policy/, not that Google will accept every value.
#
# Usage: envs/edu/tests/offline_plan.sh   (needs terraform and conftest)
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$root/envs/edu"

# Local state instead of the S3 backend, for this run only. *_override.tf is git-ignored.
work="$(mktemp -d)"
cleanup() {
  rm -f offline_override.tf
  rm -r "$work"
}
trap cleanup EXIT
cat > offline_override.tf <<TF
terraform {
  backend "local" {
    path = "$work/empty.tfstate"
  }
}
TF

# Not credentials: the providers want something to be set, and nothing is sent.
export GOOGLE_OAUTH_ACCESS_TOKEN="none"
export TF_DATA_DIR="$work/data"

terraform init -input=false -lockfile=readonly > /dev/null

check() {
  local name="$1"
  shift
  echo "== $name"
  terraform plan -no-color -input=false -lock=false -var-file=terraform.tfvars.example -out="$work/tfplan" "$@" > "$work/plan.txt" ||
    { cat "$work/plan.txt"; return 1; }
  grep '^Plan:' "$work/plan.txt"
  terraform show -json "$work/tfplan" > "$work/plan.json"
  conftest test --policy "$root/policy" "$work/plan.json"
}

digest="$(printf '0%.0s' {1..64})"
check "first apply"
check "everything on" \
  -var "image=me-west1-docker.pkg.dev/your-edu-project/edu/edu-agent@sha256:$digest" \
  -var 'custom_domain={hostname="class.example.com",cloudflare_account_id="00000000000000000000000000000000",cloudflare_zone_id="00000000000000000000000000000000"}'
