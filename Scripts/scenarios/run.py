"""Runs the scenarios that are named, or all of them, five at a time. What each one saw and did is in <temp folder>/gitgem-scenarios/<name>.txt."""
import sys, threading, time, traceback
from lab import App, Checks, OUT
import app, ask, branches, needs, others, promote, repo
SCENARIOS = {
    'commit': needs.commit, 'all': needs.everything, 'menus': needs.menus,
    'branches': branches.branches, 'local': branches.local, 'squash': branches.squash,
    'promote': promote.promote, 'run': promote.run, 'ask': ask.ask, 'tools': ask.tools,
    'repo': repo.repo, 'stash': repo.stash, 'unfinished': repo.unfinished,
    'settings': app.settings, 'undo': app.undo, 'app': app.app, 'folders': app.folders,
    'others': others.others, 'stress': others.stress
}
SECONDS = 180
free = threading.Semaphore(5)


def run(name):
    """What it found out, and how long it took."""
    with free:
        c, start = Checks(name), time.time()
        # Without the app, all that is left of it fails at once.
        limit = threading.Timer(SECONDS, lambda: (c.log.append('✗ it took too long'), end(c.log)))
        limit.start()
        try:
            SCENARIOS[name](c)
        except Exception as e:
            c.bad.append(f'{type(e).__name__}: {e}')
            c.log.append(traceback.format_exc())
        limit.cancel()
        end(c.log)
        with open(f'{OUT}/{name}.txt', 'w') as file:
            file.write('\n'.join(c.log) + '\n')
        summary = f"{'✘' if c.bad else '✔'} {name}: {c.good} good, {len(c.bad)} bad, {time.time() - start:.0f} s"
        print(summary, *(f'   ✗ {b[:400]}' for b in c.bad), sep='\n', flush=True)
        return not c.bad


def end(log=None):
    """Ends the apps of one scenario, or all."""
    for a in App.all:
        if (log is None or a.log is log) and a.p.poll() is None:
            a.p.kill()


if __name__ == '__main__':
    names, good = sys.argv[1:] or list(SCENARIOS), []
    unknown = [n for n in names if n not in SCENARIOS]
    if unknown:
        sys.exit(f"There is no {', '.join(unknown)}. There are: {', '.join(SCENARIOS)}")
    threads = [threading.Thread(target=lambda n=n: good.append(run(n)), daemon=True) for n in names]
    try:
        for t in threads:
            t.start()
        for t in threads:
            t.join()
    finally:
        end()
    sys.exit(not all(good))
