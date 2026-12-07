"""Loopback Kokoro companion speech for the Android emulator demo."""

import argparse
import io
import json
import os
import signal
import threading
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np

HOST = "127.0.0.1"
PORT = 8002
VOICE = "bm_george"
MAX_BODY = 8192
MAX_TEXT = 1000
MAX_AUDIO = 1_500_000
PLAYBACK_CUE_MS = 800


def wav_bytes(samples, sample_rate):
    samples = np.asarray(samples)
    cue_frames = sample_rate * PLAYBACK_CUE_MS // 1000
    if (samples.ndim != 1 or not samples.size or (samples.size + cue_frames) * 2 + 44 > MAX_AUDIO
            or not np.isfinite(samples).all()):
        raise ValueError("Unexpected speech audio")
    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes()
    target = io.BytesIO()
    with wave.open(target, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(sample_rate)
        # An audible cue can wake an output route that sleeps through digital silence.
        seconds = np.arange(cue_frames) / sample_rate
        envelope = np.minimum(seconds / 0.08, 1) * np.clip((0.76 - seconds) / 0.35, 0, 1)
        cue = 1450 * envelope * (np.sin(2 * np.pi * 440 * seconds)
                                 + 0.2 * np.sin(2 * np.pi * 660 * seconds))
        wav.writeframesraw(cue.astype("<i2").tobytes())
        wav.writeframes(pcm)
    return target.getvalue()


class SpeechServer(ThreadingHTTPServer):
    def __init__(self, address, synthesize):
        super().__init__(address, SpeechRequest)
        self.synthesize = synthesize
        self.synthesis = threading.Lock()


class SpeechRequest(BaseHTTPRequestHandler):
    @staticmethod
    def _speech_object(pairs):
        if len(pairs) != 1 or pairs[0][0] != "text":
            raise ValueError
        return dict(pairs)

    def setup(self):
        self.request.settimeout(5)
        super().setup()

    def do_POST(self):
        try:
            self._speak()
        except OSError:
            # The client may leave the help turn during request or playback setup.
            self.close_connection = True

    def _speak(self):
        if self.path != "/v1/speech":
            self.send_error(404)
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= MAX_BODY or self.headers.get_content_type() != "application/json":
                raise ValueError
            payload = self.rfile.read(size)
            if len(payload) != size:
                raise ValueError
            body = json.loads(payload, object_pairs_hook=self._speech_object)
            text = body.get("text") if isinstance(body, dict) else None
            if not isinstance(text, str) or not 0 < len(text.strip()) <= MAX_TEXT:
                raise ValueError
            text = text.strip()
            text.encode("utf-8")
        except (ValueError, UnicodeError, RecursionError):
            self.send_error(400, "Invalid speech request")
            return
        if not self.server.synthesis.acquire(blocking=False):
            self.send_error(503, "Companion voice is busy")
            return
        try:
            audio = self.server.synthesize(text)
        except Exception:
            self.send_error(503, "Companion voice is unavailable")
            return
        finally:
            self.server.synthesis.release()
        self.send_response(200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(len(audio)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(audio)

    def log_message(self, format, *args):
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", help="Path to the Kokoro v1.0 ONNX weights")
    parser.add_argument("voices", help="Path to the Kokoro v1.0 voice presets")
    args = parser.parse_args()

    from kokoro_onnx import Kokoro

    kokoro = Kokoro(args.model, args.voices)

    def synthesize(text):
        samples, sample_rate = kokoro.create(text, voice=VOICE, speed=1.0, lang="en-gb")
        return wav_bytes(samples, sample_rate)

    synthesize("Story help is ready.")
    host = os.environ.get("LOREFLOW_BIND_HOST", HOST)
    with SpeechServer((host, PORT), synthesize) as server:
        def stop(signum, frame):
            # shutdown() must run outside the serve_forever() thread.
            threading.Thread(target=server.shutdown, daemon=True).start()

        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)
        print(f"Kokoro listening on http://{host}:{PORT}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
