variable "aws_region" {
  description = "Region for every resource. AgentCore Runtime is available in eu-west-1 (Milan)."
  type        = string
  default     = "eu-west-1"
}

variable "name_prefix" {
  description = "Prefix used in resource names."
  type        = string
  default     = "chatbot"
}

variable "environment" {
  description = "Environment suffix, e.g. dev."
  type        = string
  default     = "dev"
}

variable "gemini_api_key_param" {
  description = "SSM Parameter Store path where the Gemini API key is stored and read at runtime."
  type        = string
  default     = "/chatbot/gemini-api-key"
}

variable "model_id" {
  description = "Gemini model id."
  type        = string
  default     = "gemini-2.5-flash-lite"
}

variable "system_prompt" {
  description = "System prompt for the chatbot."
  type        = string
  default     = "You are a friendly assistant. Keep answers short and clear."
}
