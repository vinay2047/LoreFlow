"""Experimental Gemini adapter for LoreFlow's structured model calls."""

import asyncio
import json
import logging

import httpx

from service.ollama import ModelUnavailable

BASE_URL = "https://generativelanguage.googleapis.com"
MODEL = "gemini-3.5-flash-lite"
RETRY_DELAY_SECONDS = 1.0
LOG = logging.getLogger("loreflow.help")


class Gemini:
    revision = MODEL

    def __init__(self, client: httpx.AsyncClient):
        self.client = client

    async def check(self, timeout: float) -> None:
        """The generation call checks remote availability without a separate round trip."""

    async def chat(self, prompt, data, schema, tokens, timeout: float) -> str:
        payload = {
            "systemInstruction": {"parts": [{"text": prompt}]},
            "contents": [{"role": "user", "parts": [
                {"text": json.dumps(data, ensure_ascii=False, separators=(",", ":"))},
            ]}],
            "generationConfig": {
                "temperature": 0,
                "maxOutputTokens": tokens,
                "responseMimeType": "application/json",
                "responseJsonSchema": schema,
                "thinkingConfig": {"thinkingLevel": "MINIMAL"},
            },
        }
        try:
            async with asyncio.timeout(timeout):
                for attempt in range(2):
                    response = await self.client.post(
                        f"/v1beta/models/{MODEL}:generateContent", json=payload, timeout=timeout,
                    )
                    if response.status_code == 503 and attempt == 0:
                        LOG.info("Gemini API returned HTTP 503, retrying once")
                        await asyncio.sleep(RETRY_DELAY_SECONDS)
                        continue
                    response.raise_for_status()
                    break
        except httpx.TimeoutException:
            raise TimeoutError from None
        except httpx.HTTPStatusError as error:
            LOG.warning("Gemini API returned HTTP %s", error.response.status_code)
            raise ModelUnavailable("Gemini API request failed") from None
        except httpx.HTTPError:
            raise ModelUnavailable("Could not reach Gemini API") from None

        try:
            candidate = response.json()["candidates"][0]
            if candidate.get("finishReason") != "STOP":
                return ""
            return "".join(part.get("text", "") for part in candidate["content"]["parts"]
                           if not part.get("thought"))
        except (ValueError, KeyError, IndexError, TypeError, AttributeError):
            return ""
