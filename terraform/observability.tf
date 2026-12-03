# ---------------------------------------------------------------------------
# Observability: CloudWatch Transaction Search, agent log group and dashboard
# ---------------------------------------------------------------------------

data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  agent_log_group = var.enable_observability ? (
    "/aws/bedrock-agentcore/runtimes/${aws_bedrockagentcore_agent_runtime.chatbot.agent_runtime_id}-DEFAULT"
  ) : null
}

# Spans and structured logs land here (unified destination). Evaluations read
# sessions from this group, so it must exist before scoring starts.
resource "aws_cloudwatch_log_group" "agent_runtime" {
  count = var.enable_observability ? 1 : 0

  name              = local.agent_log_group
  retention_in_days = 14
}

# Allows X-Ray to write trace segments to CloudWatch Logs. Required by
# CloudWatch Transaction Search (one-time, account-wide).
resource "aws_cloudwatch_log_resource_policy" "transaction_search" {
  count = var.enable_transaction_search ? 1 : 0

  policy_name = "${var.name_prefix}_${var.environment}_transaction_search"

  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "TransactionSearchXRayAccess"
      Effect    = "Allow"
      Principal = { Service = "xray.amazonaws.com" }
      Action    = "logs:PutLogEvents"
      Resource = [
        "arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:aws/spans:*",
        "arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:/aws/application-signals/data:*",
      ]
      Condition = {
        ArnLike = {
          "aws:SourceArn" = "arn:${local.partition}:xray:${var.aws_region}:${local.account_id}:*"
        }
        StringEquals = {
          "aws:SourceAccount" = local.account_id
        }
      }
    }]
  })
}

# Transaction Search is an account-level setting without a native Terraform
# resource, so it is applied with the AWS CLI. Requires `aws` on the apply host.
resource "terraform_data" "transaction_search" {
  count = var.enable_transaction_search ? 1 : 0

  triggers_replace = "${var.aws_region}:${var.transaction_search_sampling_percentage}"

  provisioner "local-exec" {
    interpreter = ["/bin/sh", "-c"]
    command     = <<-EOT
      aws xray update-trace-segment-destination --destination CloudWatchLogs --region ${var.aws_region}
      aws xray update-indexing-rule --name Default --rule '{"Probabilistic":{"DesiredSamplingPercentage":${var.transaction_search_sampling_percentage}}}' --region ${var.aws_region}
    EOT
  }

  depends_on = [aws_cloudwatch_log_resource_policy.transaction_search]
}

