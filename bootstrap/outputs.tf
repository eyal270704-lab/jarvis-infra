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

output "workload_boundary_arn" {
  description = "Every role created by CI must set permissions_boundary to this."
  value       = aws_iam_policy.workload_boundary.arn
}
