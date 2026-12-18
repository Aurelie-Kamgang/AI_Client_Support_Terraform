# Identités réservées à ce stack de démonstration.
# AWS envoie un lien de confirmation à chaque nouvelle adresse.
resource "aws_sesv2_email_identity" "demo_sender" {
  email_identity = var.ses_sender_email
}

resource "aws_sesv2_email_identity" "demo_recipient" {
  count = lower(var.ses_test_recipient) == lower(var.ses_sender_email) ? 0 : 1

  email_identity = var.ses_test_recipient
}
