#!/usr/bin/python
#
# Copyright 2024 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

import base64
import json
import os
import re
from functools import lru_cache

import boto3
from botocore.config import Config
from botocore.exceptions import BotoCoreError, ClientError
from flask import Flask, request

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 6 * 1024 * 1024


@lru_cache(maxsize=1)
def runtime():
    return boto3.client("bedrock-runtime", config=Config(
        connect_timeout=3, read_timeout=30, retries={"total_max_attempts": 2}))


def image_block(data):
    header, _, encoded = data.partition(",")
    formats = {"data:image/jpeg;base64": "jpeg", "data:image/png;base64": "png"}
    raw = base64.b64decode(encoded, validate=True)
    if header not in formats or not 0 < len(raw) <= 3 * 1024 * 1024:
        raise ValueError("invalid image")
    return {"image": {"format": formats[header], "source": {"bytes": raw}}}


@app.post("/")
def recommend():
    data = request.get_json()
    if not isinstance(data, dict):
        return {"error": "Invalid request"}, 400
    message = data.get("message", "")
    image = data.get("image", "")
    products = data.get("products")
    if (not isinstance(message, str) or len(message) > 4000
            or not isinstance(image, str) or not (message.strip() or image)
            or not isinstance(products, list) or not products
            or not all(isinstance(p, dict) and isinstance(p.get("id"), str) for p in products)):
        return {"error": "Invalid question or catalog"}, 400

    try:
        content = [image_block(image)] if image else []
    except ValueError:
        return {"error": "Expected JPEG or PNG up to 3 MiB"}, 400
    content.append({"text": json.dumps({"catalog": products, "question": message})})
    try:
        result = runtime().converse(
            modelId=os.getenv("BEDROCK_MODEL_ID", "apac.amazon.nova-lite-v1:0"),
            system=[{"text": "You are a shopping assistant. Use only the supplied catalog. "
                     "Answer briefly in the user's language and append the matching product "
                     "IDs in square brackets, e.g. [ABC123]. Never invent IDs."}],
            messages=[{"role": "user", "content": content}],
            inferenceConfig={"maxTokens": 400, "temperature": 0.2},
        )
    except (BotoCoreError, ClientError):
        app.logger.error("Bedrock request failed")
        return {"error": "Assistant unavailable"}, 502

    blocks = result["output"]["message"]["content"]
    answer = "".join(block.get("text", "") for block in blocks)
    ids = {product["id"] for product in products}
    return {"content": re.sub(r"\[([a-zA-Z0-9-]+)\]",
                              lambda m: m[0] if m[1] in ids else "", answer)}


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.getenv("PORT", "8080")))
