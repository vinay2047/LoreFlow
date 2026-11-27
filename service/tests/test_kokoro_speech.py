import io
import struct
import threading
import unittest
import wave
from http.client import HTTPConnection

from service.kokoro_speech import SpeechServer, wav_bytes


class CompanionSpeechTest(unittest.TestCase):
    def setUp(self):
        self.spoken = []

        def synthesize(text):
            self.spoken.append(text)
            return wav_bytes([0.0, 0.1, -0.1], 24_000)

        self.server = SpeechServer(("127.0.0.1", 0), synthesize)
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def post(self, body):
        with_connection = HTTPConnection("127.0.0.1", self.server.server_port, timeout=2)
        try:
            with_connection.request("POST", "/v1/speech", body, {"Content-Type": "application/json"})
            response = with_connection.getresponse()
            return response.status, response.getheader("Content-Type"), response.read()
        finally:
            with_connection.close()

    def test_renders_and_returns_mono_pcm(self):
        code, kind, data = self.post(b'{"text":" A verified answer. "}')
        self.assertEqual((code, kind, self.spoken), (200, "audio/wav", ["A verified answer."]))
        with wave.open(io.BytesIO(data)) as audio:
            self.assertEqual((audio.getnchannels(), audio.getsampwidth(), audio.getframerate()), (1, 2, 24_000))
            self.assertEqual(audio.getnframes(), 19_203)
            cue = struct.unpack('<19200h', audio.readframes(19_200))
            self.assertGreater(max(abs(sample) for sample in cue[:2400]), 1000)
            self.assertFalse(any(cue[-960:]))
            self.assertEqual(audio.readframes(3), b'\x00\x00\xcc\x0c\x34\xf3')

    def test_rejects_invalid_input_and_skips_synthesis_when_busy(self):
        for body in (
            b'{"text":" "}', b'{"text":42}', b'{"text":"\\ud800"}', b'x' * 8193,
            b'{"text":"Checked.","extra":true}', b'{"text":"First.","text":"Second."}',
        ):
            with self.subTest(body_size=len(body)):
                self.assertEqual(self.post(body)[0], 400)
        with self.server.synthesis:
            self.assertEqual(self.post(b'{"text":"A verified answer."}')[0], 503)
        self.assertEqual(self.spoken, [])
