"""Loopback Ollama adapter with pinned model identity and bounded output."""

import json

import httpx


class ModelUnavailable(RuntimeError):
    pass


class Ollama:
    def __init__(self, client: httpx.AsyncClient, model: str, revision: str):
        self.client = client
        self.model = model
        self.revision = revision

    async def check(self, timeout: float):
        try:
            result = await self.client.get("/api/tags", timeout=timeout)
            result.raise_for_status()
            models = result.json()["models"]
            if not any(model.get("name") == self.model and model.get("digest") == self.revision
                       for model in models):
                raise ModelUnavailable("Pinned model unavailable")
        except httpx.TimeoutException:
            raise TimeoutError from None
        except (httpx.HTTPError, ValueError, KeyError, TypeError, AttributeError):
            raise ModelUnavailable("Could not check local model") from None

    async def chat(self, prompt, data, schema, tokens, timeout: float) -> str:
        payload = {
            "model": self.model,
            "messages": [
                {"role": "system", "content": prompt},
                {"role": "user", "content": json.dumps(data, ensure_ascii=False)},
            ],
            "format": schema,
            "stream": False,
            "think": False,
            "options": {"temperature": 0, "num_predict": tokens, "num_ctx": 8192},
            "keep_alive": "15m",
        }
        try:
            result = await self.client.post("/api/chat", json=payload, timeout=timeout)
            result.raise_for_status()
        except httpx.TimeoutException:
            raise TimeoutError from None
        except httpx.HTTPError:
            raise ModelUnavailable("Could not reach local model") from None

        try:
            result_data = result.json()
            if not result_data.get("done") or result_data.get("done_reason") != "stop":
                return ""
            return result_data["message"]["content"]
        except (ValueError, KeyError, TypeError, AttributeError):
            return ""
