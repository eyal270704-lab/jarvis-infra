# Writes a value Terraform generates (tunnel token, client certificate) into an
# SSM parameter that bootstrap created, without an aws_ssm_parameter resource.
#
# Why not aws_ssm_parameter: the provider refreshes it with GetParameter
# WithDecryption on every plan, and the PR plan role (ci-plan) is denied
# ssm:GetParameter* and kms:Decrypt on purpose, because plan logs are public.
# A write-only put at apply time needs no read at plan time.
#
# The value is passed through the environment of the local-exec (Terraform
# masks the output of a provisioner whose config holds a sensitive value) and
# the parameter is rewritten only when the value's hash changes.

resource "terraform_data" "this" {
  triggers_replace = [var.name, sha256(var.value)]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    # Fails if bootstrap hasn't created the parameter: an --overwrite put would
    # create it outside Terraform, and bootstrap's apply would then collide.
    command = <<-EOT
      set -euo pipefail
      n=$(aws ssm describe-parameters --region "$REGION" --parameter-filters "Key=Name,Values=$NAME" --query 'length(Parameters)' --output text)
      if [ "$n" != "1" ]; then echo "$NAME doesn't exist yet: apply bootstrap first" >&2; exit 1; fi
      aws ssm put-parameter --region "$REGION" --name "$NAME" --type SecureString --overwrite --value="$VALUE" --query Version --output text >/dev/null
    EOT
    environment = merge(
      {
        NAME   = var.name
        VALUE  = var.value
        REGION = var.region
      },
      var.aws_profile == null ? {} : { AWS_PROFILE = var.aws_profile },
    )
  }
}
