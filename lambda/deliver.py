"""Prépare un dossier de support ou publie son alerte après la décision du workflow."""
import json
import os

import boto3

s3 = boto3.client("s3")
sns = boto3.client("sns")

AUTO_REPLY_LANGUAGES = {"en", "es", "pt", "pt-PT", "ar", "fr"}


def prepare_delivery(event):
    request_id = event["request_id"]
    bucket = os.environ["BUCKET_NAME"]
    pending_key = f"responses/{request_id}_pending.json"
    draft = {
        "request_id": request_id,
        "status": "pending_approval",
        "customer_name": event.get("customer_name", ""),
        "customer_email": event.get("customer_email", ""),
        "language": event["language"],
        "original_message": event.get("original_message", event.get("message", "")),
        "translated_message": event.get("translated_message", ""),
        "sentiment": event.get("sentiment", "NEUTRAL"),
        "priority": event.get("priority", "NORMAL"),
        "draft_fr": event["ai_response"],
        "bedrock_success": event.get("bedrock_success", False),
        "model_used": event.get("model_used", ""),
        "intent": event.get("intent", "unclear"),
        "bedrock_decision": event.get("bedrock_decision", "ESCALATE"),
        "decision_reason": event.get("decision_reason", "La décision est indisponible."),
    }
    test_recipient = os.environ.get("SES_TEST_RECIPIENT", "").strip().casefold()
    allow_auto = (
        os.environ.get("AUTO_REPLY_DEMO") == "true"
        and bool(test_recipient)
        and draft["customer_email"].strip().casefold() == test_recipient
        and draft["priority"] == "NORMAL"
        and draft["sentiment"] in {"POSITIVE", "NEUTRAL"}
        and draft["bedrock_success"] is True
        and event.get("translation_ok") is True
        and event.get("sentiment_ok") is True
        and draft["language"] in AUTO_REPLY_LANGUAGES
        and draft["bedrock_decision"] == "AUTO_REPLY"
        and draft["intent"] == "courtesy"
    )
    draft["delivery_route"] = "AUTO_REPLY" if allow_auto else "SUPPORT_REVIEW"
    s3.put_object(
        Bucket=bucket,
        Key=pending_key,
        Body=json.dumps(draft, ensure_ascii=False).encode("utf-8"),
        ContentType="application/json",
    )
    return {
        "request_id": request_id,
        "pending_key": pending_key,
        "delivery_route": draft["delivery_route"],
        "auto_text_fr": draft["draft_fr"] if allow_auto else "",
        "bedrock_decision": draft["bedrock_decision"],
        "decision_reason": draft["decision_reason"],
        "draft": draft,
    }


def notify_support(prepared):
    draft = prepared["draft"]
    request_id = draft["request_id"]
    bucket = os.environ["BUCKET_NAME"]
    origin = "Bedrock" if draft["bedrock_success"] else "texte de secours à vérifier"
    message = (
        f"Demande en attente de validation : {request_id}\n"
        f"Langue du client : {draft['language']}\n"
        f"Priorité : {draft['priority']}\n"
        f"Origine du brouillon : {origin}\n"
        f"Intention détectée : {draft['intent']}\n"
        f"Décision Bedrock : {draft['bedrock_decision']}\n"
        f"Motif : {draft['decision_reason']}\n\n"
        f"Demande pour le support :\n{draft['translated_message']}\n\n"
        f"Brouillon français :\n{draft['draft_fr']}\n\n"
        f"Dossier : s3://{bucket}/{prepared['pending_key']}\n"
    )
    if prepared.get("automatic_delivery_error"):
        message += (
            "L'envoi automatique a signalé une erreur. Vérifiez l'exécution et "
            "la réception de l'e-mail avant toute nouvelle tentative."
        )
    else:
        message += "Relisez le brouillon, puis validez la réponse dans Approve-And-Send."
    sns.publish(
        TopicArn=os.environ["SNS_TOPIC_ARN"],
        Subject=f"Support - validation requise - {request_id}",
        Message=message,
    )
    return {
        "request_id": request_id,
        "status": "pending_approval",
        "delivery_route": "SUPPORT_REVIEW",
        "pending_key": prepared["pending_key"],
        "bedrock_success": draft["bedrock_success"],
        "bedrock_decision": draft["bedrock_decision"],
        "decision_reason": draft["decision_reason"],
    }


def lambda_handler(event, context):
    if event.get("operation") == "notify_support":
        return notify_support(event["prepared"])
    return prepare_delivery(event)
