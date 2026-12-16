import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class ScraperTest(unittest.TestCase):
    def test_scheduler_without_version(self):
        scraper = Path(__file__).resolve().parents[1] / 'benchmark_scraper.py'
        with tempfile.TemporaryDirectory() as tmp:
            workdir = Path(tmp)
            runs = [('none', '', 1), ('simple', '', 3), ('simple', '', 5),
                    ('simple', '1.0', 7), ('none', '1.0', 9)]
            for i, (scheduler, version, seconds) in enumerate(runs):
                (workdir / f'benchie_{i}.log').write_text(
                    f'perf memcpy: {seconds}\nSystem: Kernel: 7.0.1\n'
                    f'\nSCX Scheduler: {scheduler}\n\nSCX Version: {version}\n'
                )

            subprocess.run([sys.executable, scraper], cwd=workdir, check=True,
                           env={**os.environ, 'MPLBACKEND': 'Agg'})
            results = json.loads(next(workdir.glob('test_results_*.json')).read_text())
            self.assertCountEqual(
                [(row['scx_scheduler'], row['scx_version'], row['metrics']['perf memcpy'])
                 for row in results],
                [('none', 'none', 1), ('simple', 'none', 4),
                 ('simple', '1.0', 7), ('none', '1.0', 9)],
            )
