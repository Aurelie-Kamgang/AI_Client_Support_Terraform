variable "ses_sender_email" {
  type        = string
  description = "Adresse expéditrice vérifiée dans SES dans la région de la préprod."
  validation {
    condition     = can(regex("^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$", var.ses_sender_email))
    error_message = "Fournir une adresse expéditrice SES valide."
  }
}

variable "ses_test_recipient" {
  type        = string
  description = "Seule boîte autorisée à recevoir les réponses de la démo."
  validation {
    condition     = can(regex("^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$", var.ses_test_recipient))
    error_message = "Fournir une adresse de test valide."
  }
}

resource "aws_cloudwatch_log_group" "approval" {
  name              = "/aws/lambda/${var.project}-Approve-And-Send"
  retention_in_days = var.log_retention_days
}

resource "aws_iam_role" "approval" {
  name = "${var.project}-Approve-And-Send"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "approval" {
  name = "approve-and-send"
  role = aws_iam_role.approval.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["${aws_cloudwatch_log_group.approval.arn}:*"]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["${aws_s3_bucket.support.arn}/responses/*_pending.json"]
      },
      {
        Effect = "Allow"
        Action = ["s3:PutObject"]
        Resource = [
          "${aws_s3_bucket.support.arn}/audio-responses/*.mp3",
          "${aws_s3_bucket.support.arn}/responses/*_send_claim.json",
          "${aws_s3_bucket.support.arn}/responses/*_complete.json",
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["translate:TranslateText", "polly:SynthesizeSpeech"]
        Resource = ["*"]
      },
      {
        Effect   = "Allow"
        Action   = ["ses:SendEmail"]
        Resource = ["*"]
        Condition = {
          StringEquals = { "ses:FromAddress" = var.ses_sender_email }
          "ForAllValues:StringEquals" = {
            "ses:Recipients" = [var.ses_test_recipient]
          }
          Null = { "ses:Recipients" = "false" }
        }
      },
      {
        Effect   = "Allow"
        Action   = ["ses:SendRawEmail"]
        Resource = ["arn:${local.partition}:ses:${var.aws_region}:${local.account_id}:identity/${var.ses_sender_email}"]
        Condition = {
          StringEquals = { "ses:FromAddress" = var.ses_sender_email }
          "ForAllValues:StringEquals" = {
            "ses:Recipients" = [var.ses_test_recipient]
          }
          Null = { "ses:Recipients" = "false" }
        }
      },
    ]
  })
}

data "archive_file" "approval" {
  type        = "zip"
  output_path = "${path.module}/.build/approval.zip"

  source {
    content  = file("${path.module}/lambda/approve.py")
    filename = "lambda_function.py"
  }
}

resource "aws_lambda_function" "approval" {
  function_name    = "${var.project}-Approve-And-Send"
  role             = aws_iam_role.approval.arn
  runtime          = "python3.12"
  handler          = "lambda_function.lambda_handler"
  filename         = data.archive_file.approval.output_path
  source_code_hash = data.archive_file.approval.output_base64sha256
  timeout          = 90
  memory_size      = 256

  environment {
    variables = {
      BUCKET_NAME        = aws_s3_bucket.support.id
      SES_SENDER_EMAIL   = var.ses_sender_email
      SES_TEST_RECIPIENT = var.ses_test_recipient
    }
  }

  depends_on = [aws_iam_role_policy.approval]
}

output "approval_function_name" {
  value = aws_lambda_function.approval.function_name
}
