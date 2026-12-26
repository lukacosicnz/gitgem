"""What agents, colleagues and another machine do at the same time."""
from lab import *


def others(c):
    """What agents, colleagues and the other machine do at the same time."""
    w = World('others')
    a = App(w, c.log, undoSeconds=0)
    two = lambda *x, **k: w.git('suite/two', *x, **k)
    row = 'suite/two, main'

    def syncing():
        name = two('ls-files').split('\n')[0]
        old = w.read('suite/two/' + name)
        mine = [l[3:] for l in w.status('suite/two')]
        w.write('suite/two/' + name, old + '// from the other machine\n')
        w.write('suite/two/Theirs.cs', 'class Theirs {}\n')
        two('add', name, 'Theirs.cs')
        two('-c', 'user.name=Luka', '-c', 'user.email=agent@agentbox.(none)', 'commit', '-q', '-m', 'From agentbox')
        new = w.read('suite/two/' + name)
        w.write('suite/two/' + name, old)
        os.remove(w.projects + '/suite/two/Theirs.cs')
        a.do('wait 1.2')
        a.press('Commit & Push', row)
        a.until('it says that files are missing', lambda: a.sees('still syncing'))
        a.press('2 files are still syncing')
        a.until('a way to do it anyway', lambda: a.number('Commit Anyway'))
        c('which ones', a.sees('Theirs.cs'))
        a.shot('syncing')
        a.do('key esc', 'wait 0.3')
        c('nothing was committed', two('log', '-1', '--format=%s') == 'From agentbox')
        w.write('suite/two/' + name, new)
        w.write('suite/two/Theirs.cs', 'class Theirs {}\n')
        a.do('wait 1.2')
        a.press('2 files are still syncing')
        a.press('Try Again')
        a.until('committed', lambda: two('log', '-1', '--format=%s') != 'From agentbox')
        a.until('pushed', lambda: two('rev-parse', 'HEAD') == two('rev-parse', 'origin/main'))
        c(
            'theirs is untouched',
            two('show', 'HEAD:' + name) == new.rstrip('\n') and 'Theirs.cs' in two('ls-tree', '--name-only', 'HEAD'),
            two('show', '--stat', 'HEAD')
        )
        c('mine is in it', all(m in two('show', '--name-only', '--format=', 'HEAD') for m in mine), mine)
    c.step("the other machine's commit comes before its files", syncing)

    def forcing():
        o = w.path + '/o'
        url = w.git('studio/frontend', 'remote', 'get-url', 'origin')
        w.git('studio/frontend', 'stash', '-q', '-u', ok=False)
        w.git('studio/frontend', 'fetch', '-q')
        w.git('studio/frontend', 'reset', '-q', '--hard', 'origin/main')
        w.git('studio/frontend', 'commit', '-q', '--amend', '-m', 'Made anew')
        open_(a, 'frontend')
        a.until('Force Push is offered', lambda: a.number('Force Push…'))
        a.press('Force Push…')
        a.until('it asks', lambda: a.sees('“Force push main?'))
        c('about one commit', a.sees('1 commit on the server will be lost.'), [l for l in a.tree() if 'lost' in l])
        subprocess.run(['git', 'clone', '-q', url, o], env=w.env, check=True)
        open(o + '/colleague.txt', 'w').write('x\n')
        for x in (['add', '-A'], ['commit', '-q', '-m', "A colleague's work"], ['push', '-q']):
            subprocess.run(['git', *x], cwd=o, env=w.env, check=True)
        w.git('studio/frontend', 'fetch', '-q')
        a.do('wait 1.2')
        a.press('Force Push', 'Force push main?')
        a.until("it's refused", lambda: a.sees('origin/main has moved on'))
        a.shot('moved-on')
        c('their work is still there', w.remote('studio-frontend', 'log', '-1', '--format=%s', 'main') == "A colleague's work")
    c.step('a colleague pushes while the question is open', forcing)

    def removing():
        api = w.projects + '/shop/api'
        t = api + '/.claude/worktrees/busy-fox'
        w.git('shop/api', 'config', 'core.excludesFile', w.path + '/ignore')
        open(w.path + '/ignore', 'w').write('.env\n')
        open(t + '/.env', 'w').write('KEY=only here\n')
        w.git('shop/api/.claude/worktrees/busy-fox', 'stash', '-q', '-u', ok=False)
        open_(a, 'busy-fox')
        a.do('wait 0.5')
        open_(a, 'api', 'Branches')
        a.press('feat/in-worktree')
        a.press('Merge')
        a.until('merged', lambda: a.number('Remove Worktree'))
        a.press('Remove Worktree')
        a.until('removed', lambda: not os.path.exists(t))
        bin_ = w.path + '/support/Trash'
        found = [os.path.join(d, f) for d, _, fs in os.walk(bin_) for f in fs if f == '.env']
        c('its .env is in the Trash', len(found) == 1 and open(found[0]).read() == 'KEY=only here\n', found)
        c('git has forgotten it', 'busy-fox' not in w.git('shop/api', 'worktree', 'list'))
    c.step('a worktree with an ignored .env', removing)
    c('quits', a.quit() == 0)


