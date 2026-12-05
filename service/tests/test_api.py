import asyncio
import json
import unittest
from contextlib import asynccontextmanager
from unittest.mock import patch

import httpx
import numpy as np

from service.answers import CheckedItem, NEUTRAL_TEXT, VERIFICATION_SCHEMA
from service.api import HelpService, create_app
from service.content import LoadedBook
from service.gemini import BASE_URL as GEMINI_BASE_URL, MODEL as GEMINI_MODEL, Gemini
from service.help_contract import ContentPackage, Passage
from service.ollama import ModelUnavailable, Ollama
from service.recap import ReviewedEvent
from service.retrieval import SearchIndex

FIRST = Passage("p1", "chapter", 0, 2000, "Mara shelved the red map.")
FUTURE = Passage("p2", "chapter", 2000, 4000, "Mara had stolen the red map.")
FOREIGN = Passage("p1", "chapter", 0, 1000, "Rhea burned the red map.")
BODY = {
    "request_id": "request-1", "book_id": "sample", "package_version": "v1",
    "manifest_fingerprint": "sample-hash", "cutoff_ms": 2000,
    "mode": "question", "question": "Where is the red map? ListenerPrivateMarker",
}


def item(text, quotation=FIRST.text, passage_id=FIRST.passage_id):
    return {"text": text, "verbatim": [{"passage_id": passage_id, "text": quotation}]}


def proposal(text="Mara shelved it.", quotation=FIRST.text, passage_id=FIRST.passage_id, *, referents=True):
    return {"claims": [item(text, quotation, passage_id)]} | ({"referents": []} if referents else {})


def loaded(fingerprint, *passages, title=""):
    return LoadedBook(ContentPackage(fingerprint, 6000, passages),
                      SearchIndex.from_passages(passages, np.ones((len(passages), 1))), title=title)


class ScriptedModel:
    revision = "fixture-model"

    def __init__(self):
        self.gen = proposal()
        self.verdict = {"supported": [True]}
        self.calls = []
        self.check_hook = lambda: None
        self.chat_hook = None

    async def check(self, timeout):
        self.check_hook()

    async def chat(self, prompt, data, schema, tokens, timeout):
        self.calls.append((prompt, data, schema, tokens, timeout))
        if self.chat_hook:
            await self.chat_hook(tokens)
        generating = {"claims", "meaning"}.intersection(schema["properties"])
        output = self.gen if generating else self.verdict
        return json.dumps(output) if not isinstance(output, str) else output


