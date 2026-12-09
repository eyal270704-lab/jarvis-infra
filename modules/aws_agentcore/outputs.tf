output "runtime_arn" {
  description = "null until agent_package_key is set."
  value       = one(aws_bedrockagentcore_agent_runtime.this[*].agent_runtime_arn)
}

output "gateway_arn" {
  value = aws_bedrockagentcore_gateway.this.gateway_arn
}

output "gateway_url" {
  value = aws_bedrockagentcore_gateway.this.gateway_url
}

output "package_bucket" {
  value = aws_s3_bucket.package.bucket
}

output "runtime_role_arn" {
  value = aws_iam_role.runtime.arn
}