# ---------------------------------------------------------------------------
# Dashboard: custom agent metrics, runtime latency, evaluation scores
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_dashboard" "chatbot" {
  count = var.enable_observability ? 1 : 0

  dashboard_name = "${var.name_prefix}-${var.environment}"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "text"
        x      = 0
        y      = 0
        width  = 24
        height = 2
        properties = {
          markdown = "# ${local.agent_service_name}\nCustom OTel metrics (namespace `bedrock-agentcore`), runtime latency (`AWS/Bedrock-AgentCore`) and AgentCore evaluation scores (`Bedrock-AgentCore/Evaluations`)."
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 2
        width  = 8
        height = 6
        properties = {
          title   = "Requests and errors (5 min sum)"
          region  = var.aws_region
          view    = "timeSeries"
          stacked = false
          period  = 300
          metrics = [
            [{ expression = "SEARCH('Namespace=\"bedrock-agentcore\" MetricName=\"chatbot.requests\"', 'Sum', 300)", label = "requests", id = "requests" }],
            [{ expression = "SEARCH('Namespace=\"bedrock-agentcore\" MetricName=\"chatbot.errors\"', 'Sum', 300)", label = "errors", id = "errors" }],
          ]
        }
      },
      {
        type   = "metric"
        x      = 8
        y      = 2
        width  = 8
        height = 6
        properties = {
          title  = "Agent processing time"
          region = var.aws_region
          view   = "timeSeries"
          period = 300
          metrics = [
            [{ expression = "SEARCH('Namespace=\"bedrock-agentcore\" MetricName=\"chatbot.request.duration\"', 'p50', 300)", label = "p50", id = "p50" }],
            [{ expression = "SEARCH('Namespace=\"bedrock-agentcore\" MetricName=\"chatbot.request.duration\"', 'p90', 300)", label = "p90", id = "p90" }],
            [{ expression = "SEARCH('Namespace=\"bedrock-agentcore\" MetricName=\"chatbot.request.duration\"', 'p99', 300)", label = "p99", id = "p99" }],
            [{ expression = "SEARCH('Namespace=\"AWS/Bedrock-AgentCore\" MetricName=\"Latency\"', 'Average', 300)", label = "runtime latency", id = "runtime" }],
          ]
        }
      },
      {
        type   = "metric"
        x      = 16
        y      = 2
        width  = 8
        height = 6
        properties = {
          title   = "Tokens (5 min sum)"
          region  = var.aws_region
          view    = "timeSeries"
          stacked = true
          period  = 300
          metrics = [
            [{ expression = "SEARCH('Namespace=\"bedrock-agentcore\" MetricName=\"chatbot.tokens\"', 'Sum', 300)", label = "tokens", id = "tokens" }],
          ]
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 8
        width  = 12
        height = 6
        properties = {
          title  = "Response quality (average score, after sessions close)"
          region = var.aws_region
          view   = "timeSeries"
          period = 900
          yAxis  = { left = { min = 0, max = 1 } }
          metrics = [
            [{ expression = "SEARCH('Namespace=\"Bedrock-AgentCore/Evaluations\" MetricName=\"Builtin.Helpfulness\"', 'Average', 900)", label = "helpfulness", id = "helpfulness" }],
            [{ expression = "SEARCH('Namespace=\"Bedrock-AgentCore/Evaluations\" MetricName=\"Builtin.Correctness\"', 'Average', 900)", label = "correctness", id = "correctness" }],
            [{ expression = "SEARCH('Namespace=\"Bedrock-AgentCore/Evaluations\" MetricName=\"Builtin.Coherence\"', 'Average', 900)", label = "coherence", id = "coherence" }],
            [{ expression = "SEARCH('Namespace=\"Bedrock-AgentCore/Evaluations\" MetricName=\"Builtin.InstructionFollowing\"', 'Average', 900)", label = "instruction following", id = "instruction" }],
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 8
        width  = 12
        height = 6
        properties = {
          title  = "Task completion (average score, after sessions close)"
          region = var.aws_region
          view   = "timeSeries"
          period = 900
          yAxis  = { left = { min = 0, max = 1 } }
          metrics = [
            [{ expression = "SEARCH('Namespace=\"Bedrock-AgentCore/Evaluations\" MetricName=\"Builtin.GoalSuccessRate\"', 'Average', 900)", label = "goal success rate", id = "goal" }],
          ]
        }
      },
    ]
  })
}

# Quality gate on the Helpfulness score. Evaluation metrics appear only after
# the first session is scored (a few minutes after it goes idle).
resource "aws_cloudwatch_metric_alarm" "helpfulness" {
  count = var.enable_observability && var.enable_online_evaluation ? 1 : 0

  alarm_name          = "${var.name_prefix}-${var.environment}-helpfulness"
  alarm_description   = "Average Builtin.Helpfulness score dropped below ${var.helpfulness_alarm_threshold}."
  namespace           = "Bedrock-AgentCore/Evaluations"
  metric_name         = "Builtin.Helpfulness"
  dimensions          = { "service.name" = local.agent_service_name }
  statistic           = "Average"
  period              = 900
  evaluation_periods  = 1
  threshold           = var.helpfulness_alarm_threshold
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "notBreaching"
}

# Operational gate: a single error is fine, a burst is not.
resource "aws_cloudwatch_metric_alarm" "errors" {
  count = var.enable_observability ? 1 : 0

  alarm_name          = "${var.name_prefix}-${var.environment}-errors"
  alarm_description   = "More than ${var.errors_alarm_threshold} failed chat requests in 15 minutes."
  namespace           = "bedrock-agentcore"
  metric_name         = "chatbot.errors"
  dimensions          = { "chatbot.model" = var.model_id }
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 1
  threshold           = var.errors_alarm_threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
}
