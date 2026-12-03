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
