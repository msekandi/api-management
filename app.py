from fastapi import FastAPI
import boto3
import os
import uuid
from decimal import Decimal
from botocore.exceptions import NoCredentialsError, ClientError

app = FastAPI()

table_name = os.environ.get("TABLE_NAME")
region = os.environ.get("AWS_REGION", "us-east-1")

def get_table():
    dynamodb = boto3.resource("dynamodb", region_name=region)
    return dynamodb.Table(table_name)

def convert(item):
    return {k: float(v) if isinstance(v, Decimal) else v for k, v in item.items()}

@app.get("/items")
def get_items():
    try:
        table = get_table()
        items = table.scan()["Items"]
        return [convert(i) for i in items]
    except Exception as e:
        return {"error": str(e)}

@app.post("/items")
def create_item(body: dict):
    try:
        table = get_table()
        body["itemId"] = str(uuid.uuid4())
        table.put_item(Item=body)
        return body
    except Exception as e:
        return {"error": str(e)}

@app.delete("/items/{item_id}")
def delete_item(item_id: str):
    try:
        table = get_table()
        table.delete_item(Key={"itemId": item_id})
        return {"deleted": item_id}
    except Exception as e:
        return {"error": str(e)}