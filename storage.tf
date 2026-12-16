resource "random_id" "bucket" {
  byte_length = 5
}

resource "aws_s3_bucket" "support" {
  bucket        = "${var.project}-${random_id.bucket.hex}"
  force_destroy = var.force_destroy_bucket
}

resource "aws_s3_bucket_public_access_block" "support" {
  bucket                  = aws_s3_bucket.support.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "support" {
  bucket = aws_s3_bucket.support.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "support" {
  bucket = aws_s3_bucket.support.id
  rule {
    id     = "expire-support-objects"
    status = "Enabled"
    filter {}
    expiration {
      days = var.object_retention_days
    }
  }
}

resource "aws_s3_bucket_policy" "tls" {
  bucket = aws_s3_bucket.support.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.support.arn, "${aws_s3_bucket.support.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.support]
}

resource "aws_sns_topic" "support" {
  name              = "${var.project}-notifications"
  kms_master_key_id = "alias/aws/sns"
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.notification_email == null ? 0 : 1
  topic_arn = aws_sns_topic.support.arn
  protocol  = "email"
  endpoint  = var.notification_email
}
