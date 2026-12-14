"""farm_ui.py: the console of the overnight farm (NAVFARM2). Stdlib only (tqdm is used when it can be imported and the output is a terminal).

One bar per worker (description: the worker and the map it has; postfix: the phase, the generation's own progress, the areas so far, the elapsed seconds) and ONE global bar at the bottom
("navmeshed": maps done of the total; postfix: shipped / not-shipped / skipped / failed counts, the downloader's state, the queue of ready maps, the free disk). When tqdm is missing or the
output is not a terminal (or `--bars plain` / `--no-bars`) a plain renderer prints one rate-limited line per update and, for every finished map, the line the tqdm-claude band parses:

    ##progress step=<done>/<total> label="navmeshed" ok=<shipped> fail=<failed>

Deterministic: no randomness, no model; the same events give the same lines. The renderers are driven by a clock and a writer that the tests replace.
"""
import sys
import threading
import time

LABEL = "navmeshed"
# where a phase starts on a worker's bar (0..100); the generation's own percentage fills 8..88
PHASE_BASE = {"waiting": 0, "merging": 2, "loading": 5, "generating": 8, "checking": 90, "saving": 96, "done": 100}
PHASES = tuple(PHASE_BASE)


def parse_job_progress(st):
    """The progress of a running `lua_job_status` answer -> {stage, sub, pct, cells, areas} or None. The farm job calls `job:progress(pct, 100, "<stage>|<sub-phase>|<cells>|<areas>")`.
    The bridge may give the progress as an object {done, total, msg} or as a text; both are read, nothing else is trusted."""
    p = st.get("progress") if isinstance(st, dict) else None

    if p is None:
        return None

    done = total = msg = None

    if isinstance(p, dict):
        done, total, msg = p.get("done"), p.get("total"), p.get("msg") if p.get("msg") is not None else p.get("message")
    elif isinstance(p, (list, tuple)) and len(p) >= 2:
        done, total, msg = p[0], p[1], p[2] if len(p) > 2 else None
    elif isinstance(p, str):
        msg = p

    out = {"stage": None, "sub": None, "pct": None, "cells": None, "areas": None}

    try:
        if done is not None and total:
            out["pct"] = max(0, min(100, int(round(100.0 * float(done) / float(total)))))
    except (TypeError, ValueError):
        pass

    if isinstance(msg, str) and msg:
        parts = msg.split("|")
        out["stage"] = parts[0] or None

        if len(parts) > 1:
            out["sub"] = parts[1] or None

        for k, i in (("cells", 2), ("areas", 3)):
            if len(parts) > i:
                try:
                    out[k] = int(parts[i])
                except ValueError:
                    pass

    return out if (out["pct"] is not None or out["stage"]) else None


def stage_phase(stage):
    """The job's own stage name -> the phase shown on the bar."""
    return {"generate": "generating", "checks": "checking", "lint": "checking", "save": "saving", "manifest": "saving"}.get(stage or "", "generating")


class NullUI:
    """Does nothing: the farm code calls the UI without asking whether there is one."""

    def worker(self, idx, **kw):
        pass

    def downloader(self, state, mid=None):
        pass

    def unzipping(self, n):
        pass

    def finished(self):
        pass

    def baseline(self):
        pass

    def start(self):
        pass

    def stop(self):
        pass

    def write(self, text):
        print(text, flush=True)

    quiet = False


