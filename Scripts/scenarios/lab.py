"""Drives the real app on throwaway repos and compares what it did with what git says."""
import json, os, queue, re, subprocess, sys, tempfile, threading, time, traceback
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.realpath(tempfile.gettempdir()) + '/gitgem-scenarios'
APP = os.environ.get('APP', HERE + '/../../DerivedData/Package/debug/GitgemDemo')


class Wrong(Exception):
    pass


class World:

    def __init__(self, name):
        self.path = f'{OUT}/{name}'
        subprocess.run([sys.executable, HERE + '/world.py', self.path], check=True, capture_output=True)
        self.home = self.path + '/home'
        self.projects = self.home + '/Projects'
        self.env = dict(HOME=self.home, PATH='/usr/bin:/bin', GIT_CONFIG_NOSYSTEM='1', LANG='en_US.UTF-8')

    def git(self, repo, *a, ok=True):
        p = subprocess.run(['git', *a], cwd=f'{self.projects}/{repo}', env=self.env, capture_output=True, text=True)
        if ok and p.returncode:
            raise Wrong(f'git {a} in {repo}: {p.stderr}')
        return p.stdout.rstrip('\n') if p.returncode == 0 else None

    def remote(self, name, *a, ok=True):
        p = subprocess.run(['git', *a], cwd=f'{self.path}/remotes/{name}.git', env=self.env, capture_output=True, text=True)
        if ok and p.returncode:
            raise Wrong(f'git {a} in remote {name}: {p.stderr}')
        return p.stdout.rstrip('\n') if p.returncode == 0 else None

    def titles(self, repo, ref='HEAD', n=5):
        return self.git(repo, 'log', '--format=%s', f'-{n}', ref).split('\n')

    def status(self, repo):
        return [l for l in (self.git(repo, 'status', '--porcelain', '-uall') or '').split('\n') if l]

    def write(self, path, text):
        os.makedirs(os.path.dirname(f'{self.projects}/{path}'), exist_ok=True)
        open(f'{self.projects}/{path}', 'w').write(text)

    def read(self, path):
        return open(f'{self.projects}/{path}').read()

    def exists(self, path):
        return os.path.exists(f'{self.projects}/{path}')

    def asked(self, kind=None):
        try:
            all_ = [json.loads(l) for l in open(self.path + '/claude.jsonl')]
        except FileNotFoundError:
            return []
        return [a for a in all_ if kind is None or a['kind'] == kind]

    def pulls(self, repo):
        return json.load(open(self.path + '/gh.json')).get(repo, [])