class EndpointTest(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.model = ScriptedModel()
        self.current = 0.0
        self.service = HelpService({
            ("sample", "v1"): loaded("sample-hash", FIRST, FUTURE),
            ("other", "v1"): loaded("other-hash", FOREIGN),
        }, lambda text: np.array([1.0]), self.model, clock=lambda: self.current)

    @asynccontextmanager
    async def client(self):
        application = create_app(self.service)
        async with application.router.lifespan_context(application):
            async with httpx.AsyncClient(transport=httpx.ASGITransport(app=application),
                                         base_url="http://test") as client:
                yield client

    async def test_explicit_other_book_scope_cannot_use_open_book_evidence(self):
        self.service = HelpService({
            ("blue-carbuncle", "v1"): loaded("sample-hash", FIRST, title="The Adventure of the Blue Carbuncle"),
            ("engineers-thumb", "v1"): loaded("other-hash", FOREIGN, title="The Adventure of the Engineer's Thumb"),
        }, lambda text: np.array([1.0]), self.model)
        body = BODY | {"book_id": "blue-carbuncle"}
        async with self.client() as client:
            for title in ("The Adventure of the Engineer's Thumb", "The Engineer’s Thumb"):
                with self.subTest(title=title):
                    reply = await client.post("/v1/help", json=body | {
                        "question": f'In “{title}”, what happened to the red map?',
                    })
                    self.assertEqual(reply.status_code, 200)
                    self.assertEqual(reply.json()["text"], NEUTRAL_TEXT)
                    self.assertEqual(reply.json()["sources"], [])
            self.assertEqual(self.model.calls, [])
            own_book = await client.post("/v1/help", json=body | {
                "question": "In The Blue Carbuncle, where is the map?",
            })
            self.assertEqual(own_book.json()["text"], "Mara shelved it.")

    async def test_explicit_scope_can_name_a_longer_title_containing_punctuation(self):
        self.service = HelpService({
            ("sample", "v1"): loaded("sample-hash", FIRST, title="The Cart: Part Two"),
            ("other", "v1"): loaded("other-hash", FOREIGN, title="The Cart"),
        }, lambda text: np.array([1.0]), self.model)
        async with self.client() as client:
            result = await client.post("/v1/help", json=BODY | {
                "question": "From The Cart: Part Two, where is the map?",
            })
            self.assertEqual(result.json()["text"], "Mara shelved it.")

    async def test_nearby_correction_does_not_change_an_event_question(self):
        correction = Passage("correction", "chapter", 0, 1000, '"No, no, she found it."')
        event = Passage("event", "chapter", 1000, 2000, "Mara brought the map to Rhea.")
        self.service = HelpService({
            ("sample", "v1"): loaded("sample-hash", correction, event),
        }, lambda text: np.array([1.0]), self.model)
        self.model.gen = proposal(event.text, event.text, event.passage_id)
        async with self.client() as client:
            result = await client.post("/v1/help", json=BODY | {"question": "Who brought the map?"})
        self.assertEqual(result.json()["outcome"], "answer")
        self.assertNotIn("possible_dialogue_corrections", self.model.calls[0][1])

    async def test_dialogue_correction_keeps_only_eligible_lines_in_its_context(self):
        mistaken = Passage("claim", "chapter", 0, 1000, '"It is her map."')
        correction = Passage("correction", "chapter", 1000, 2000, '"No, no, she found it.')
        continuation = Passage("continuation", "chapter", 2000, 3000, 'Its owner is unknown."')
        self.service = HelpService({
            ("sample", "v1"): loaded("sample-hash", mistaken, correction, continuation),
        }, lambda text: np.array([1.0]), self.model)
        body = BODY | {"question": "What misunderstanding do they clear up about the map?"}
        self.model.gen = proposal("She found the map.", "she found it", "correction")
        async with self.client() as client:
            early = (await client.post("/v1/help", json=body | {"cutoff_ms": 1999})).json()
            self.assertEqual(early["outcome"], "insufficient_evidence")
            self.assertEqual(self.model.calls, [])
            later = (await client.post("/v1/help", json=body | {"cutoff_ms": 3000})).json()
            self.assertEqual(later["text"], "She found the map.")
            self.assertEqual(self.model.calls[0][1]["possible_dialogue_corrections"], [
                {correction.passage_id: correction.text, continuation.passage_id: continuation.text},
            ])
            self.assertNotIn("possible_dialogue_corrections", self.model.calls[1][1])

            self.model.calls.clear()
            self.model.gen = proposal("It is her map.", "It is her map.", "claim")
            stale = (await client.post("/v1/help", json=body | {"cutoff_ms": 3000})).json()
            self.assertEqual(stale["outcome"], "insufficient_evidence")
            self.assertEqual(len(self.model.calls), 1)

            self.model.calls.clear()
            self.model.gen = {"claims": [
                item("It is her map.", "It is her map.", "claim"),
                item("She found the map.", "she found it", "correction"),
            ], "referents": []}
            self.model.verdict = {"supported": [True, True]}
            mixed = (await client.post("/v1/help", json=body | {"cutoff_ms": 3000})).json()
            self.assertEqual(mixed["outcome"], "insufficient_evidence")
            self.assertEqual(len(self.model.calls), 1)

            self.model.calls.clear()
            self.model.gen = {"claims": [{
                "text": '"It is her map." The owner is unknown.',
                "verbatim": [
                    {"passage_id": "claim", "text": "It is her map."},
                    {"passage_id": "correction", "text": "she found it"},
                    {"passage_id": "continuation", "text": "Its owner is unknown."},
                ],
            }], "referents": []}
            self.model.verdict = {"supported": [True]}
            mixed = (await client.post("/v1/help", json=body | {"cutoff_ms": 3000})).json()
            self.assertEqual(mixed["outcome"], "insufficient_evidence")
            self.assertEqual(len(self.model.calls), 1)

            self.model.gen = {"claims": [
                item("She found the map.", "she found it", "correction"),
                item("Its owner is unknown.", "Its owner is unknown.", "continuation"),
            ], "referents": []}
            self.model.verdict = {"supported": [True, True]}
            checked = (await client.post("/v1/help", json=body | {"cutoff_ms": 3000})).json()
            self.assertEqual(checked["outcome"], "answer")
            self.assertEqual([source["passage_id"] for source in checked["sources"]],
                             ["correction", "continuation"])

    async def test_response_echoes_identity_delivers_checked_text_and_logs_only_metadata(self):
        self.model.gen = proposal("Mara shelved the map. CheckedAnswerMarker")
        async with self.client() as client:
            with self.assertLogs("loreflow.help", "INFO") as logs:
                response = await client.post("/v1/help", json=BODY)
        self.assertEqual(response.status_code, 200)
        body = response.json()
        for key in ("request_id", "book_id", "package_version", "manifest_fingerprint", "cutoff_ms"):
            self.assertEqual(body[key], BODY[key])
        self.assertEqual(body["text"], "Mara shelved the map. CheckedAnswerMarker")
        self.assertEqual(body["sources"], [
            {"passage_id": "p1", "chapter_id": "chapter", "start_ms": 0, "end_ms": 2000},
        ])
        self.assertEqual([call[3] for call in self.model.calls], [512, 160])
        for _, model_input, _, _, _ in self.model.calls:
            self.assertEqual(model_input["excerpts"], [{"passage_id": "p1", "text": FIRST.text}])
        self.assertIn("request-1", logs.output[0])
        self.assertNotIn("ListenerPrivateMarker", logs.output[0])
        self.assertNotIn("CheckedAnswerMarker", logs.output[0])
        self.assertIn("verification_ms", logs.output[0])
        self.assertIn("'verification': 'supported'", logs.output[0])

    async def test_gemini_endpoint_generates_and_verifies_using_only_heard_excerpts(self):
        payloads = []
        verdict = True

        def generate(request):
            self.assertEqual(request.method, "POST")
            self.assertEqual(str(request.url), f"{GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent")
            payload = json.loads(request.content)
            payloads.append(payload)
            schema = payload["generationConfig"]["responseJsonSchema"]
            output = proposal() if "claims" in schema["properties"] else {"supported": [verdict]}
            return httpx.Response(200, json={"candidates": [{
                "finishReason": "STOP",
                "content": {"parts": [{"text": json.dumps(output)}]},
            }]})

        async with httpx.AsyncClient(base_url=GEMINI_BASE_URL, transport=httpx.MockTransport(generate)) as remote:
            self.service.model = Gemini(remote)
            async with self.client() as client:
                accepted = await client.post("/v1/help", json=BODY)
                verdict = False
                rejected = await client.post("/v1/help", json=BODY)

        self.assertEqual(accepted.status_code, 200)
        self.assertEqual(accepted.json()["text"], "Mara shelved it.")
        self.assertEqual([source["passage_id"] for source in accepted.json()["sources"]], ["p1"])
        self.assertEqual(rejected.status_code, 200)
        self.assertEqual(rejected.json()["outcome"], "insufficient_evidence")
        self.assertEqual([payload["generationConfig"]["maxOutputTokens"] for payload in payloads], [512, 160] * 2)
        for payload in payloads:
            data = json.loads(payload["contents"][0]["parts"][0]["text"])
            self.assertEqual(data["excerpts"], [{"passage_id": "p1", "text": FIRST.text}])

    async def test_gemini_voice_recaps_reuse_reviewed_events_at_the_original_cutoff(self):
        recent = Passage("recent", "chapter", 62_000, 63_000, "Mara unrolled the red map.")
        future = Passage("future", "chapter", 64_000, 65_000, "Mara lost the red map.")
        passages = (FIRST, recent, future)
        book = LoadedBook(ContentPackage("sample-hash", 70_000, passages),
                          SearchIndex.from_passages(passages, np.ones((3, 1))), title="The Red Map")
        events = tuple(ReviewedEvent(CheckedItem(p.text, (), (p,)), p.end_ms, None) for p in passages)
        modes = iter(("recap_recent", "recap_story", "unsupported"))
        model_inputs = []

        def route(request):
            payload = json.loads(request.content)
            model_inputs.append(json.loads(payload["contents"][0]["parts"][0]["text"]))
            return httpx.Response(200, json={"candidates": [{
                "finishReason": "STOP",
                "content": {"parts": [{"text": json.dumps({
                    "mode": next(modes), "save_to_notebook": False,
                })}]},
            }]})

        async with httpx.AsyncClient(base_url=GEMINI_BASE_URL, transport=httpx.MockTransport(route)) as remote:
            self.service = HelpService({("sample", "v1"): book}, self.service.embed_query, Gemini(remote),
                                       reviewed_recaps={("sample", "v1"): events})
            body = {key: value for key, value in BODY.items() if key != "question"} | {"cutoff_ms": 63_000}
            async with self.client() as client:
                for mode, phrase, expected in (
                    ("recap_recent", "I missed the last bit", ["recent"]),
                    ("recap_story", "Bring me up to speed from the start", ["p1", "recent"]),
                ):
                    voice = await client.post("/v1/help", json=body | {"voice": True, "question": phrase})
                    manual = await client.post("/v1/help", json=body | {"mode": mode})
                    self.assertEqual(voice.status_code, 200)
                    self.assertEqual(voice.json(), manual.json() | {"resolved_mode": mode})
                    self.assertEqual([source["passage_id"] for source in voice.json()["sources"]], expected)
                    self.assertEqual(model_inputs[-1], {"transcript": phrase, "book_title": "The Red Map"})

                invalid = await client.post("/v1/help", json=body | {"voice": True, "question": "Recap please"})
                self.assertEqual(invalid.status_code, 503)
                self.assertEqual(len(model_inputs), 3)

    async def test_gemini_voice_save_routes_the_clean_question_to_ask(self):
        question = "Where is the red map?"
        transcript = "Hey Bramble, where is the red map and save it"
        replies = iter((
            {"mode": "question", "save_to_notebook": True, "question": question},
            proposal(),
            {"supported": [True]},
        ))
        inputs = []

        def generate(request):
            payload = json.loads(request.content)
            inputs.append(json.loads(payload["contents"][0]["parts"][0]["text"]))
            return httpx.Response(200, json={"candidates": [{
                "finishReason": "STOP",
                "content": {"parts": [{"text": json.dumps(next(replies))}]},
            }]})

        async with httpx.AsyncClient(base_url=GEMINI_BASE_URL, transport=httpx.MockTransport(generate)) as remote:
            self.service.model = Gemini(remote)
            async with self.client() as client:
                reply = await client.post("/v1/help", json=BODY | {"voice": True, "question": transcript})

        self.assertEqual(reply.status_code, 200)
        body = reply.json()
        self.assertEqual(body["resolved_mode"], "question")
        self.assertIs(body["save_to_notebook"], True)
        self.assertEqual(body["question"], question)
        self.assertEqual(body["text"], "Mara shelved it.")
        self.assertEqual(body["sources"][0]["passage_id"], "p1")
        self.assertEqual(inputs[0]["transcript"], transcript)
        self.assertEqual(inputs[1]["question"], question)

    async def test_gemini_voice_commands_skip_answer_generation(self):
        actions = iter((
            {"mode": "seek_relative", "seek_seconds": -10, "save_to_notebook": False},
            {"mode": "seek_relative", "seek_seconds": 25, "save_to_notebook": False},
            {"mode": "save_current", "save_to_notebook": False},
            {"mode": "seek_relative", "seek_seconds": 0, "save_to_notebook": False},
        ))

        def route(request):
            data = json.loads(request.content)
            self.assertIn("transcript", json.loads(data["contents"][0]["parts"][0]["text"]))
            return httpx.Response(200, json={"candidates": [{
                "finishReason": "STOP",
                "content": {"parts": [{"text": json.dumps(next(actions))}]},
            }]})

        async with httpx.AsyncClient(base_url=GEMINI_BASE_URL, transport=httpx.MockTransport(route)) as remote:
            self.service.model = Gemini(remote)
            async with self.client() as client:
                for phrase, mode, seconds in (
                    ("Rewind", "seek_relative", -10),
                    ("Skip ahead twenty-five seconds", "seek_relative", 25),
                    ("Put that answer in my notebook", "save_current", None),
                ):
                    reply = await client.post("/v1/help", json=BODY | {"voice": True, "question": phrase})
                    self.assertEqual(reply.status_code, 200)
                    self.assertEqual(reply.json()["resolved_mode"], mode)
                    self.assertEqual(reply.json().get("seek_seconds"), seconds)
                    self.assertEqual(reply.json()["outcome"], "command")
                    self.assertEqual(reply.json()["cutoff_ms"], BODY["cutoff_ms"])
                    self.assertNotIn("text", reply.json())
                invalid = await client.post("/v1/help", json=BODY | {"voice": True, "question": "Rewind"})
                self.assertEqual(invalid.status_code, 503)
        self.assertIsNone(self.service.retrieval_work)

    async def test_gemini_retries_service_unavailable_during_generation_and_verification(self):
        responses = iter((
            httpx.Response(503),
            httpx.Response(200, json={"candidates": [{
                "finishReason": "STOP",
                "content": {"parts": [{"text": json.dumps(proposal())}]},
            }]}),
            httpx.Response(503),
            httpx.Response(200, json={"candidates": [{
                "finishReason": "STOP",
                "content": {"parts": [{"text": '{"supported":[true]}'}]},
            }]}),
        ))
        sent = []

        def generate(request):
            sent.append(request.content)
            return next(responses)

        async with httpx.AsyncClient(base_url=GEMINI_BASE_URL, transport=httpx.MockTransport(generate)) as remote:
            self.service.model = Gemini(remote)
            async with self.client() as client:
                with patch("service.gemini.RETRY_DELAY_SECONDS", 0):
                    reply = await client.post("/v1/help", json=BODY)

        self.assertEqual(reply.status_code, 200)
        self.assertEqual(reply.json()["text"], "Mara shelved it.")
        self.assertEqual(len(sent), 4)
        self.assertEqual(sent[0], sent[1])
        self.assertEqual(sent[2], sent[3])

    async def test_gemini_leaves_persistent_outages_and_rate_limits_as_unavailable(self):
        for status, expected_attempts in ((503, 2), (429, 1)):
            with self.subTest(status=status):
                attempts = []

                def generate(request):
                    attempts.append(request)
                    return httpx.Response(status)

                async with httpx.AsyncClient(
                    base_url=GEMINI_BASE_URL, transport=httpx.MockTransport(generate),
                ) as remote:
                    self.service.model = Gemini(remote)
                    async with self.client() as client:
                        with patch("service.gemini.RETRY_DELAY_SECONDS", 0):
                            reply = await client.post("/v1/help", json=BODY)

                self.assertEqual(reply.status_code, 503)
                self.assertEqual(len(attempts), expected_attempts)

    async def test_gemini_falls_back_to_secondary_model_on_503(self):
        urls = []

        def generate(request):
            urls.append(str(request.url))
            if GEMINI_MODEL in str(request.url):
                return httpx.Response(503)
            text = json.dumps(proposal()) if len(urls) == 3 else '{"supported":[true]}'
            return httpx.Response(200, json={
                "candidates": [{"finishReason": "STOP", "content": {"parts": [{"text": text}]}}],
            })

        async with httpx.AsyncClient(
            base_url=GEMINI_BASE_URL, transport=httpx.MockTransport(generate),
        ) as remote:
            self.service.model = Gemini(remote, fallback_model="gemini-2.5-flash-lite")
            async with self.client() as client:
                with patch("service.gemini.RETRY_DELAY_SECONDS", 0):
                    reply = await client.post("/v1/help", json=BODY)

        self.assertEqual(reply.status_code, 200)
        self.assertEqual(reply.json()["outcome"], "answer")
        self.assertEqual(
            urls,
            [
                f"{GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/gemini-2.5-flash-lite:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/gemini-2.5-flash-lite:generateContent",
            ],
        )

    async def test_gemini_falls_back_through_ordered_model_chain_on_503(self):
        urls = []
        thinking_configs = []

        def generate(request):
            urls.append(str(request.url))
            payload = json.loads(request.content)
            thinking_configs.append("thinkingConfig" in payload["generationConfig"])
            if not str(request.url).endswith("gemini-2.5-flash-lite:generateContent"):
                return httpx.Response(503)
            text = json.dumps(proposal()) if len(urls) == 4 else '{"supported":[true]}'
            return httpx.Response(200, json={
                "candidates": [{"finishReason": "STOP", "content": {"parts": [{"text": text}]}}],
            })

        async with httpx.AsyncClient(
            base_url=GEMINI_BASE_URL, transport=httpx.MockTransport(generate),
        ) as remote:
            self.service.model = Gemini(
                remote,
                fallback_models=("gemini-3.1-flash-lite", "gemini-2.5-flash-lite"),
            )
            async with self.client() as client:
                with patch("service.gemini.RETRY_DELAY_SECONDS", 0):
                    reply = await client.post("/v1/help", json=BODY)

        self.assertEqual(reply.status_code, 200)
        self.assertEqual(reply.json()["outcome"], "answer")
        self.assertEqual(
            urls,
            [
                f"{GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/gemini-3.1-flash-lite:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/gemini-2.5-flash-lite:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/gemini-3.1-flash-lite:generateContent",
                f"{GEMINI_BASE_URL}/v1beta/models/gemini-2.5-flash-lite:generateContent",
            ],
        )
        self.assertEqual(thinking_configs, [True, True, True, False, True, True, True, False])

    async def test_unsupported_contradictory_and_malformed_results_stay_neutral(self):
        async with self.client() as client:
            for content, verdict, expected_calls in (
                (proposal("Mara threw the red map away."), {"supported": [False]}, 2),
                (proposal("The map is green."), {"supported": [False]}, 2),
                (proposal("Rhea burned the red map.", FOREIGN.text), {}, 1),
                (proposal("Mara stole it.", FUTURE.text, FUTURE.passage_id), {}, 1),
                (proposal(), {"supported": [1]}, 2),
                (proposal(), {"supported": [True, True]}, 2),
                (proposal(), "malformed verifier output", 2),
                (proposal(), '{"supported":[false],"supported":[true]}', 2),
                ("malformed generator output", {}, 1),
                (proposal() | {"referents": [item("Mara"), item("red map")]}, {}, 1),
                (proposal("Mara shelved it. " + chr(0xd800)), {}, 1),
            ):
                with self.subTest(content=content, verdict=verdict):
                    self.model.gen, self.model.verdict = content, verdict
                    self.model.calls.clear()
                    with self.assertLogs("loreflow.help", "INFO") as logs:
                        answer = (await client.post("/v1/help", json=BODY)).json()
                    self.assertEqual(answer["outcome"], "insufficient_evidence")
                    self.assertEqual(answer["text"], NEUTRAL_TEXT)
                    self.assertEqual(answer["sources"], [])
                    self.assertEqual(len(self.model.calls), expected_calls)
                    self.assertIn("'proposal':", logs.output[0])

    async def test_empty_cutoff_validation_and_missing_manifest(self):
        async with self.client() as client:
            self.assertEqual((await client.post("/v1/help", content="{")).status_code, 422)
            broken_unicode = json.dumps(BODY | {"question": chr(0xd800)})
            self.assertEqual((await client.post("/v1/help", content=broken_unicode)).status_code, 422)
            self.assertEqual(
                (await client.post("/v1/help", json=BODY | {"manifest_fingerprint": "old"})).status_code,
                409,
            )
            neutral = await client.post("/v1/help", json=BODY | {"cutoff_ms": 1999})
            self.assertEqual(neutral.json()["text"], NEUTRAL_TEXT)
        self.assertEqual(self.model.calls, [])

    async def test_actual_purpose_requires_established_evidence(self):
        story = (
            Passage("claim", "opening", 0, 500, 'Mara said, "We use the press to make clay bricks."'),
            Passage("rebuttal", "closing", 600, 1000, "Mara lied about the machine's use."),
            Passage("reveal", "closing", 3000, 4000, "The press stamped the gang's counterfeit coins."),
        )
        self.service = HelpService(
            {("sample", "v1"): loaded("sample-hash", *story)},
            lambda text: np.array([1.0]), self.model,
        )
        self.model.gen = proposal("The press makes clay bricks.", "We use the press to make clay bricks.",
                                  "claim")
        body = BODY | {"question": "What were they actually using the press for?"}
        async with self.client() as client:
            self.model.verdict = {"evidence_status": "disputed"}
            before = (await client.post("/v1/help", json=body)).json()
            self.assertEqual(before["outcome"], "insufficient_evidence")
            self.assertEqual(before["sources"], [])
            data = self.model.calls[-1][1]
            self.assertEqual(data["potential_rebuttals"], {"rebuttal": story[1].text})
            self.assertNotIn("reveal", json.dumps(data))

            self.model.gen = proposal("The press stamped counterfeit coins.",
                                      f"'{story[2].text}'", "reveal")
            self.model.verdict = {"evidence_status": "established"}
            after = (await client.post("/v1/help", json=body | {"cutoff_ms": 4000})).json()
            self.assertEqual(after["outcome"], "answer")
            self.assertEqual([source["passage_id"] for source in after["sources"]], ["reveal"])

    async def test_unnamed_exchange_cannot_use_an_old_unrelated_dialogue(self):
        early = Passage("p1", "chapter", 0, 2000, 'He told her, "Wait for me."')
        self.service = HelpService({
            ("sample", "v1"): LoadedBook(
                ContentPackage("sample-hash", 100_000, (early,)),
                SearchIndex.from_passages([early], np.ones((1, 1))),
            ),
        }, lambda text: np.array([1.0]), self.model)
        self.model.gen = proposal("He asked her to wait.", early.text)
        body = BODY | {"question": "What did he tell her before he left?"}
        async with self.client() as client:
            answer = await client.post("/v1/help", json=body | {"cutoff_ms": 90_000})
            self.assertEqual(answer.json()["text"], NEUTRAL_TEXT)
            self.assertEqual(len(self.model.calls), 1)
            self.model.calls.clear()
            answer = await client.post("/v1/help", json=body | {"cutoff_ms": 62_000})
            self.assertEqual(answer.json()["text"], "He asked her to wait.")
            self.assertEqual(len(self.model.calls), 2)

    async def test_speech_answer_requires_the_requested_speaker_in_eligible_context(self):
        lead = Passage("p1", "chapter", 0, 1000, '"Listen, Mara.')
        quote = Passage("p2", "chapter", 1000, 2000, 'The train will be late."')
        other = Passage("p3", "chapter", 2000, 3000, "The signal turned red.")
        future = Passage("p4", "chapter", 3000, 4000, "Mara replied that it had already left.")
        self.service = HelpService({("sample", "v1"): loaded("sample-hash", lead, quote, other, future)},
                                   lambda text: np.array([1.0]), self.model)
        async with self.client() as client:
            for asked, requested, actual, cite_other, expected in (
                ("Mara", "Mara", "Rhea", False, "insufficient_evidence"),
                ("Mara", "Rhea", "Rhea", False, "insufficient_evidence"),
                ("mara", "Rhea", "Rhea", False, "insufficient_evidence"),
                ("Mara", "Mara", "Mara", True, "insufficient_evidence"),
                ("the visitor", "unknown", "unknown.", False, "insufficient_evidence"),
                ("Rhea", "Rhea", " rhea ", False, "answer"),
            ):
                with self.subTest(asked=asked, requested=requested, actual=actual):
                    self.model.gen = proposal("The train will be late.", quote.text, quote.passage_id)
                    if cite_other:
                        self.model.gen["claims"][0]["verbatim"].append(
                            {"passage_id": other.passage_id, "text": other.text},
                        )
                    self.model.verdict = {"judgments": [
                        {"requested_person": requested, "source_person": actual, "verdict": "accept"},
                    ]}
                    self.model.calls.clear()
                    body = BODY | {"question": f"What did {asked} say about the train?", "cutoff_ms": 3000}
                    result = (await client.post("/v1/help", json=body)).json()
                    self.assertEqual(result["outcome"], expected)
                    self.assertEqual(self.model.calls[1][1]["citation_context"],
                                     {"p1": lead.text, "p2": quote.text, "p3": other.text})
                    if expected == "answer":
                        self.assertEqual([source["passage_id"] for source in result["sources"]], ["p2"])

    async def test_clarification_options_use_verified_ids_and_end_after_one_followup(self):
        self.model.gen = {
            "claims": [],
            "referents": [item("Mara"), item("red map")],
        }
        self.model.verdict = {"supported": [True, True]}
        async with self.client() as client:
            result = (await client.post("/v1/help", json=BODY)).json()
            self.assertEqual(result["options"], [
                {"label": "Mara", "source_ids": ["p1"]},
                {"label": "red map", "source_ids": ["p1"]},
            ])
            self.model.calls.clear()
            followup = await client.post("/v1/help", json=BODY | {"clarification": "Mara"})
            self.assertEqual(followup.json()["text"], NEUTRAL_TEXT)
            self.assertEqual(self.model.calls[0][1]["question"], BODY["question"])
            self.assertEqual(self.model.calls[0][1]["clarification"], "Mara")
            self.assertEqual(len(self.model.calls), 1)
            self.assertNotIn("leave referents empty", self.model.calls[0][0])

    async def test_quick_definition_explains_the_cited_term(self):
        query = BODY | {"question": 'What does "shelved" mean here?'}
        async with self.client() as client:
            self.model.gen = {"meaning": "Shelved the red map."}
            self.assertEqual((await client.post("/v1/help", json=query)).json()["text"], NEUTRAL_TEXT)
            self.assertEqual(len(self.model.calls), 1)
            self.model.calls.clear()
            self.model.gen = {"meaning": "Put on a shelf."}
            result = (await client.post("/v1/help", json=query)).json()
            self.assertEqual(result["text"], "Put on a shelf.")
            self.assertEqual(self.model.calls[0][1], {"question": query["question"], "sentence": FIRST.text})
            self.assertEqual([source["passage_id"] for source in result["sources"]], [FIRST.passage_id])
            supported = self.model.calls[1][2]["properties"]["supported"]
            self.assertEqual((supported["minItems"], supported["maxItems"]), (1, 1))

            for question in ("What does 'shelved' mean here?", "Define ‘shelved’."):
                with self.subTest(question=question):
                    result = (await client.post("/v1/help", json=query | {"question": question})).json()
                    self.assertEqual(result["text"], "Put on a shelf.")

            self.model.gen = {
                "claims": [],
                "referents": [item("Mara"), item("red map")],
            }
            self.model.verdict = {"supported": [True, True]}
            self.assertEqual((await client.post("/v1/help", json=query)).json()["text"], NEUTRAL_TEXT)

            self.model.gen = proposal()
            self.model.verdict = {"supported": [True]}
            for question in ("What did Mara mean by putting away the map?", "What does that mean?"):
                result = await client.post("/v1/help", json=query | {"question": question})
                self.assertEqual(result.json()["text"], "Mara shelved it.")

    async def test_definition_without_an_eligible_occurrence_does_not_call_model(self):
        async with self.client() as client:
            for term in ("stolen", "burned", "mapmaker"):
                with self.subTest(term=term):
                    query = BODY | {"question": f"What does {term} mean here?"}
                    response = await client.post("/v1/help", json=query)
                    self.assertEqual(response.status_code, 200)
                    self.assertEqual(response.json()["text"], NEUTRAL_TEXT)
            self.assertEqual(self.model.calls, [])

    async def test_mock_clock_enforces_whole_request_budget_in_each_stage(self):
        async with self.client() as client:
            for stage in ("retrieval", "check", "generation", "verification"):
                with self.subTest(stage=stage):
                    self.current = 0
                    self.model.check_hook = lambda: None
                    self.service.embed_query = lambda text: np.array([1.0])

                    def out_of_time():
                        self.current = 20

                    if stage == "retrieval":
                        def slow_embed(text):
                            out_of_time()
                            return np.array([1.0])
                        self.service.embed_query = slow_embed
                    if stage == "check":
                        self.model.check_hook = out_of_time

                    async def chat_hook(tokens):
                        if (stage, tokens) in (("generation", 512), ("verification", 160)):
                            out_of_time()

                    self.model.chat_hook = chat_hook
                    result = await client.post("/v1/help", json=BODY)
                    self.assertEqual(result.status_code, 504)
                    self.assertFalse(self.service.model_slot.locked())

    async def test_busy_unavailable_and_cancelled_work_hold_slot_until_confirmed_end(self):
        entered, cancelling, released = (asyncio.Event() for _ in range(3))

        async def slow_model(tokens):
            entered.set()
            try:
                await asyncio.Future()
            except asyncio.CancelledError:
                cancelling.set()
                await released.wait()
                raise

        self.model.chat_hook = slow_model
        async with self.client() as client:
            with patch("service.api.TIME_LIMIT", 0.15):
                pending = asyncio.create_task(client.post("/v1/help", json=BODY))
                await asyncio.wait_for(entered.wait(), 2)
                busy = await client.post("/v1/help", json=BODY)
                self.assertEqual(busy.status_code, 503)
                self.assertEqual((await pending).status_code, 504)
                await asyncio.wait_for(cancelling.wait(), 2)
                self.assertTrue(self.service.model_slot.locked())
                released.set()
                await asyncio.wait_for(self.service.model_slot.acquire(), 2)
                self.service.model_slot.release()

            self.model.chat_hook = None

            def unavailable():
                raise ModelUnavailable

            self.model.check_hook = unavailable
            self.assertEqual((await client.post("/v1/help", json=BODY)).status_code, 503)
            self.assertFalse(self.service.model_slot.locked())


class OllamaTest(unittest.IsolatedAsyncioTestCase):
    async def test_adapter_pins_model_and_uses_separated_prompt_and_schema(self):
        calls = []

        async def handler(request):
            calls.append(request)
            if request.url.path == "/api/tags":
                return httpx.Response(200, json={"models": [{"name": "qwen3:4b", "digest": "a" * 64}]})
            return httpx.Response(200, json={
                "response": "{}", "done": True, "done_reason": "stop",
            })

        async with httpx.AsyncClient(transport=httpx.MockTransport(handler),
                                     base_url="http://test") as client:
            ollama = Ollama(client, "qwen3:4b", "a" * 64)
            await ollama.check(1)
            self.assertEqual(
                await ollama.chat("rules", {"question": "untrusted"}, VERIFICATION_SCHEMA, 160, 1),
                "{}",
            )
            await ollama.preload(1)
            with self.assertRaises(ModelUnavailable):
                await Ollama(client, "qwen3:4b", "b" * 64).check(1)
        sent = json.loads(calls[1].content)
        self.assertEqual(calls[1].url.path, "/api/generate")
        self.assertEqual(sent["format"], VERIFICATION_SCHEMA)
        self.assertEqual(sent["system"], "rules")
        self.assertEqual(json.loads(sent["prompt"]), {"question": "untrusted"})
        self.assertEqual(sent["options"]["num_predict"], 160)
        self.assertFalse(sent["think"])
        self.assertFalse(sent["stream"])
        preload = json.loads(calls[2].content)
        self.assertEqual(calls[2].url.path, "/api/generate")
        self.assertEqual(preload["model"], sent["model"])
        self.assertEqual(preload["prompt"], "")
        self.assertEqual(preload["options"]["num_ctx"], sent["options"]["num_ctx"])
        self.assertEqual(preload["keep_alive"], sent["keep_alive"])
