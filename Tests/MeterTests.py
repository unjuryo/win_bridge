"""Offline regression tests. All timestamps below are synthetic unit-test inputs."""
import ast
import hashlib
import io
import json
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, main
from unittest.mock import Mock, patch

root = Path(__file__).resolve().parents[1] / 'windows' / 'FrameHUD'
sys.path.insert(0, str(root))
from meter import Meter
with patch('ctypes.windll', create=True):
    import capture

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


class CollectorTests(TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.log = Path(tmp.name) / 'collector.jsonl'
        self.counter = Mock(return_value=1000)
        self.etw = Mock(return_value=(0, (0, 0)))
        self.launch = Mock(side_effect=self.new_process)
        process_api = Mock(Popen=self.launch, SubprocessError=capture.sp.SubprocessError)
        workers = Mock()
        workers.Thread.side_effect = lambda **kwargs: Mock(**{'is_alive.return_value': True})
        stub = Path(__file__)
        fixture = patch.multiple(capture, BASE=self.log.parent, PM=stub,
            EXPECTED=hashlib.sha256(stub.read_bytes()).hexdigest(),
            FREQ=1000, counter=self.counter, control_session=self.etw,
            sp=process_api, threading=workers)
        fixture.start()
        self.addCleanup(fixture.stop)
        self.source = capture.Source()

    def new_process(self, *args, **kwargs):
        proc = Mock(pid=1000 + self.launch.call_count, returncode=None)
        proc.poll.side_effect = lambda: proc.returncode
        return proc

    def test_same_target_recovers_without_stale_readings(self):
        s = self.source
        s.ensure(123, 1)
        first = s.proc
        session = s.session
        # A healthy process with no Presents must not trigger retries.
        s.ensure(123, 60)
        self.assertIs(s.proc, first)
        for t in range(1000, 2001, 10):
            s.meter.push(123, 10, t)
        self.counter.return_value = 2000
        self.assertEqual(s.read(10).low, 100)
        capture.drain_errors(io.StringIO('x' * 4096 + 'reason'), s.stderr)
        first.returncode = 17
        s.ensure(123, 61)
        self.assertIsNone(s.read(10))
        self.etw.assert_called_once_with(session, capture.STOP)
        s.ensure(123, 61.4)
        self.assertIsNone(s.proc)
        s.ensure(123, 61.5)
        self.assertEqual(self.launch.call_count, 2)
        self.assertNotEqual(s.session, session)
        self.assertIsNone(s.read(10))
        for t in range(2000, 2500, 5):
            s.meter.push(123, 10, t)
        self.counter.return_value = 2500
        self.assertIsNone(s.read(10).low)
        self.assertEqual(json.loads(self.log.read_text('utf8'))['event'], 'failure')
        s.meter.push(123, 10, 2500)
        r = s.read(10)
        self.assertEqual((r.avg, r.low), (200, 200))
        records = [json.loads(line) for line in self.log.read_text('utf8').splitlines()]
        self.assertEqual([r['event'] for r in records], ['failure', 'recovered'])
        failure, recovery = records
        self.assertEqual(failure['exit_code'], 17)
        self.assertEqual(failure['stderr'], 'x' * 2042 + 'reason')
        self.assertEqual(recovery['target_pid'], 123)
        self.assertEqual(recovery['intervals'], 100)

    def test_reader_failure_with_live_process(self):
        s = self.source
        s.ensure(123, 1)
        old = s.proc
        s.thread.is_alive.return_value = False
        s.ensure(123, 2)
        self.assertIsNone(s.proc)
        old.wait.assert_called_once()
        self.assertEqual(json.loads(self.log.read_text('utf8'))['reason'], 'reader')

    def test_start_failure_backs_off_until_focus_change_or_pause(self):
        s = self.source
        self.launch.side_effect = OSError('test launch failure')
        now = 1
        for n, delay in enumerate((.5, 1, 2, 4, 8, 16, 30, 30), 1):
            s.ensure(123, now)
            now += delay
            s.ensure(123, now - .1)
            self.assertEqual(self.launch.call_count, n)
        self.launch.side_effect = self.new_process
        s.ensure(456, now - .1)
        self.assertIsNotNone(s.proc)
        s.proc.returncode = 0
        s.ensure(456, now)
        self.assertIsNone(s.proc)
        s.stop()
        s.ensure(0, now + 60)
        self.assertIsNone(s.proc)
        self.assertEqual(s.pid, 0)


if __name__ == '__main__':
    main()
