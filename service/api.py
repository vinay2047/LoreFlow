"""Private, stateless FastAPI service for audiobook help."""

import asyncio
import json
import logging
import os
import re
import time
from contextlib import asynccontextmanager, suppress
from dataclasses import replace
from pathlib import Path

import httpx
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse

from service.answers import (
    FACT_VERIFICATION_PROMPT, FACT_VERIFICATION_SCHEMA,
    SINGLE_SOURCE_DEFINITION_SCHEMA, InvalidAnswer, cited_addressees, definition_pattern,
    definition_term, fact_verification_input, generation_plan, is_relationship_question, named_speaker,
    needs_fact_check, needs_speaker_check, read_proposal, read_single_source_definition, response,
    response_identity, single_source_definition_prompt,
    verification_input, verification_policy,
    verify_fact, verify_verdict,
)
from service.content import Encoder, load_library
from service.gemini import BASE_URL as GEMINI_BASE_URL, MODEL as GEMINI_MODEL, Gemini, VoiceAction
from service.graph import load_character_graphs
from service.help_contract import (
    QUESTION, SAVE_CURRENT, SEEK_RELATIVE, HelpRequestError, book_title_key, detect_response_language, parse_help_request, question_book_scopes,
)
from service.ollama import ModelUnavailable, Ollama
from service.recap import load_reviewed_recaps, reviewed_points
from service.retrieval import is_broad_question, select_evidence

LOG = logging.getLogger("loreflow.help")
MAX_BODY = 16_384
SAFE_ID = re.compile(r"[A-Za-z0-9_-]{1,100}\Z")
TIME_LIMIT = 20.0


class Deadline:
    def __init__(self, clock, seconds):
        self.clock = clock
        self.start = clock()
        self.end = self.start + seconds

    def remaining(self):
        remaining = self.end - self.clock()
        if remaining <= 0:
            raise TimeoutError
        return remaining


