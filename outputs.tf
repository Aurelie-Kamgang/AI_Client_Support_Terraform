output "bucket_name" {
  value = aws_s3_bucket.support.id
}

output "ingress_function_name" {
  value = aws_lambda_function.support["ingress"].function_name
}

output "function_url" {
  value = try(aws_lambda_function_url.ingress[0].function_url, null)
}

output "state_machine_arn" {
  value = aws_sfn_state_machine.support.arn
}

output "sns_topic_arn" {
  value = aws_sns_topic.support.arn
}