class UIBase:
    """The state and the text of the bars; subclasses draw them."""

    quiet = False  # True when the bars already show what the periodic status line says

    def __init__(self, n_workers, total, counts_fn=None, ready_fn=None, free_fn=None, prefetch=0, clock=time.time, out=None, interval=1.0):
        self.n, self.total, self.prefetch = n_workers, total, prefetch
        self.counts_fn, self.ready_fn, self.free_fn = counts_fn or (lambda: {}), ready_fn or (lambda: 0), free_fn or (lambda: None)
        self.clock = clock
        self.out = out or sys.stdout
        self.interval = interval
        self.lock = threading.RLock()
        self.workers = {i: {"map": None, "phase": "waiting", "sub": None, "pct": 0, "areas": None, "cells": None, "since": clock(), "detail": None} for i in range(1, n_workers + 1)}
        self.dl = {"state": "starting", "id": None}
        self.unzip_busy = 0
        self.stopped = threading.Event()
        self.thread = None

    # -- events (any thread) -----------------------------------------------------------------------------------------------------------------------
    def worker(self, idx, **kw):
        with self.lock:
            w = self.workers.setdefault(idx, {"map": None, "phase": "waiting", "sub": None, "pct": 0, "areas": None, "cells": None, "since": self.clock(), "detail": None})

            if "map" in kw and kw["map"] != w["map"]:  # a new map: the clock and the progress restart
                w.update({"pct": 0, "areas": None, "cells": None, "sub": None, "since": self.clock(), "detail": None})

            for k, v in kw.items():
                if v is not None or k in ("map", "detail", "sub"):
                    w[k] = v

            if kw.get("phase") == "waiting":
                w.update({"pct": 0, "sub": None, "areas": None, "cells": None})

        self.changed()

    def downloader(self, state, mid=None):
        with self.lock:
            self.dl = {"state": state, "id": mid}

        self.changed()

    def unzipping(self, n):
        with self.lock:
            self.unzip_busy = n

    def finished(self):
        """A map reached a final state (done, skipped, failed)."""
        self.changed()

    def changed(self):
        pass

    def baseline(self):
        """Called once before the run: maps already final (an earlier run) are not 'finished now'."""

    # -- text --------------------------------------------------------------------------------------------------------------------------------------
    def elapsed(self, w):
        return max(0, int(self.clock() - w["since"]))

    def fill(self, w):
        """0..100: where the map stands on its bar."""
        base = PHASE_BASE.get(w["phase"], 0)

        if w["phase"] == "generating":
            return int(base + 0.8 * max(0, min(100, w["pct"] or 0)))

        return base

    def dl_text(self):
        d = self.dl
        s = d["state"]

        if s == "done":
            return "downloader finished"

        return "%s %s" % (s, d["id"]) if d["id"] and s == "downloading" else s

    def worker_row(self, idx):
        """(description, fill 0..100, postfix) of one worker's bar."""
        with self.lock:
            w = dict(self.workers[idx])
            dl = self.dl_text()
            finished = self.dl["state"] == "done"

        desc = "w%d %-24s" % (idx, (w["map"] or "-")[:24])
        ph = w["phase"]

        if ph == "waiting":
            if w["map"] is None and finished and not self.ready_fn():
                post = "idle (the list is finished)"
            else:
                post = "waiting on the downloader (%s, ready %d/%d)" % (dl, self.ready_fn(), self.prefetch) if not self.ready_fn() else "waiting"

            return desc, 0, post

        parts = [ph]

        if ph == "generating":
            if w["sub"]:
                parts[0] = "generating " + w["sub"]

            parts[0] += " %3d%%" % (w["pct"] or 0)

        if w["areas"]:
            parts.append("%d areas" % w["areas"])
        elif w["cells"]:
            parts.append("%d cells" % w["cells"])

        parts.append("%ds" % self.elapsed(w))

        return desc, self.fill(w), " | ".join(parts)

    def counts(self):
        c = dict(self.counts_fn() or {})

        for k in ("shipped", "not_shipped", "skipped", "failed"):
            c.setdefault(k, 0)

        c["done"] = c["shipped"] + c["not_shipped"] + c["skipped"] + c["failed"]

        return c

    def global_row(self):
        """(description, done, total, postfix) of the global bar."""
        c = self.counts()
        free = self.free_fn()
        post = "shipped %d, not-shipped %d, skipped %d, failed %d | %s | ready %d/%d%s" % (c["shipped"], c["not_shipped"], c["skipped"], c["failed"], self.dl_text(), self.ready_fn(), self.prefetch,
                                                                                         (" | free %.1f GB" % free) if free is not None else "")

        return LABEL, c["done"], self.total, post

    def lines(self):
        """The whole console as text lines (what the plain renderer prints and what the tests read)."""
        out = []

        for i in sorted(self.workers):
            d, f, p = self.worker_row(i)
            out.append("%s %3d%% %s" % (d, f, p))

        d, n, t, p = self.global_row()
        out.append("%s: %d/%d %s" % (d, n, t, p))

        return out

    # -- life --------------------------------------------------------------------------------------------------------------------------------------
    def write(self, text):
        self.out.write(text + "\n")
        self.out.flush()

    def tick(self):
        pass

    def start(self):
        if self.thread is None:
            self.thread = threading.Thread(target=self._run, name="farm-ui", daemon=True)
            self.thread.start()

    def _run(self):
        while not self.stopped.wait(self.interval):
            try:
                self.tick()
            except Exception:  # a drawing problem never stops the farm
                pass

    def stop(self):
        self.stopped.set()

        if self.thread:
            self.thread.join(5)

        try:
            self.tick()
        except Exception:
            pass


