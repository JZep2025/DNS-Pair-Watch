"""Local HTTP test for the DNS availability values; no Pi or DNS queries needed."""

import importlib.util
import json
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.request import urlopen


SPEC = importlib.util.spec_from_file_location(
    "dnspairwatch_server", Path(__file__).resolve().parents[1] / "src/bin/server.py"
)
SERVER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SERVER)


class AvailabilityTest(unittest.TestCase):
    NOW = 2_000_000_000

    def latest(self, samples):
        with tempfile.TemporaryDirectory() as root:
            csv = Path(root) / "data.csv"
            csv.write_text(
                "ts,temp,dns_ok\n"
                + "".join(f"{self.NOW + offset},,{ok}\n" for offset, ok in samples)
            )
            with patch.object(SERVER, "DATA", SERVER.TailCsv(csv, SERVER._data)):
                with patch.object(SERVER.time, "time", return_value=self.NOW):
                    with SERVER.Server(("127.0.0.1", 0), SERVER.Handler) as http:
                        http.tls = None
                        worker = threading.Thread(target=http.serve_forever)
                        worker.start()
                        try:
                            with urlopen(f"http://127.0.0.1:{http.server_port}/api/latest", timeout=2) as body:
                                return json.load(body)
                        finally:
                            http.shutdown()
                            worker.join()

    def test_expected_fields_and_sample_gaps(self):
        latest = self.latest([(-1320, 1), (-1200, 0), (-1080, 1), (-240, 1), (-120, 1)])
        # 120 seconds before DNS failed plus 240 seconds at the end; the gap
        # after -1080 has no telemetry and does not overlap the counted uptime.
        self.assertEqual(latest["dns_availability_pct"], {"24h": 0.42, "7d": 0.06, "30d": 0.01})
        self.assertTrue(latest["ok"])

    def test_clips_at_window_start_and_counts_stale_as_missing(self):
        latest = self.latest([(-86520, 1), (-86280, 0), (-600, 1)])
        self.assertEqual(latest["dns_availability_pct"], {"24h": 0.14, "7d": 0.04, "30d": 0.01})

    def test_empty_history_keeps_the_existing_null_response(self):
        self.assertIsNone(self.latest([]))


if __name__ == "__main__":
    unittest.main()