class HelpService:
    def __init__(self, library, embed_query, model, *, reviewed_recaps=None, graphs=None, clock=time.monotonic):
        self.library = library
        self.packages = {identity: loaded.package for identity, loaded in library.items()}
        self.book_ids_by_title: dict[str, set[str]] = {}
        for (book_id, _), loaded in library.items():
            if title := book_title_key(loaded.title):
                self.book_ids_by_title.setdefault(title, set()).add(book_id)
        self.embed_query = embed_query
        self.model = model
        self.reviewed_recaps = reviewed_recaps if reviewed_recaps is not None else {}
        self.graphs = graphs if graphs is not None else {}
        self.clock = clock
        self.model_slot = asyncio.Lock()
        self.retrieval_work = None

    def _scopes_other_book(self, question, book_id):
        for title in question_book_scopes(question):
            if scoped_books := self.book_ids_by_title.get(title):
                return book_id not in scoped_books
        return False

    async def answer(self, body, deadline, timings):
        deadline.remaining()
        request = parse_help_request(body, self.packages)
        if self._scopes_other_book(request.question, request.book_id):
            result = response(request)
            if request.voice:
                result["resolved_mode"] = QUESTION
            return result
        book = request.book_id, request.package_version
        loaded = self.library[book]
        if request.voice:
            action = VoiceAction(QUESTION)
            if isinstance(self.model, Gemini):
                if self.model_slot.locked():
                    raise ModelUnavailable("Model busy")
                started = self.clock()
                try:
                    async with self.model_slot:
                        action = await self.model.voice_action(request.question, loaded.title, deadline.remaining())
                finally:
                    timings["voice_routing_ms"] = _elapsed(self.clock, started)
            if action.mode in (SEEK_RELATIVE, SAVE_CURRENT):
                result = response_identity(request) | {"resolved_mode": action.mode, "outcome": "command"}
                if action.seek_seconds is not None:
                    result["seek_seconds"] = action.seek_seconds
                return result
            if action.question and self._scopes_other_book(action.question, request.book_id):
                return response(request) | {"resolved_mode": QUESTION}
            question = (action.question or request.question) if action.mode == QUESTION else None
            lang = request.response_language
            if lang == "en" and question:
                lang = detect_response_language(question) or "en"
            request = replace(request, mode=action.mode, question=question, response_language=lang)
            result = await self._answer(request, loaded, deadline, timings)
            result["resolved_mode"] = action.mode
            if action.save_to_notebook:
                result["save_to_notebook"] = True
                if action.question is not None:
                    result["question"] = action.question
            return result
        return await self._answer(request, loaded, deadline, timings)

    async def _answer(self, request, loaded, deadline, timings):
        deadline.remaining()
        book = request.book_id, request.package_version
        if request.mode != QUESTION and book in self.reviewed_recaps:
            points = reviewed_points(self.reviewed_recaps[book], request)
            if points:
                timings["reviewed_points"] = len(points)
                return response(request, "answer", points)
        started = self.clock()
        if self.retrieval_work and not self.retrieval_work.done():
            raise ModelUnavailable("Retrieval busy")
        self.retrieval_work = asyncio.create_task(
            asyncio.to_thread(
                select_evidence, request, loaded.index, self.embed_query,
                graph=self.graphs.get(book),
            ),
        )
        self.retrieval_work.add_done_callback(_consume_task)
        evidence = await asyncio.shield(self.retrieval_work)
        timings["retrieval_ms"] = _elapsed(self.clock, started)
        timings["evidence_count"] = len(evidence)
        deadline.remaining()
        if not evidence:
            return response(request)
        term = definition_term(request)
        definition_source = None
        if term:
            pattern = definition_pattern(term)
            matches = tuple(passage for passage in evidence if pattern.search(passage.text))
            if not matches:
                return response(request)
            if len(matches) == 1:
                definition_source, = matches
        plan = None if definition_source else generation_plan(request, evidence)
        if plan is None and definition_source is None:
            return response(request)
        if self.model_slot.locked():
            raise ModelUnavailable("Model busy")

        try:
            async with self.model_slot:
                correction_evidence = None
                started = self.clock()
                try:
                    await self.model.check(deadline.remaining())
                    if definition_source:
                        proposal = await self.model.chat(
                            single_source_definition_prompt(request),
                            {"question": request.question, "sentence": definition_source.text},
                            SINGLE_SOURCE_DEFINITION_SCHEMA, 90, deadline.remaining(),
                        )
                    else:
                        assert plan is not None
                        prompt, schema, data, correction_evidence = plan
                        proposal = await self.model.chat(
                            prompt, data, schema, 512, deadline.remaining(),
                        )
                finally:
                    timings["generation_ms"] = _elapsed(self.clock, started)
                deadline.remaining()
                if definition_source:
                    evidence = (definition_source,)
                    outcome, items = read_single_source_definition(proposal, request, definition_source)
                else:
                    outcome, items = read_proposal(proposal, request, evidence)
                timings["proposal"] = outcome
                if not items:
                    return response(request)
                if outcome == "answer" and correction_evidence:
                    markers, context = correction_evidence
                    cited = {source.passage_id for item in items for source in item.sources}
                    if markers.isdisjoint(cited) or not cited <= context:
                        return response(request)
                check_speaker = needs_speaker_check(request, outcome)
                check_fact = not check_speaker and needs_fact_check(request, outcome)
                started = self.clock()
                try:
                    if check_fact:
                        prompt, schema = FACT_VERIFICATION_PROMPT, FACT_VERIFICATION_SCHEMA
                        data = fact_verification_input(request, loaded.index, items)
                    else:
                        prompt, schema = verification_policy(
                            len(items), check_speaker=check_speaker,
                            check_direct_answer=(request.mode == QUESTION and outcome == "answer"
                                                 and not term and not is_broad_question(request.question)
                                                 and not is_relationship_question(request)),
                            response_language=request.response_language,
                        )
                        data = verification_input(request, evidence, outcome, items,
                                                  check_speaker=check_speaker)
                    verdict = await self.model.chat(prompt, data, schema, 160, deadline.remaining())
                finally:
                    timings["verification_ms"] = _elapsed(self.clock, started)
                deadline.remaining()
                addressees = cited_addressees(request, items) if check_speaker else ()
                named = named_speaker(request) if check_speaker else None
                supported = verify_fact(verdict) if check_fact else verify_verdict(
                    verdict, len(items), check_speaker=check_speaker, addressees=addressees, named=named,
                )
                if supported:
                    timings["verification"] = "supported"
                    return response(request, outcome, items)
                timings["verification"] = "unsupported"
        except InvalidAnswer:
            deadline.remaining()
            stage = "verification" if "proposal" in timings else "proposal"
            timings[stage] = "invalid"
        return response(request)


