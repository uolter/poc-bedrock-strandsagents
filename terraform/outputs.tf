output "agent_runtime_arn" {
  description = "ARN to pass to chat.py (or export as AGENT_RUNTIME_ARN)."
  value       = aws_bedrockagentcore_agent_runtime.chatbot.agent_runtime_arn
}

output "agent_runtime_id" {
  description = "AgentCore runtime id."
  value       = aws_bedrockagentcore_agent_runtime.chatbot.agent_runtime_id
}

output "gemini_api_key_param" {
  description = "SSM parameter holding the Gemini API key."
  value       = aws_ssm_parameter.gemini_api_key.name
}

output "artifact_bucket" {
  description = "Bucket containing the deployment zip."
  value       = aws_s3_bucket.artifacts.id
}

output "chat_command" {
  description = "Ready-to-run local chat command."
  value       = "AGENT_RUNTIME_ARN=$(terraform -chdir=terraform output -raw agent_runtime_arn) python chat.py"
}

output "agent_log_group" {
  description = "CloudWatch log group holding the agent's logs and OTel spans."
  value       = var.enable_observability ? aws_cloudwatch_log_group.agent_runtime[0].name : null
}

output "dashboard_name" {
  description = "CloudWatch dashboard with custom metrics and evaluation scores."
  value       = var.enable_observability ? aws_cloudwatch_dashboard.chatbot[0].dashboard_name : null
}

output "online_evaluation_config_id" {
  description = "AgentCore online evaluation configuration id."
  value       = var.enable_online_evaluation && var.enable_observability ? aws_bedrockagentcore_online_evaluation_config.chatbot[0].online_evaluation_config_id : null
}

output "evaluation_results_log_group" {
  description = "CloudWatch log group receiving evaluation results (created by the service)."
  value = var.enable_online_evaluation && var.enable_observability ? (
    "/aws/bedrock-agentcore/evaluations/results/${aws_bedrockagentcore_online_evaluation_config.chatbot[0].online_evaluation_config_id}"
  ) : null
}
