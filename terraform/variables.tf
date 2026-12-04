variable "aws_region" {
  description = "Region for every resource. AgentCore Runtime, Observability and Evaluations are available in eu-west-1 (Ireland)."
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

# ---------------------------------------------------------------------------
# Observability and evaluation
# ---------------------------------------------------------------------------

variable "enable_observability" {
  description = "Create the agent log group, CloudWatch dashboard and quality alarm."
  type        = bool
  default     = true
}

variable "enable_transaction_search" {
  description = "Enable CloudWatch Transaction Search (account-wide, one-off) so traces reach CloudWatch Logs. Requires the AWS CLI on the machine running Terraform."
  type        = bool
  default     = true
}

variable "transaction_search_sampling_percentage" {
  description = "Percentage of trace segments indexed by X-Ray Transaction Search (1-100). 100 keeps every request available to evaluations."
  type        = number
  default     = 100

  validation {
    condition     = var.transaction_search_sampling_percentage > 0 && var.transaction_search_sampling_percentage <= 100
    error_message = "Must be between 1 and 100."
  }
}

variable "enable_online_evaluation" {
  description = "Create the AgentCore online evaluation configuration (scores every completed session)."
  type        = bool
  default     = true
}

variable "evaluation_sampling_percentage" {
  description = "Percentage of sessions scored. 100 evaluates every session."
  type        = number
  default     = 100

  validation {
    condition     = var.evaluation_sampling_percentage >= 0.01 && var.evaluation_sampling_percentage <= 100
    error_message = "Must be between 0.01 and 100."
  }
}

variable "evaluation_session_timeout_minutes" {
  description = "Idle minutes before a session is considered complete and scored. Lower means faster feedback."
  type        = number
  default     = 5

  validation {
    condition     = var.evaluation_session_timeout_minutes >= 1 && var.evaluation_session_timeout_minutes <= 60
    error_message = "Must be between 1 and 60 minutes."
  }
}

variable "helpfulness_alarm_threshold" {
  description = "Average Builtin.Helpfulness score (0-1) below which the CloudWatch alarm fires."
  type        = number
  default     = 0.5
}

variable "errors_alarm_threshold" {
  description = "Number of failed chat requests in 15 minutes above which the CloudWatch alarm fires."
  type        = number
  default     = 5
}
