"""Frame times in host ticks. No screen timestamps and no mixing of swap chains."""
from collections import deque
from dataclasses import dataclass
from threading import Lock

@dataclass(frozen=True)
class Reading:
    pid: int
    chain: int
    first: int
    last: int
    n: int
    avg: float
    low: float | None
    age: float

class Meter:
    def __init__(self, freq):
        self.freq = freq
        self.lock = Lock()
        self.reset(0)

    def reset(self, pid):
        with self.lock:
            self.pid = pid
            self.chains = {}
            self.primary = None
            self.ignored = 0

    def push(self, pid, chain, tick):
        with self.lock:
            if pid != self.pid or not pid or not chain or tick <= 0:
                return False
            if chain not in self.chains:
                if len(self.chains) >= 32:
                    del self.chains[min(self.chains, key=lambda c:self.chains[c][-1])]
                self.chains[chain] = deque(maxlen=180000)
            q = self.chains[chain]
            if q and tick <= q[-1]:
                self.ignored += 1
                return False
            q.append(tick)
            while q[0] < tick - 61*self.freq:
                q.popleft()
            return True

    def read(self, now, seconds):
        with self.lock:
            best = 0
            pick = None
            recent = now - self.freq*2
            for key, q in self.chains.items():
                count = 0
                for t in reversed(q):
                    if t < recent:
                        break
                    count += 1
                if count > best or (count == best and key == self.primary):
                    pick, best = key, count
            if best < 2:
                return None
            self.primary = pick
            q = self.chains[pick]
            cutoff = q[-1] - self.freq*seconds
            stamps = []
            for t in reversed(q):
                if t < cutoff:
                    break
                stamps.append(t)
            pid = self.pid
        n = len(stamps)-1
        if n < 1:
            return None
        first, last = stamps[-1], stamps[0]
        avg = self.freq*n/(last-first)
        low = None
        if n >= 100:
            k = (n+99)//100
            slow = sorted((a-b for a,b in zip(stamps,stamps[1:])), reverse=True)[:k]
            low = self.freq*k/sum(slow)
        return Reading(pid, pick, first, last, n, avg, low, (now-last)*1000/self.freq)
