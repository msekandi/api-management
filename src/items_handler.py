import json
import boto3
import os
import uuid
from decimal import Decimal

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])


def decimal_default(obj):
    if isinstance(obj, Decimal):
        return float(obj)
    raise TypeError


def handler(event, context):
    method = event.get("httpMethod", "GET")

    try:
        if method == "GET":
            result = table.scan()
            return response(200, result.get("Items", []))

        elif method == "POST":
            body = json.loads(event["body"])
            body["itemId"] = str(uuid.uuid4())
            table.put_item(Item=body)
            return response(201, body)

        elif method == "DELETE":
            item_id = event["pathParameters"]["itemId"]
            table.delete_item(Key={"itemId": item_id})
            return response(204, {})

    except Exception as e:
        return response(500, {"error": str(e)})


def response(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=decimal_default)
    }