def _elapsed(clock, start):
    return round((clock() - start) * 1000)


def _consume_task(task):
    with suppress(asyncio.CancelledError):
        task.exception()


async def _disconnected(request: Request):
    while not await request.is_disconnected():
        await asyncio.sleep(0.05)


async def _read_body(request):
    data = bytearray()
    async for chunk in request.stream():
        if len(data) + len(chunk) > MAX_BODY:
            raise HelpRequestError(422, "Request too large")
        data.extend(chunk)
    try:
        decoded = json.loads(data)
        json.dumps(decoded, ensure_ascii=False).encode("utf-8")
        return decoded
    except (ValueError, RecursionError):
        raise HelpRequestError(422, "Invalid JSON") from None


@asynccontextmanager
async def configured_model():
    provider = os.environ.get("LOREFLOW_MODEL_PROVIDER", "ollama")
    if provider == "gemini":
        key = os.environ.get("GEMINI_API_KEY", "").strip()
        if not key:
            raise ValueError("GEMINI_API_KEY is required for the Gemini experiment")
        gemini_model = os.environ.get("LOREFLOW_GEMINI_MODEL", GEMINI_MODEL).strip() or GEMINI_MODEL
        fallback_raw = os.environ.get(
            "LOREFLOW_GEMINI_FALLBACK_MODELS",
            "gemini-3.1-flash-lite,gemini-2.5-flash-lite",
        )
        fallback_models = tuple(part.strip() for part in fallback_raw.split(",") if part.strip())
        async with httpx.AsyncClient(base_url=GEMINI_BASE_URL, headers={"x-goog-api-key": key},
                                     trust_env=False) as client:
            yield Gemini(client, model=gemini_model, fallback_models=fallback_models)
        return
    if provider != "ollama":
        raise ValueError("LOREFLOW_MODEL_PROVIDER must be ollama or gemini")

    model_name = os.environ.get("LOREFLOW_OLLAMA_MODEL", "qwen3:4b")
    model_digest = os.environ["LOREFLOW_OLLAMA_DIGEST"]
    if not re.fullmatch(r"[0-9a-f]{64}", model_digest):
        raise ValueError("LOREFLOW_OLLAMA_DIGEST must be an exact model digest")
    async with httpx.AsyncClient(base_url="http://127.0.0.1:11434", trust_env=False) as client:
        model = Ollama(client, model_name, model_digest)
        try:
            await model.check(2)
            await model.preload(15)
        except (ModelUnavailable, TimeoutError):
            LOG.info("Local model preload unavailable")
        yield model


