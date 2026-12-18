"""Envoie une réponse préprod après validation explicite dans la console Lambda."""
import json
import os
import re
from email.message import EmailMessage
from email.policy import SMTP

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

s3 = boto3.client("s3")
translate = boto3.client("translate")
polly = boto3.client("polly")
# Une erreur réseau après acceptation du message ne doit pas relancer l'envoi.
ses = boto3.client("sesv2", config=Config(retries={"total_max_attempts": 1}))

LANGUAGES = {
    "en": ("Joanna", "en-US", "Reply to your support request"),
    "es": ("Lucia", "es-ES", "Respuesta a tu solicitud de soporte"),
    "pt": ("Vitoria", "pt-BR", "Resposta à sua solicitação de suporte"),
    "pt-PT": ("Ines", "pt-PT", "Resposta ao seu pedido de suporte"),
    "ar": ("Zeina", "arb", "رد على طلب الدعم الخاص بك"),
    "fr": ("Celine", "fr-FR", "Réponse à votre demande de support"),
}


def put_json(bucket, key, data, **conditions):
    s3.put_object(
        Bucket=bucket,
        Key=key,
        Body=json.dumps(data, ensure_ascii=False).encode("utf-8"),
        ContentType="application/json",
        **conditions,
    )


def lambda_handler(event, context):
    if event.get("approve") is not True:
        raise ValueError("Pour valider l'envoi, fournir approve: true.")
    request_id = event.get("request_id")
    if not isinstance(request_id, str) or not re.fullmatch(r"req-[0-9-]{1,40}", request_id):
        raise ValueError("Utiliser le request_id retourné par la Lambda d'entrée.")

    approved_text = event.get("approved_text_fr")
    if not isinstance(approved_text, str) or not approved_text.strip():
        raise ValueError("Fournir le texte français relu dans approved_text_fr.")
    approved_text = approved_text.strip()
    if len(approved_text.encode("utf-8")) > 10_000:
        raise ValueError("Le texte validé dépasse la limite de 10 000 octets d'Amazon Translate.")

    bucket = os.environ["BUCKET_NAME"]
    sender = os.environ["SES_SENDER_EMAIL"]
    allowed_recipient = os.environ["SES_TEST_RECIPIENT"]
    prefix = f"responses/{request_id}"
    pending = s3.get_object(Bucket=bucket, Key=f"{prefix}_pending.json")
    with pending["Body"] as body:
        draft = json.load(body)
    if draft.get("request_id") != request_id or draft.get("status") != "pending_approval":
        raise ValueError("Ce dossier ne correspond pas à une demande en attente.")
    if draft.get("customer_email", "").strip().casefold() != allowed_recipient.casefold():
        raise ValueError("Le destinataire doit être l'adresse de test configurée dans Terraform.")

    language = draft["language"]
    if language not in LANGUAGES:
        raise ValueError(f"Langue non configurée pour la démo : {language}")
    voice_id, voice_language, subject = LANGUAGES[language]
    client_text = approved_text
    if language != "fr":
        result = translate.translate_text(
            Text=approved_text,
            SourceLanguageCode="fr",
            TargetLanguageCode=language,
        )
        client_text = result["TranslatedText"]

    if not client_text.strip() or len(client_text) > 3_000:
        raise ValueError("Le texte final doit contenir entre 1 et 3 000 caractères pour Polly.")
    speech = polly.synthesize_speech(
        Text=client_text, OutputFormat="mp3", VoiceId=voice_id,
        Engine="standard", LanguageCode=voice_language,
    )
    with speech["AudioStream"] as stream:
        audio = stream.read()
    if not audio:
        raise ValueError("Polly a retourné un fichier audio vide.")

    audio_key = f"audio-responses/{request_id}.mp3"
    mail = EmailMessage(policy=SMTP)
    mail["From"] = sender
    mail["To"] = allowed_recipient
    mail["Subject"] = subject
    mail.set_content(client_text, charset="utf-8")
    mail.add_attachment(audio, maintype="audio", subtype="mpeg", filename=f"{request_id}.mp3")

    try:
        put_json(
            bucket, f"{prefix}_send_claim.json",
            {"request_id": request_id, "approved_text_fr": approved_text, "target_language": language},
            IfNoneMatch="*",
        )
    except ClientError as exc:
        code = exc.response["Error"]["Code"]
        if code in {"PreconditionFailed", "412", "ConditionalRequestConflict", "409"}:
            return {"request_id": request_id, "status": "send_already_claimed"}
        raise

    # L'indicateur est gardé si l'envoi échoue ou si sa réponse est perdue.
    # Vérifier la boîte et les logs avant toute décision de réessai.
    s3.put_object(Bucket=bucket, Key=audio_key, Body=audio, ContentType="audio/mpeg")
    sent = ses.send_email(
        FromEmailAddress=sender,
        Destination={"ToAddresses": [allowed_recipient]},
        Content={"Raw": {"Data": mail.as_bytes()}},
    )
    message_id = sent["MessageId"]
    print(f"SES a accepté la demande {request_id} avec MessageId={message_id}")
    result = {
        "request_id": request_id,
        "status": "accepted_by_ses",
        "language": language,
        "approved_text_fr": approved_text,
        "client_text": client_text,
        "audio_s3_key": audio_key,
        "ses_message_id": message_id,
    }
    put_json(bucket, f"{prefix}_complete.json", result)
    return result