class PlainUI(UIBase):
    """One line per update, rate-limited, plus the `##progress` line of every finished map. Works on a pipe, a file and a terminal that cannot move the cursor."""

    def __init__(self, *a, min_interval=15.0, global_interval=60.0, **kw):
        UIBase.__init__(self, *a, **kw)
        self.min_interval, self.global_interval = min_interval, global_interval
        self.last = {}  # idx -> (text, time, phase, map)
        self.last_global = (None, -1e18)
        self.last_done = None

    def tick(self):
        now = self.clock()

        with self.lock:
            for i in sorted(self.workers):
                d, f, p = self.worker_row(i)
                w = self.workers[i]
                text = "%s %3d%% %s" % (d, f, p)
                prev = self.last.get(i)
                key = (w["phase"], w["map"])

                if prev is None and w["map"] is None and w["phase"] == "waiting":
                    self.last[i] = (text, now - self.min_interval, key)

                    continue

                if prev is None or (key != prev[2]) or (text != prev[0] and now - prev[1] >= self.min_interval):
                    if prev is None or text != prev[0]:
                        self.write("[farm] " + text)

                    self.last[i] = (text, now, key)

            d, n, t, p = self.global_row()
            gtext = "%s: %d/%d %s" % (d, n, t, p)

            if now - self.last_global[1] >= self.global_interval:
                self.write("[farm] " + gtext)
                self.last_global = (gtext, now)

    def baseline(self):
        self.last_done = self.counts()["done"]

    def finished(self):
        c = self.counts()

        with self.lock:
            if self.last_done is None:
                self.last_done = 0

            while self.last_done < c["done"]:  # one line per finished map, even when two end between two looks
                self.last_done += 1
                self.write('##progress step=%d/%d label="%s" ok=%d fail=%d' % (self.last_done, self.total, LABEL, c["shipped"], c["failed"]))

            self.last_global = (None, -1e18)  # the next tick prints the global line too


class TqdmUI(UIBase):
    """The real bars: position i-1 for worker i, the global bar under them. tqdm owns the screen (positions, refresh, clearing); the line itself is drawn here (`bar_format` is only
    `{desc}`) because tqdm puts ', ' in front of a postfix and the rows are aligned text."""

    WIDTH = 18

    def __init__(self, *a, tqdm_mod=None, **kw):
        UIBase.__init__(self, *a, **kw)
        self.tq = tqdm_mod
        self.bars = {}

        for i in sorted(self.workers):
            self.bars[i] = self.tq.tqdm(total=100, position=i - 1, desc="w%d" % i, file=self.out, bar_format="{desc}", leave=True, mininterval=0, dynamic_ncols=False, ncols=None)

        self.gbar = self.tq.tqdm(total=max(1, self.total), position=len(self.workers), desc=LABEL, unit="map", file=self.out, leave=True, mininterval=0, dynamic_ncols=False, bar_format="{desc}")
        self.quiet = True

    def write(self, text):
        self.tq.tqdm.write(text, file=self.out)

    def drawn(self, frac):
        k = int(round(self.WIDTH * max(0.0, min(1.0, frac))))

        return "#" * k + " " * (self.WIDTH - k)

    def tick(self):
        with self.lock:
            for i, b in self.bars.items():
                d, f, p = self.worker_row(i)
                b.n = f
                b.set_description_str("%s %3d%%|%s| %s" % (d, f, self.drawn(f / 100.0), p), refresh=False)
                b.refresh()

            d, n, t, p = self.global_row()
            self.gbar.n = n
            self.gbar.total = max(1, t)
            self.gbar.set_description_str("%s: %d/%d |%s| %s" % (d, n, t, self.drawn(n / float(max(1, t))), p), refresh=False)
            self.gbar.refresh()

    def finished(self):
        try:
            self.tick()
        except Exception:
            pass

    def stop(self):
        UIBase.stop(self)

        for b in list(self.bars.values()) + [self.gbar]:
            b.close()


def make_ui(mode, n_workers, total, out=None, **kw):
    """mode: 'auto' (tqdm when it can be imported and `out` is a terminal, else plain), 'tqdm' (forced), 'plain'. Returns (ui, mode_used, why)."""
    out = out or sys.stdout
    tq = None

    if mode in ("auto", "tqdm"):
        try:
            import tqdm as tq  # noqa: F811
        except ImportError:
            tq = None

    if mode == "plain":
        return PlainUI(n_workers, total, out=out, **kw), "plain", "--no-bars / --bars plain"

    if tq is None:
        return PlainUI(n_workers, total, out=out, **kw), "plain", "tqdm is not installed"

    if mode == "auto" and not (hasattr(out, "isatty") and out.isatty()):
        return PlainUI(n_workers, total, out=out, **kw), "plain", "the output is not a terminal"

    return TqdmUI(n_workers, total, out=out, tqdm_mod=tq, **kw), "tqdm", "tqdm %s" % getattr(tq, "__version__", "?")
