output "topic_arn" {
  value = aws_sns_topic.identity.arn
}

output "rule_names" {
  value = [for r in aws_cloudwatch_event_rule.this : r.name]
}
