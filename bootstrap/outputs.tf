output "state_bucket" {
  description = "Put this in backend.hcl for every stack."
  value       = aws_s3_bucket.tfstate.bucket
}

output "ci_plan_role_arn" {
  value = aws_iam_role.ci_plan.arn
}

output "ci_apply_role_arn" {
  value = aws_iam_role.ci_apply.arn
}
