# AI Client Support Project · Terraform

Déploiement du prototype AWS du [dépôt d’origine](https://github.com/Aurelie-Kamgang/AI-Client-Support-Project), à partir du commit `5ccb75bd178a0f6a5c3f879bbe32c86cdcadb374`. Les cinq fonctions Python et la définition Step Functions sont incluses. Les références à la région, au compte AWS, au bucket, au topic et au modèle sont résolues à partir du déploiement.

## Architecture déployée

```mermaid
flowchart TD
    A["JSON · test Lambda ou Function URL signée"] --> B["Process-Customer-Request"]
    B --> C["Step Functions"]
    B --> I["S3 · incoming/"]
    C --> D["Translate + Comprehend"]
    D --> E["Bedrock · brouillon"]
    E --> F["Polly · MP3 en français"]
    F --> G["Finalisation"]
    F --> J["S3 · audio-responses/"]
    G --> H["S3 · responses/ et notification SNS"]
```

Le champ `language` indique la langue du message d’entrée. L’application traduit vers le français, calcule la priorité et prépare une réponse en français. Step Functions marque la priorité haute puis poursuit le traitement. La notification est publiée à la finalisation, y compris pour une demande ordinaire. L’entrée de ce prototype est textuelle. Le flux déployé suit l’appel direct Lambda vers Step Functions. Amazon EventBridge et Amazon Transcribe n’interviennent pas dans ce chemin.

S3 est privé, chiffré et soumis à une règle de rétention. Les fonctions ont chacune un rôle IAM et un groupe de logs CloudWatch. L’URL d’entrée demande une requête signée AWS IAM. Les politiques de l’identité appelante doivent prévoir `lambda:InvokeFunctionUrl` et `lambda:InvokeFunction` pour l’URL. La commande CLI d’invocation directe utilise `lambda:InvokeFunction`.

## Déployer

Prérequis. Terraform 1.6 ou supérieur, AWS CLI v2, un compte avec les droits de création des ressources et un modèle **Anthropic compatible Messages** accessible dans Bedrock. Pour un profil d’inférence, renseigner son identifiant ou ARN dans `bedrock_model_id`, puis les ARN exacts du profil et de ses modèles sous-jacents dans `bedrock_invoke_arns`. Le modèle indiqué dans l’exemple reprend le dépôt. Choisir un modèle effectivement accessible dans votre compte et votre région avant l’essai.

```bash
aws sts get-caller-identity
cp terraform.tfvars.example terraform.tfvars
# Renseigner bedrock_model_id et, pour recevoir un e-mail, notification_email.
terraform init
terraform validate
terraform plan -out=support.tfplan
terraform apply support.tfplan
```

Si une adresse e-mail a été configurée, accepter le message de confirmation SNS avant la démo. La valeur null crée le topic sans abonné.

## Lancer une demande de test

Depuis ce dossier, envoyer le JSON d’exemple directement à la Lambda d’entrée. La fonction répond avec un identifiant et l’exécution se poursuit de manière asynchrone.

```bash
AWS_REGION="$(terraform output -raw state_machine_arn | cut -d: -f4)"
aws lambda invoke \
  --region "$AWS_REGION" \
  --function-name "$(terraform output -raw ingress_function_name)" \
  --cli-binary-format raw-in-base64-out \
  --payload file://examples/reclamation.json \
  /tmp/support-result.json
cat /tmp/support-result.json

aws stepfunctions list-executions \
  --region "$AWS_REGION" \
  --state-machine-arn "$(terraform output -raw state_machine_arn)" \
  --max-results 5

aws s3 ls "s3://$(terraform output -raw bucket_name)/" \
  --region "$AWS_REGION" --recursive
```

Comparer le `request_id` du retour Lambda, l’exécution Step Functions et les objets des préfixes `incoming/`, `audio-responses/` et `responses/`. Vérifier les sorties de chaque état, l’existence du MP3 et la réception SNS. Le code d’origine gère certains échecs par repli et le statut global de l’exécution ne suffit donc pas à démontrer que Bedrock, Polly et SNS ont tous répondu correctement. Vérifier notamment `bedrock_success` et `polly_success` dans le résultat quand ces champs sont disponibles. Le lien présigné du MP3 peut expirer avec les identifiants temporaires de la Lambda avant la durée demandée.

Pour un pilote, utiliser des données de test et examiner les logs et e-mails du code d’origine avant d’envoyer des demandes réelles. Les fonctions journalisent et transmettent certaines données des demandes.

## Nettoyage

Désactiver les appels entrants, puis supprimer le stack avec `terraform destroy` lorsque l’environnement de démo n’est plus nécessaire. Le bucket refuse la suppression tant qu’il contient des objets avec la configuration par défaut. Vider uniquement le bucket de test après avoir récupéré les fichiers à conserver.

## Références

- [Dépôt du projet](https://github.com/Aurelie-Kamgang/AI-Client-Support-Project)
- [Authentification des Function URLs](https://docs.aws.amazon.com/lambda/latest/dg/urls-auth.html)