class App:
    all = []

    def __init__(self, world, log, wait=3.5, **settings):
        self.w, self.log, self.n = world, log, 0
        App.all.append(self)
        self.start(wait, **settings)

    def start(self, wait=3.5, **settings):
        os.makedirs(self.w.path + '/shots', exist_ok=True)
        f = self.w.path + '/support/settings.json'
        have = json.load(open(f)) if os.path.exists(f) else dict(folders=[self.w.projects], appearance='dark', undoSeconds=0)
        open(f, 'w').write(json.dumps({**have, **settings}))
        env = dict(
            HOME=self.w.home, USER=os.environ.get('USER', ''), TMPDIR=os.environ.get('TMPDIR', '/tmp'),
            GITGEM_HOME=self.w.path + '/support', PATH='/usr/bin:/bin', SHELL='/bin/zsh'
        )
        self.p = subprocess.Popen(
            ['nice', '-n', '5', APP, 'drive', '--out', self.w.path + '/shots'], stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env
        )
        self.lines = queue.Queue()
        threading.Thread(
            target=lambda p, q: ([q.put(l.rstrip('\n')) for l in p.stdout], q.put(None)), args=(self.p, self.lines),
            daemon=True
        ).start()
        self.do(f'wait {wait}')

    def do(self, *steps, allow=False):
        """Works through steps. What the driver couldn't do is an error."""
        out = []
        for step in steps:
            self.n += 1
            self.log.append('> ' + step)
            self.p.stdin.write(f'{step}\nmark {self.n}\n')
            self.p.stdin.flush()
            while True:
                line = self.lines.get(timeout=60)
                if line is None:
                    raise Wrong(f'the app ended during “{step}”')
                if line == f'mark {self.n}':
                    break
                out.append(line)
                self.log.append('  ' + line) if step != 'tree' else None
                if line.startswith('✗') and not allow:
                    raise Wrong(f'{step}: {line}')
        return out

    # MARK: What is on screen

    def tree(self):
        """What is on screen once it stands still. While SwiftUI draws, parts of it are missing."""
        last = None
        for _ in range(12):
            now = [l.strip() for l in self.do('tree')]
            if now == last:
                return now
            last = now
            time.sleep(0.07)
        return last

    def sees(self, text):
        return any(text in l for l in self.tree())

    def number(self, label, after=None):
        """Which one of all that are called like that comes first after a row that starts like this."""
        n, passed = 0, after is None
        for line in self.tree():
            if not line.startswith('AX'):
                continue
            names = re.findall('“([^”]*)”', line)
            if after is not None and names and (names[0] == after or names[0].startswith(after)):
                passed = True
            if line.startswith(('AXStaticText', 'AXHeading')):
                continue
            if label in names and '(disabled)' not in line:
                n += 1
                if passed:
                    return n
        return None

    def press(self, label, row=None, seconds=4):
        """Like a person, it waits a moment for a button that isn't there yet."""
        end = time.time() + seconds
        n = self.number(label, row)
        while not n and time.time() < end:
            time.sleep(0.15)
            n = self.number(label, row)
        if not n:
            raise Wrong(f'no “{label}”' + (f' in the row “{row}”' if row else ''))
        return self.do(f'press {n}:{label}')

    def menu(self, label, row=None):
        return '\n'.join(self.press(label, row)).replace('menu: ', '', 1)

    def choose(self, label, item, row=None):
        self.press(label, row)
        return self.do('menu ' + item)

    def until(self, what, test, seconds=12):
        end = time.time() + seconds
        while True:
            try:
                value = test()
            except Wrong:
                value = None
            if value:
                return value
            if time.time() > end:
                raise Wrong(f'never happened: {what}\n' + '\n'.join(l for l in self.do('state') if l.strip().startswith('job')))
            time.sleep(0.15)

    def confirm(self, question, label):
        """Answers the sheet that asks this."""
        self.until(f'it asks “{question}”', lambda: self.sees('“' + question), 5)
        return self.press(label, question)

    def gone(self, row):
        self.until(f'“{row}” goes away', lambda: not self.sees('“' + row))

    def shot(self, name):
        return self.do('shot ' + name)

    def quit(self):
        try:
            self.p.stdin.write('quit\n')
            self.p.stdin.flush()
            self.p.wait(15)
        except Exception:
            self.p.kill()
            raise Wrong("didn't quit")
        return self.p.returncode


class Checks:

    def __init__(self, name):
        self.name, self.good, self.bad, self.log = name, 0, [], []

    def __call__(self, what, ok, detail=''):
        if ok:
            self.good += 1
        else:
            self.bad.append(what + (f'   ← {detail}' if detail != '' else ''))
        self.log.append(('✓ ' if ok else '✗ ') + what)

    def step(self, what, body):
        """One thing after the other. What goes wrong doesn't keep the rest from being tried."""
        self.log.append('== ' + what)
        try:
            body()
        except Exception as e:
            self.bad.append(f'{what}: {type(e).__name__}: {e}')
            self.log.append(f'✗ {what}: {e}\n' + ('' if isinstance(e, Wrong) else traceback.format_exc()))


def open_(a, repo, tab=None):
    """Goes to a repo, and to one of its pages."""
    a.press(repo)
    a.until(repo + ' is open', lambda: a.number('Branch'), 8)
    if tab:
        a.until(tab, lambda: next((l for l in a.tree() if l.startswith(f'AXButton “{tab}')), None), 8)
        a.press(next(re.search('“([^”]*)”', l).group(1) for l in a.tree() if l.startswith(f'AXButton “{tab}')))
        a.do('wait 0.6')
