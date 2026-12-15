import hashlib
import io
import sys
import tempfile
import unittest
import urllib.error
from email.message import Message
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import setup

CONTENT = b"pinned archive"
EXPECTED = {"sha256": hashlib.sha256(CONTENT).hexdigest()}


def http_error(code, retry_after=None):
    headers = Message()
    if retry_after is not None:
        headers["Retry-After"] = retry_after
    return urllib.error.HTTPError("https://example.test", code, "error", headers, None)


class DownloadTests(unittest.TestCase):
    def fetch(self, *responses):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "archive.tar.gz"
            with (
                mock.patch(
                    "setup.urllib.request.urlopen", side_effect=responses
                ) as opened,
                mock.patch("setup.time.sleep") as slept,
            ):
                error = None
                try:
                    setup.fetch_file("https://example.test", destination, EXPECTED)
                except (OSError, ValueError) as caught:
                    error = caught
            content = destination.read_bytes() if destination.exists() else None
        delays = [call.args[0] for call in slept.call_args_list]
        return content, error, opened.call_count, delays

    def test_rate_limit_and_server_errors_are_retried(self):
        content, error, attempts, delays = self.fetch(
            http_error(429), http_error(503), io.BytesIO(CONTENT)
        )
        self.assertIsNone(error)
        self.assertEqual(content, CONTENT)
        self.assertEqual((attempts, delays), (3, [5, 15]))

    def test_connection_errors_are_retried(self):
        content, error, _, _ = self.fetch(
            urllib.error.URLError("reset"), TimeoutError("slow"), io.BytesIO(CONTENT)
        )
        self.assertIsNone(error)
        self.assertEqual(content, CONTENT)

    def test_retry_after_is_respected_and_capped(self):
        _, _, _, delays = self.fetch(
            http_error(429, "60"), http_error(429, "9999"), io.BytesIO(CONTENT)
        )
        self.assertEqual(delays, [60, setup.MAX_RETRY_AFTER])

    def test_permanent_error_is_not_retried(self):
        content, error, attempts, delays = self.fetch(http_error(404))
        self.assertIsNone(content)
        self.assertEqual(error.code, 404)
        self.assertEqual((attempts, delays), (1, []))

    def test_the_last_error_is_raised_after_all_attempts(self):
        failures = [http_error(429) for _ in range(len(setup.RETRY_DELAYS) + 1)]
        content, error, attempts, _ = self.fetch(*failures)
        self.assertIsNone(content)
        self.assertEqual(error.code, 429)
        self.assertEqual(attempts, len(failures))

    def test_hash_mismatch_fails_without_a_retry(self):
        content, error, attempts, _ = self.fetch(io.BytesIO(b"tampered"))
        self.assertIsNone(content)
        self.assertIsInstance(error, ValueError)
        self.assertEqual(attempts, 1)

    def test_source_pin_matches_cmake(self):
        root = Path(setup.__file__).resolve().parents[2]
        cmake = (root / "packages/edge_one_core/CMakeLists.txt").read_text()
        self.assertIn(setup.PINS["llama_cpp_commit"], cmake)
        self.assertIn(setup.PINS["llama_archive_sha256"], cmake)
        self.assertIn(str(setup.ARCHIVE.relative_to(root)), cmake)


if __name__ == "__main__":
    unittest.main()