def create_app(service=None):
    @asynccontextmanager
    async def lifespan(app):
        if service is not None:
            app.state.help_service = service
            yield
            return
        revision = os.environ["LOREFLOW_ENCODER_REVISION"]
        library = load_library(Path(os.environ["LOREFLOW_PACKAGE_ROOT"]), revision)
        default_recaps = Path(__file__).resolve().parent.parent / "content" / "recaps"
        reviewed_recaps = load_reviewed_recaps(Path(os.environ.get("LOREFLOW_RECAP_ROOT", default_recaps)), library)
        default_graphs = Path(__file__).resolve().parent.parent / "content" / "graphs"
        graphs = load_character_graphs(Path(os.environ.get("LOREFLOW_GRAPH_ROOT", default_graphs)), library)
        encoder = Encoder(revision, local_files_only=True)
        async with configured_model() as model:
            app.state.help_service = HelpService(library, encoder.query, model,
                                                 reviewed_recaps=reviewed_recaps, graphs=graphs)
            yield

    app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
    if service is not None:
        app.state.help_service = service

    @app.get("/v1/graph/{book_id}/{package_version}")
    async def graph_endpoint(request: Request, book_id: str, package_version: str, cutoff_ms: int):
        service_obj = request.app.state.help_service
        identity = (book_id, package_version)
        loaded = service_obj.library.get(identity)
        if loaded is None:
            return JSONResponse({"detail": "Content package not found"}, status_code=409)
        if cutoff_ms < 0 or cutoff_ms > loaded.package.duration_ms:
            return JSONResponse({"detail": "Invalid cutoff_ms"}, status_code=422)
        graph = service_obj.graphs.get(identity)
        snapshot = graph.snapshot_json(cutoff_ms) if graph is not None else {"nodes": [], "edges": []}
        return JSONResponse({
            "book_id": book_id,
            "package_version": package_version,
            "manifest_fingerprint": loaded.package.manifest_fingerprint,
            "cutoff_ms": cutoff_ms,
            **snapshot,
        })

    @app.post("/v1/help")
    async def help_endpoint(request: Request):
        worker = request.app.state.help_service
        deadline = Deadline(worker.clock, TIME_LIMIT)
        timings = {}
        body = None
        task = disconnected = None
        status = 500
        outcome = "error"
        try:
            async with asyncio.timeout(deadline.remaining()):
                body = await _read_body(request)
            task = asyncio.create_task(worker.answer(body, deadline, timings))
            task.add_done_callback(_consume_task)
            disconnected = asyncio.create_task(_disconnected(request))
            disconnected.add_done_callback(_consume_task)
            done, _ = await asyncio.wait(
                (task, disconnected), timeout=deadline.remaining(),
                return_when=asyncio.FIRST_COMPLETED,
            )
            if disconnected in done:
                status = 499
                return JSONResponse({"detail": "Request disconnected"}, status_code=status)
            if task not in done:
                raise TimeoutError
            result = task.result()
            deadline.remaining()
            reply = JSONResponse(result)
            status, outcome = 200, result["outcome"]
            return reply
        except HelpRequestError as error:
            status = error.status
            return JSONResponse({"detail": str(error)}, status_code=status)
        except ModelUnavailable:
            status = 503
            return JSONResponse({"detail": "Help is busy or unavailable"}, status_code=status)
        except TimeoutError:
            status = 504
            return JSONResponse({"detail": "Help request timed out"}, status_code=status)
        except Exception:
            status = 500
            return JSONResponse({"detail": "Help could not be completed"}, status_code=status)
        finally:
            for pending in (task, disconnected):
                if pending and not pending.done():
                    pending.cancel()
            request_id = body.get("request_id") if isinstance(body, dict) else None
            safe_id = request_id if isinstance(request_id, str) and SAFE_ID.fullmatch(request_id) else "-"
            identity = (body.get("book_id"), body.get("package_version")) if isinstance(body, dict) else None
            version = identity[1] if identity and all(isinstance(part, str) for part in identity) and identity in worker.library else "-"
            LOG.info("request_id=%s package_version=%s model=%s status=%s outcome=%s elapsed_ms=%s stages=%s",
                     safe_id, version, getattr(worker.model, "revision", "-"), status, outcome,
                     _elapsed(worker.clock, deadline.start), timings)

    return app
