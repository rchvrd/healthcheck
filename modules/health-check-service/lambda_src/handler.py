import json
import logging
import os
import uuid
from datetime import datetime, timezone

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])


def _response(status_code: int, body: dict) -> dict:
    return {
        "statusCode": status_code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body),
    }


def lambda_handler(event, context):
    logger.info("Incoming request event: %s", json.dumps(event))

    http_method = event.get("httpMethod", "GET")
    raw_body = event.get("body") or "{}"

    try:
        body = json.loads(raw_body) if isinstance(raw_body, str) else raw_body
    except json.JSONDecodeError:
        return _response(400, {"status": "error", "message": "Request body must be valid JSON."})

    # Applies to every invocation regardless of method, per the task's literal requirement.
    if not isinstance(body, dict) or "payload" not in body:
        return _response(400, {"status": "error", "message": "Request body must contain a 'payload' key."})

    item = {
        "id": str(uuid.uuid4()),
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "http_method": http_method,
        "payload": body["payload"],
    }
    table.put_item(Item=item)

    return _response(200, {"status": "healthy", "message": "Request processed and saved."})
