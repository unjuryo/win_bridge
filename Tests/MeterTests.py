"""Offline regression tests. All timestamps below are synthetic unit-test inputs."""
import ast
import sys
from pathlib import Path
from unittest import TestCase, main

root = Path(__file__).resolve().parents[1] / 'windows' / 'FrameHUD'
sys.path.insert(0, str(root))
from meter import Meter

class MeterTests(TestCase):
    def test_swapchains_and_worst_percent(self):
        m = Meter(1000)
        m.reset(100)
        self.assertFalse(m.push(99, 10, 1000))
        for t in range(1000, 1500, 5):
            self.assertTrue(m.push(100, 10, t))
        for t in range(1000, 1500, 25):
            self.assertTrue(m.push(100, 20, t))
        steady = m.read(1500, 3)
        self.assertEqual(steady.avg, 200)
        self.assertIsNone(steady.low)
        self.assertFalse(m.push(100, 10, 1495))
        self.assertTrue(m.push(100, 10, 1515))
        updated = m.read(1520, 3)
        self.assertEqual(updated.chain, 10)
        self.assertEqual(updated.low, 50)
        self.assertAlmostEqual(updated.avg, 100000/515)
        self.assertIsNone(m.read(6000, 3))
        m.reset(200)
        self.assertIsNone(m.read(1515, 3))

    def test_host_files_parse(self):
        for path in root.glob('*.py*'):
            ast.parse(path.read_text(encoding='utf-8-sig'), filename=path.name)

if __name__ == '__main__':
    main()
