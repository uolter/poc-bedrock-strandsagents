# ---------------------------------------------------------------------------
# AgentCore online evaluation: score every completed session with built-in
# LLM-as-a-judge evaluators and publish the scores to CloudWatch.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "evaluation_assume_role" {
  count = var.enable_online_evaluation ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["bedrock-agentcore.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values = [
        "arn:${local.partition}:bedrock-agentcore:${var.aws_region}:${local.account_id}:evaluator/*",
        "arn:${local.partition}:bedrock-agentcore:${var.aws_region}:${local.account_id}:online-evaluation-config/*",
      ]
    }
  }
}

resource "aws_iam_role" "evaluation" {
  count = var.enable_online_evaluation ? 1 : 0

  name               = "${local.agent_runtime_name}_evaluation_role"
  assume_role_policy = data.aws_iam_policy_document.evaluation_assume_role[0].json
}

data "aws_iam_policy_document" "evaluation_permissions" {
  count = var.enable_online_evaluation ? 1 : 0

  # Read the agent's OTel spans/traces from CloudWatch Logs
  # Logs Insights query actions do not support resource-level scoping that
  # covers both the agent log group and aws/spans, so AWS documents "*".
  statement {
    effect = "Allow"
    actions = [
      "logs:DescribeLogGroups",
      "logs:StartQuery",
      "logs:GetQueryResults",
      "logs:StopQuery",
      "logs:FilterLogEvents",
    ]
    resources = ["*"]
  }

  # Write evaluation results (the service creates its dedicated result group)
  statement {
    effect    = "Allow"
    actions   = ["logs:CreateLogGroup"]
    resources = ["arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:/aws/bedrock-agentcore/evaluations/*"]
  }

  statement {
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    resources = ["arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:/aws/bedrock-agentcore/evaluations/*:*"]
  }

  # Manage the trace index used to read session spans
  statement {
    effect = "Allow"
    actions = [
      "logs:PutIndexPolicy",
      "logs:DescribeIndexPolicies",
    ]
    resources = [
      "arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:aws/spans",
      "arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:aws/spans:*",
    ]
  }

  # Invoke the judge models. Built-in evaluators may use cross-Region
  # inference profiles, hence the broader foundation-model scope.
  statement {
    effect = "Allow"
    actions = [
      "bedrock:InvokeModel",
      "bedrock:InvokeModelWithResponseStream",
    ]
    resources = [
      "arn:${local.partition}:bedrock:${var.aws_region}::foundation-model/*",
      "arn:${local.partition}:bedrock:${var.aws_region}:${local.account_id}:inference-profile/*",
      "arn:${local.partition}:bedrock:*::foundation-model/*",
      "arn:${local.partition}:bedrock:*:${local.account_id}:inference-profile/*",
    ]
  }
}

resource "aws_iam_role_policy" "evaluation" {
  count = var.enable_online_evaluation ? 1 : 0

  name   = "${local.agent_runtime_name}_evaluation_policy"
  role   = aws_iam_role.evaluation[0].id
  policy = data.aws_iam_policy_document.evaluation_permissions[0].json
}

resource "aws_bedrockagentcore_online_evaluation_config" "chatbot" {
  count = var.enable_online_evaluation && var.enable_observability ? 1 : 0

  online_evaluation_config_name = "${local.agent_runtime_name}_eval"
  description                   = "Continuous quality scoring of the chatbot responses"
  enable_on_create              = true
  evaluation_execution_role_arn = aws_iam_role.evaluation[0].arn

  data_source_config {
    cloudwatch_logs {
      # Unified traces write spans into the agent's own log group; the shared
      # `aws/spans` group is the fallback used by Transaction Search.
      log_group_names = [aws_cloudwatch_log_group.agent_runtime[0].name, "aws/spans"]
      service_names   = [local.agent_service_name]
    }
  }

  # Trace-level: one score per answer.
  evaluator { evaluator_id = "Builtin.Helpfulness" }
  evaluator { evaluator_id = "Builtin.Correctness" }
  evaluator { evaluator_id = "Builtin.Coherence" }
  evaluator { evaluator_id = "Builtin.InstructionFollowing" }
  # Session-level: did the whole conversation achieve the user's goal.
  evaluator { evaluator_id = "Builtin.GoalSuccessRate" }

  rule {
    sampling_config {
      sampling_percentage = var.evaluation_sampling_percentage
    }

    session_config {
      session_timeout_minutes = var.evaluation_session_timeout_minutes
    }
  }

  depends_on = [
    aws_iam_role_policy.evaluation,
    terraform_data.transaction_search,
  ]
}
