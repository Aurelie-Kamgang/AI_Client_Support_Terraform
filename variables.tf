variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "Région des ressources du workflow."
}

variable "project" {
  type        = string
  default     = "ai-client-support"
  description = "Préfixe des ressources, distinct pour chaque environnement."
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,27}$", var.project))
    error_message = "Utiliser 3 à 28 caractères minuscules, chiffres ou tirets, en commençant par une lettre."
  }
}

variable "bedrock_region" {
  type        = string
  default     = null
  description = "Région d'appel du modèle. Par défaut, aws_region."
}

variable "bedrock_model_id" {
  type        = string
  description = "Identifiant Anthropic compatible avec l'API Messages du projet, disponible dans le compte."
  validation {
    condition     = length(trimspace(var.bedrock_model_id)) > 0
    error_message = "Renseigner le modèle ou profil Anthropic accessible dans Bedrock."
  }
}

variable "bedrock_invoke_arns" {
  type        = list(string)
  default     = []
  description = "Pour un profil d'inférence, liste des ARN du profil et des modèles dans les régions de destination."
  validation {
    condition     = alltrue([for arn in var.bedrock_invoke_arns : can(regex("^arn:[^:]+:bedrock:[^:]+:[^:]*:(foundation-model|inference-profile|application-inference-profile)/[^*?]+$", arn))])
    error_message = "Fournir des ARN Bedrock exacts, sans joker."
  }
}

variable "notification_email" {
  type        = string
  default     = null
  description = "Adresse à abonner au topic SNS. Laisser null pour créer le topic seul."
  validation {
    condition     = var.notification_email == null ? true : can(regex("^[^@ ]+@[^@ ]+\\.[^@ ]+$", var.notification_email))
    error_message = "Indiquer une adresse e-mail valide ou null."
  }
}

variable "enable_function_url" {
  type        = bool
  default     = true
  description = "Crée la Function URL Lambda avec authentification AWS_IAM."
}

variable "log_retention_days" {
  type        = number
  default     = 14
  description = "Rétention des journaux CloudWatch."
}

variable "object_retention_days" {
  type        = number
  default     = 30
  description = "Rétention des demandes et résultats dans S3."
  validation {
    condition     = var.object_retention_days >= 1 && floor(var.object_retention_days) == var.object_retention_days
    error_message = "Indiquer un nombre entier de jours supérieur ou égal à 1."
  }
}

variable "force_destroy_bucket" {
  type        = bool
  default     = false
  description = "Autorise Terraform à vider le bucket lors de la destruction. Réservé aux environnements jetables."
}