def stress(c):
    """An agent commits several times a second in the folder where the user commits, too. Nobody's commit may undo another one."""
    w = World('stress')
    a = App(w, c.log, undoSeconds=0)
    r, row = 'studio/frontend', 'studio/frontend, main'
    g = lambda *x, **k: w.git(r, *x, **k)
    g('stash', '-q', '-u', ok=False)
    g('fetch', '-q')
    g('reset', '-q', '--hard', 'origin/main')
    start = g('rev-parse', 'HEAD')
    stop, made, refused = threading.Event(), [], []

    def tried(*x):
        return subprocess.run(['git', '-C', f'{w.projects}/{r}', *x], env=w.env, capture_output=True).returncode == 0

    def agent():
        n = 0
        while not stop.is_set():
            n += 1
            w.write(f'{r}/agent/{n}.txt', f'{n}\n')
            w.write(f'{r}/agent/log.txt', '\n'.join(map(str, range(n + 1))) + '\n')
            # The app may have locked the index for a moment.
            for _ in range(200):
                if tried('add', 'agent') and tried('commit', '-q', '-m', f'agent {n}', '--', 'agent'):
                    made.append(n)
                    break
                time.sleep(0.02)
            else:
                c('the agent could commit', False, n)
                return
            time.sleep(0.12)

    def press():
        """What a person would press in the row now."""
        lines = a.tree()
        at = next((i for i, l in enumerate(lines) if l.startswith('AXButton “' + row)), None)
        own = next((l for l in lines[at + 1:at + 3] if l.startswith('AXButton')), '') if at is not None else ''
        label = (re.findall('“([^”]*)”', own) or [''])[0]
        if label in ('Commit & Push', 'Push'):
            a.do(f'press {a.number(label, row) or 1}:{label}', allow=True)
        elif label and not label.startswith(('Undo', 'Stop', 'Pull', 'Fetch')):
            refused.append(label)
            a.do('press ' + label, 'wait 0.1', 'press Dismiss', 'wait 0.1', allow=True)

    t = threading.Thread(target=agent, daemon=True)
    t.start()
    end, n = time.time() + 30, 0
    while time.time() < end:
        n += 1
        w.write(f'{r}/mine-{n}.txt', f'{n}\n')
        limit = time.time() + 8
        while not g('log', '--format=%H', '-1', '--', f'mine-{n}.txt'):
            if time.time() > limit:
                c.log.append(f'{n} is stuck: ' + '\n'.join(l for l in a.do('state') if 'job' in l))
                break
            press()
            time.sleep(0.05)
    stop.set()
    t.join()
    a.do('wait 1.5')

    commits = [l.split(' ', 1) for l in g('log', '--reverse', '--first-parent', '--format=%H %s', start + '..HEAD').split('\n') if l]
    wrong = []
    for h, title in commits:
        merges = title.startswith('Merge')
        files = g('diff-tree', '-r', '--no-commit-id', '--name-status', *(['-m', '--first-parent'] if merges else []), h).split('\n')
        isMixed = any('mine-' in f for f in files) and any('agent/' in f for f in files)
        if any(f.startswith('D') for f in files) or (isMixed and not merges):
            wrong.append((h[:7], title, files[:5]))
    there = set(g('ls-tree', '-r', '--name-only', 'HEAD').split('\n'))
    mine = [title for _, title in commits if not title.startswith('agent ')]
    c.log.append(f'{len(made)} commits by the agent, {len(mine)} by the user, refused {len(refused)} times: {sorted(set(refused))[:5]}')
    c('both have committed a lot', len(made) > 30 and len(mine) > 8, (len(made), len(mine), refused[:5]))
    c('no commit undoes another one', not wrong, wrong[:4])
    c("all of the agent's files are there", all(f'agent/{i}.txt' in there for i in made), [i for i in made if f'agent/{i}.txt' not in there][:5])
    c("the agent's log has every line", g('show', 'HEAD:agent/log.txt').split('\n') == [str(i) for i in range(max(made) + 1)])
    lost = [i for i in range(1, n + 1) if f'mine-{i}.txt' not in there and not w.exists(f'{r}/mine-{i}.txt')]
    c('nothing of mine is lost', not lost, lost)
    c('no conflicts are left', not g('diff', '--name-only', '--diff-filter=U'), g('status', '--porcelain'))
    server = w.remote('studio-frontend', 'rev-parse', 'main')
    c('the server has a state of this branch', g('merge-base', server, 'HEAD') == server)
    c('the repo is whole', g('fsck', '--connectivity-only', ok=False) is not None)
    c('quits', a.quit() == 0)
