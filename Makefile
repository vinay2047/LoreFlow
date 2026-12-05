SHELL := /bin/bash
.DEFAULT_GOAL := help

MODEL ?= gemini
ifeq ($(MODEL),gemini)
MODEL_PROVIDER := gemini
SETUP_MODEL_ARGS := --skip-ollama
else ifeq ($(MODEL),qwen)
MODEL_PROVIDER := ollama
else
$(error MODEL must be gemini or qwen)
endif

.PHONY: help setup build demo stop backend kokoro test check

help:
	@printf '%s\n' \
		'make setup    One-time Python/content/Kokoro/wake-model/APK setup' \
		'make build    Rebuild content packages and the Android debug APK' \
		'make demo     Start services and run Flutter on a connected Android device' \
		'make stop     Stop demo services and close the emulator' \
		'make backend  Run only the Gemini-backed FastAPI service' \
		'make kokoro   Run only the Kokoro speech worker in the foreground' \
		'make test     Run the Python and Flutter test suites' \
		'make check    Syntax-check the shell scripts' \
		'' \
		'Add MODEL=qwen to setup, demo, or backend to use local Qwen.'

setup:
	./scripts/setup.sh $(SETUP_MODEL_ARGS)

build:
	./scripts/build.sh

demo:
	LOREFLOW_MODEL_PROVIDER=$(MODEL_PROVIDER) ./scripts/demo.sh --device

stop:
	./scripts/stop-demo.sh

backend:
	LOREFLOW_MODEL_PROVIDER=$(MODEL_PROVIDER) ./scripts/backend.sh

kokoro:
	./scripts/kokoro.sh

test:
	.venv/bin/python -m unittest discover -s service/tests -v
	cd app && flutter pub get --enforce-lockfile && flutter test --no-pub

check:
	@for script in scripts/*.sh; do bash -n "$$script"; done
	@printf 'Shell scripts OK\n'
