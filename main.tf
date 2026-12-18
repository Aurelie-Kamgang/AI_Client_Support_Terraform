variable "enable_demo_auto_reply" {
  type        = bool
  default     = false
  description = "Autorise l’envoi automatique pour les messages de démonstration reconnus, vers la boîte de test uniquement."
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  partition      = data.aws_partition.current.partition
  account_id     = data.aws_caller_identity.current.account_id
  state_name     = "${var.project}-workflow"
  state_arn      = "arn:${local.partition}:states:${var.aws_region}:${local.account_id}:stateMachine:${local.state_name}"
  bedrock_region = coalesce(var.bedrock_region, var.aws_region)
  bedrock_arns = length(var.bedrock_invoke_arns) > 0 ? var.bedrock_invoke_arns : [
    "arn:${local.partition}:bedrock:${local.bedrock_region}::foundation-model/${var.bedrock_model_id}"
  ]

  functions = {
    ingress  = "Process-Customer-Request"
    analyze  = "Translate-And-Analyze"
    generate = "Generate-AI-Response"
    voice    = "Generate-Voice-Response"
    deliver  = "Send-Response"
  }
  function_names = { for key, name in local.functions : key => "${var.project}-${name}" }
  workflow_functions = {
    for key, f in aws_lambda_function.support : key => f.arn if key != "ingress"
  }

  function_env = {
    ingress  = { BUCKET_NAME = aws_s3_bucket.support.id, STATE_MACHINE_ARN = local.state_arn }
    analyze  = {}
    generate = { BEDROCK_REGION = local.bedrock_region, BEDROCK_MODEL_ID = var.bedrock_model_id }
    voice    = { BUCKET_NAME = aws_s3_bucket.support.id }
    deliver = {
      BUCKET_NAME      = aws_s3_bucket.support.id
      SNS_TOPIC_ARN    = aws_sns_topic.support.arn
      AUTO_REPLY_DEMO  = tostring(var.enable_demo_auto_reply)
      SES_TEST_RECIPIENT = var.ses_test_recipient
    }
  }

  permissions = {
    ingress = [
      { Action = ["s3:PutObject"], Resource = ["${aws_s3_bucket.support.arn}/incoming/*"] },
      { Action = ["states:StartExecution"], Resource = [local.state_arn] }
    ]
    analyze = [
      { Action = ["translate:TranslateText", "comprehend:DetectSentiment", "comprehend:DetectEntities"], Resource = ["*"] }
    ]
    generate = [
      { Action = ["bedrock:InvokeModel"], Resource = local.bedrock_arns }
    ]
    voice = [
      { Action = ["polly:SynthesizeSpeech"], Resource = ["*"] },
      { Action = ["s3:PutObject", "s3:GetObject"], Resource = ["${aws_s3_bucket.support.arn}/audio-responses/*"] }
    ]
    deliver = [
      { Action = ["s3:PutObject"], Resource = ["${aws_s3_bucket.support.arn}/responses/*"] },
      { Action = ["sns:Publish"], Resource = [aws_sns_topic.support.arn] },
      { Action = ["kms:GenerateDataKey*", "kms:Decrypt"], Resource = ["*"], Condition = {
        StringEquals = { "kms:ViaService" = "sns.${var.aws_region}.${data.aws_partition.current.dns_suffix}" }
      } }
    ]
  }

  workflow_template = jsondecode(file("${path.module}/workflow.asl.json"))
  workflow_definition = replace(
    replace(
      replace(
        replace(
          replace(jsonencode(local.workflow_template), "@@LAMBDA_INTEGRATION@@", "arn:${local.partition}:states:::lambda:invoke"),
          "@@analyze@@", local.workflow_functions.analyze
        ),
        "@@generate@@", local.workflow_functions.generate
      ),
      "@@approval@@", aws_lambda_function.approval.arn
    ),
    "@@deliver@@", local.workflow_functions.deliver
  )
}

resource "aws_cloudwatch_log_group" "lambda" {
  for_each          = local.function_names
  name              = "/aws/lambda/${each.value}"
  retention_in_days = var.log_retention_days
}

resource "aws_iam_role" "lambda" {
  for_each = local.function_names
  name     = each.value

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "lambda" {
  for_each = local.function_names
  name     = "support-workflow"
  role     = aws_iam_role.lambda[each.key].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["${aws_cloudwatch_log_group.lambda[each.key].arn}:*"]
      }],
      [for statement in local.permissions[each.key] : merge({ Effect = "Allow" }, statement)]
    )
  })
}

data "archive_file" "lambda" {
  for_each    = local.functions
  type        = "zip"
  output_path = "${path.module}/.build/${each.key}.zip"

  source {
    content  = file("${path.module}/lambda/${each.key}.py")
    filename = "lambda_function.py"
  }
}

resource "aws_lambda_function" "support" {
  for_each         = local.function_names
  function_name    = each.value
  role             = aws_iam_role.lambda[each.key].arn
  runtime          = "python3.12"
  handler          = "lambda_function.lambda_handler"
  filename         = data.archive_file.lambda[each.key].output_path
  source_code_hash = data.archive_file.lambda[each.key].output_base64sha256
  timeout          = each.key == "ingress" ? 15 : 90
  memory_size      = 256

  dynamic "environment" {
    for_each = length(local.function_env[each.key]) > 0 ? [local.function_env[each.key]] : []
    content {
      variables = environment.value
    }
  }

  lifecycle {
    precondition {
      condition     = each.key != "generate" || startswith(var.bedrock_model_id, "anthropic.") || length(var.bedrock_invoke_arns) > 0
      error_message = "Pour un profil d’inférence, renseigner les ARN autorisés dans bedrock_invoke_arns."
    }
  }

  depends_on = [aws_iam_role_policy.lambda]
}

resource "aws_lambda_function_url" "ingress" {
  count              = var.enable_function_url ? 1 : 0
  function_name      = aws_lambda_function.support["ingress"].function_name
  authorization_type = "AWS_IAM"
}

resource "aws_iam_role" "workflow" {
  name = local.state_name
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "states.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.account_id }
        ArnLike      = { "aws:SourceArn" = local.state_arn }
      }
    }]
  })
}

resource "aws_iam_role_policy" "workflow" {
  name = "invoke-workflow-lambdas"
  role = aws_iam_role.workflow.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = concat(values(local.workflow_functions), [aws_lambda_function.approval.arn])
    }]
  })
}

resource "aws_sfn_state_machine" "support" {
  name       = local.state_name
  type       = "STANDARD"
  role_arn   = aws_iam_role.workflow.arn
  definition = local.workflow_definition

  depends_on = [aws_iam_role_policy.workflow]
}
