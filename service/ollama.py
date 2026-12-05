"""Loopback Ollama adapter with pinned model identity and bounded output."""

import json

import httpx

CONTEXT_TOKENS = 8192
KEEP_ALIVE = "15m"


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
        # Ollama 0.31.1 applies the schema to Qwen's /api/generate output with thinking disabled.
        payload = {
            "model": self.model,
            "system": prompt,
            "prompt": json.dumps(data, ensure_ascii=False, separators=(",", ":")),
            "format": schema,
            "stream": False,
            "think": False,
            "options": {"temperature": 0, "num_predict": tokens, "num_ctx": CONTEXT_TOKENS,
                        "repeat_penalty": 1.0, "presence_penalty": 0},
            "keep_alive": KEEP_ALIVE,
        }

        try:
            result_data = (await self._generate(payload, timeout)).json()
            if not result_data.get("done") or result_data.get("done_reason") != "stop":
                return ""
            return result_data["response"]
        except (ValueError, KeyError, TypeError, AttributeError):
            return ""

    async def preload(self, timeout: float) -> None:
        await self._generate({
            "model": self.model,
            "prompt": "",
            "stream": False,
            "options": {"num_ctx": CONTEXT_TOKENS},
            "keep_alive": KEEP_ALIVE,
        }, timeout)

    async def _generate(self, payload, timeout: float) -> httpx.Response:
        try:
            result = await self.client.post("/api/generate", json=payload, timeout=timeout)
            result.raise_for_status()
            return result
        except httpx.TimeoutException:
            raise TimeoutError from None
        except httpx.HTTPError:
            raise ModelUnavailable("Could not reach local model") from None
