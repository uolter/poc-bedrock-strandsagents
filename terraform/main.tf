data "aws_caller_identity" "current" {}

locals {
  agent_runtime_name = "${var.name_prefix}_${var.environment}"
  agent_service_name = "${local.agent_runtime_name}.DEFAULT"
  artifact_key       = "agent/agent.zip"

  artifact_bucket = substr(
    "${var.name_prefix}-${var.environment}-agent-artifacts-${data.aws_caller_identity.current.account_id}-${var.aws_region}",
    0,
    63,
  )
}

# ---------------------------------------------------------------------------
# Deployment artifact: the zip produced by `python scripts/package.py`
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "artifacts" {
  bucket        = local.artifact_bucket
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Versioning lets the runtime track a new zip by object version id, so an agent
# code change only needs `make package && terraform apply`.
resource "aws_s3_bucket_versioning" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_object" "agent_code" {
  bucket = aws_s3_bucket.artifacts.id
  key    = local.artifact_key
  source = "${path.module}/../build/agent.zip"
  # S3 ETags for large multipart uploads are not the local file MD5, so use
  # source_hash to detect a changed zip and trigger a runtime rollout.
  source_hash = filemd5("${path.module}/../build/agent.zip")

  depends_on = [aws_s3_bucket_versioning.artifacts]
}

# ---------------------------------------------------------------------------
# Gemini API key (never passed to the runtime as a plain environment variable)
# ---------------------------------------------------------------------------

resource "aws_ssm_parameter" "gemini_api_key" {
  name        = var.gemini_api_key_param
  description = "Google AI Studio API key for the AgentCore Gemini chatbot"
  type        = "SecureString"
  value       = "PLACEHOLDER"

  # The real key is set out-of-band (e.g. `aws ssm put-parameter --overwrite`).
  # Ignore drift so Terraform never reverts it to the placeholder.
  lifecycle {
    ignore_changes = [value]
  }
}

# ---------------------------------------------------------------------------
# IAM role assumed by the AgentCore runtime
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "runtime_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["bedrock-agentcore.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "runtime" {
  name               = "${local.agent_runtime_name}_runtime_role"
  assume_role_policy = data.aws_iam_policy_document.runtime_assume_role.json
}

data "aws_iam_policy_document" "runtime_permissions" {
  # Read the deployment zip from S3
  statement {
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.artifacts.arn}/*"]
  }

  # Read the Gemini key at runtime
  statement {
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = [aws_ssm_parameter.gemini_api_key.arn]
  }

  statement {
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.aws_region}.amazonaws.com"]
    }
  }

  # Observability: AgentCore writes runtime logs to CloudWatch
  statement {
    effect = "Allow"
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
      "logs:DescribeLogGroups",
    ]
    resources = ["arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"]
  }

  # ADOT exports traces to X-Ray and metrics via Embedded Metric Format.
  statement {
    effect = "Allow"
    actions = [
      "xray:PutTraceSegments",
      "xray:PutTelemetryRecords",
      "xray:GetSamplingRules",
      "xray:GetSamplingTargets",
    ]
    resources = ["*"]
  }

  statement {
    effect    = "Allow"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["bedrock-agentcore"]
    }
  }

}

resource "aws_iam_role_policy" "runtime" {
  name   = "${local.agent_runtime_name}_runtime_policy"
  role   = aws_iam_role.runtime.id
  policy = data.aws_iam_policy_document.runtime_permissions.json
}

# ---------------------------------------------------------------------------
# AgentCore Runtime (direct code deployment, no container image)
# ---------------------------------------------------------------------------

resource "aws_bedrockagentcore_agent_runtime" "chatbot" {
  agent_runtime_name = local.agent_runtime_name
  description        = "Simple Strands chatbot backed by Gemini"
  role_arn           = aws_iam_role.runtime.arn

  agent_runtime_artifact {
    code_configuration {
      # opentelemetry-instrument bootstraps ADOT (traces + metrics) before main.py runs.
      entry_point = ["opentelemetry-instrument", "main.py"]
      runtime     = "PYTHON_3_13"

      code {
        s3 {
          bucket     = aws_s3_bucket.artifacts.id
          prefix     = aws_s3_object.agent_code.key
          version_id = aws_s3_object.agent_code.version_id
        }
      }
    }
  }

  environment_variables = {
    MODEL_ID             = var.model_id
    SYSTEM_PROMPT        = var.system_prompt
    GEMINI_API_KEY_PARAM = aws_ssm_parameter.gemini_api_key.name
    LOG_LEVEL            = "INFO"

    # OpenTelemetry / AgentCore observability
    AGENT_OBSERVABILITY_ENABLED        = "true"
    UNIFIED_TRACES_DESTINATION_ENABLED = "true"
  }

  # PUBLIC is required: the agent calls Google's Gemini API over the internet.
  network_configuration {
    network_mode = "PUBLIC"
  }

  lifecycle_configuration {
    idle_runtime_session_timeout = 900
    max_lifetime                 = 3600
  }

  depends_on = [aws_iam_role_policy.runtime]
}
