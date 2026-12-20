output "alerts_topic_arn" {
  description = "SNS topic every watchdog alarm and OK publishes to. The notifier Lambda (8.3) subscribes to it."
  value       = aws_sns_topic.alerts.arn
}

output "dashboard_name" {
  value = aws_cloudwatch_dashboard.ops.dashboard_name
}

output "notifier_function_name" {
  description = "The notifier Lambda; the M9 identity alarm subscribes it to its own topic."
  value       = aws_lambda_function.notifier.function_name
}

output "notifier_function_arn" {
  value = aws_lambda_function.notifier.arn
}

output "alarm_names" {
  value = concat(
    [
      aws_cloudwatch_metric_alarm.beat_missing.alarm_name,
      aws_cloudwatch_metric_alarm.rc_offline_or_login.alarm_name,
      aws_cloudwatch_metric_alarm.token_failing.alarm_name,
      aws_cloudwatch_metric_alarm.disk_high.alarm_name,
    ],
    aws_cloudwatch_metric_alarm.dashboard_down[*].alarm_name,
    aws_cloudwatch_metric_alarm.ntfy_down[*].alarm_name,
  )
}
