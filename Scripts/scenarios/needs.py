"""Needs You: rows that are settled in place."""
from lab import *


def commit(c):
    w = World('commit')
    a = App(w, c.log)

    def backend():
        before = w.git('studio/backend', 'rev-parse', 'HEAD')
        had = w.status('studio/backend')
        a.press('Commit & Push', 'studio/backend, main')
        a.gone('studio/backend, main, 4 files')
        c('one new commit', w.git('studio/backend', 'rev-list', '--count', before + '..HEAD') == '1')
        c('pushed', w.git('studio/backend', 'rev-parse', 'HEAD') == w.remote('studio-backend', 'rev-parse', 'main'))
        c('the AI wrote its title', w.titles('studio/backend')[0].startswith('Fake title for'), w.titles('studio/backend')[0])
        c('all four files are in it', len(had) == 4 and w.status('studio/backend') == [], had)
        c('no secret in it', '.env' not in w.git('studio/backend', 'show', '--stat', '--format=', 'HEAD'))
        c('asked haiku', w.asked('message') and w.asked('message')[0]['model'] == 'haiku', [m['model'] for m in w.asked()])
        c('nothing secret was sent to the AI', not any('SECRET' in m['text'] or '.env.local' in m['text'] for m in w.asked()))
    c.step('Commit & Push on main', backend)

    def moved():
        a.press('Commit & Push', 'shop/storefront, main')
        a.gone('shop/storefront, main, 2 files')
        log = w.git('shop/storefront', 'log', '--format=%s|%p', '-6').split('\n')
        c('no merge commit', all(' ' not in l.split('|')[1] for l in log), log)
        c('theirs is below mine', 'Change from another Mac' in log[3], log)
        c('pushed', w.git('shop/storefront', 'rev-parse', 'HEAD') == w.remote('shop-storefront', 'rev-parse', 'main'))
        c('clean', w.status('shop/storefront') == [], w.status('shop/storefront'))
    c.step('the remote has moved on', moved)

    def notes():
        a.press('Commit', 'notes, main')
        a.gone('notes, main')
        c('notes is clean', w.status('notes') == [])
        c('a second commit', len(w.titles('notes')) == 2, w.titles('notes'))
    c.step('no remote', notes)

    def fresh():
        a.press('Commit', 'fresh, main')
        a.gone('fresh, main')
        c('fresh has a first commit', w.git('fresh', 'rev-list', '--count', 'HEAD') == '1')
        c('fresh is clean', w.status('fresh') == [])
    c.step('no commits yet', fresh)

    def keys():
        a.press('Ignore', 'keys, main')
        a.gone('keys, main .env')
        c('ignored', '.env.local' in w.read('keys/.gitignore'), w.read('keys/.gitignore'))
        c('still there', w.exists('keys/.env.local'))
        c('not committed', '.env.local' not in w.git('keys', 'ls-files'))
    c.step('only a secret', keys)

    def large():
        """A file that GitHub refuses, and what happens when an agent commits it all the same."""
        r = 'suite/one'
        server = lambda *x: w.remote('suite-one', *x)
        files = lambda: server('ls-tree', '-r', '--name-only', 'main').split('\n')
        w.write(r + '/notes.md', 'new\n')
        w.write(r + '/bin/chrome', '')
        os.truncate(f'{w.projects}/{r}/bin/chrome', 100 * 1024 * 1024 + 1)
        a.until('one file is to be committed', lambda: a.sees('“suite/one, main, 1 file'))
        open_(a, 'one', 'Changes')
        a.until('it says why the other one stays', lambda: a.sees('Too Large for GitHub') and a.sees('chrome, new, 104.9 MB'))
        a.shot('large')
        a.press('Commit & Push 1')
        a.until('the rest is pushed', lambda: 'notes.md' in files())
        c('only that stayed here', w.status(r) == ['?? bin/chrome'] and 'bin/chrome' not in files(), w.status(r))
        w.git(r, 'add', 'bin/chrome')
        w.git(r, 'commit', '-m', 'Add the renderer')
        before, commit = server('rev-parse', 'main'), w.git(r, 'rev-parse', '--short', 'HEAD')
        a.press('Push')
        a.until('it says which file it is', lambda: a.number('chrome is too large'))
        a.press('chrome is too large')
        a.until('and which commit', lambda: a.sees(commit + ' Add the renderer') and a.sees('bin/chrome 104.9 MB'))
        a.shot('large-why')
        a.press('Dismiss')
        c('nothing was sent', server('rev-parse', 'main') == before)
        w.git(r, 'reset', '-q', 'HEAD~1')
        a.press('Needs You')
        a.press('Ignore', 'suite/one, main 104.9 MB file')
        a.gone('suite/one, main 104.9 MB file')
        c('ignored', '/bin/chrome' in w.read(r + '/.gitignore') and w.exists(r + '/bin/chrome'))
        a.press('Commit & Push', 'suite/one, main')
        a.gone('suite/one, main, 1 file')
    c.step('a file that is too large for GitHub', large)

    def nested():
        a.press('Commit & Push', 'suite/two, main')
        a.gone('suite/two, main, 1 file')
        c('suite/two is clean', w.status('suite/two') == [])
        c('suite itself is untouched', w.git('suite', 'rev-list', '--count', 'HEAD') == '1', w.titles('suite'))
    c.step('a repo in a repo', nested)

    def guarded():
        before = w.git('guarded', 'rev-parse', 'HEAD')
        a.press('Commit & Push', 'guarded, main')
        a.until('the failure shows', lambda: any('Committed, not pushed' in l for l in a.tree()))
        a.shot('guarded')
        c(
            'the commit is there, only not pushed',
            w.git('guarded', 'rev-list', '--count', 'origin/main..HEAD') == '1' and w.status('guarded') == [],
            w.status('guarded')
        )
        a.press('Committed, not pushed')
        a.do('wait 0.5')
        t = ' '.join(a.tree())
        c("the server's words are shown", 'Repository rule' in t)
        a.shot('guarded-why')
        # What the server wants instead is one click away.
        head = w.git('guarded', 'rev-parse', 'HEAD')
        a.press('Move to Branch')
        a.until('on a branch, with a pull request', lambda: len(w.pulls('guarded')) == 1)
        pull = w.pulls('guarded')[0]
        a.until(
            'main is as on the server again',
            lambda: w.git('guarded', 'rev-parse', 'main') == w.git('guarded', 'rev-parse', 'origin/main') == before
        )
        c(
            'the branch has the commit, here and there',
            w.git('guarded', 'rev-parse', pull['head']) == head == w.remote('guarded', 'rev-parse', pull['head']),
            pull
        )
        c('nothing is lost', w.status('guarded') == [], w.status('guarded'))
        a.shot('guarded-moved')
    c.step('the server says no', guarded)

    def abort():
        a.press('Abort', 'midmerge, main')
        a.confirm('Abort the merge?', 'Abort')
        a.until('no merge any more', lambda: not w.exists('midmerge/.git/MERGE_HEAD'))
        c('on main, clean', w.status('midmerge') == [], w.status('midmerge'))
    c.step('abort a merge', abort)

    def push():
        a.press('Push', 'shop/api, feat/in-worktree')
        a.until('pushed', lambda: w.remote('shop-api', 'rev-parse', '--verify', '-q', 'feat/in-worktree', ok=False))
        a.gone('shop/api, feat/in-worktree, 1 unpushed')
    c.step("push a worktree's branch", push)
    a.shot('end')
    c('quits', a.quit() == 0)


def everything(c):
    w = World('all')
    a = App(w, c.log, undoSeconds=3)

    def undo():
        head = w.git('suite/two', 'rev-parse', 'HEAD')
        a.press('Commit & Push', 'suite/two, main')
        a.press('Undo', 'suite/two, main')
        a.do('wait 3.4')
        c('undone in time', w.git('suite/two', 'rev-parse', 'HEAD') == head and w.status('suite/two'))
        c('its row is back', a.number('Commit & Push', 'suite/two, main'))
    c.step('undo', undo)

    def all_():
        a.press('Commit & Push All')
        a.do('wait 0.3')
        a.shot('all')
        a.until(
            'everything committed',
            lambda: not any(re.search('“(studio/backend|shop/storefront|notes|fresh|suite/two)[^”]*file', l) for l in a.tree()),
            40
        )
        for repo in ('notes', 'fresh', 'suite/two', 'shop/storefront'):
            c(repo + ' is clean', w.status(repo) == [], w.status(repo))
        c(
            'backend and its worktree are pushed',
            w.git(
                'studio/backend', 'rev-list', '--count', 'origin/main..main'
            ) == '0' and w.remote('studio-backend', 'rev-parse', 'feat/v3-price') == w.git('studio/backend-v3-price', 'rev-parse', 'HEAD')
        )
        c('no secret anywhere', all('.env' not in w.git(r, 'ls-files') for r in ('studio/backend', 'keys', 'notes')))
    c.step('Commit & Push All', all_)

    def ask():
        a.press('Abort', 'midmerge, main')
        a.until('it asks', lambda: a.sees('“Abort the merge?'))
    c.step('quit while it asks something', ask)
    c('quits', a.quit() == 0)
    c('the merge is still there', w.exists('midmerge/.git/MERGE_HEAD'))


def menus(c):
    w = World('menus')
    a = App(w, c.log)
    c.log.append(a.menu('More for Commit & Push', 'studio/backend, main'))
    a.do('key esc')

    def local():
        a.choose('More for Commit & Push', 'Commit', 'suite/two, main')
        a.gone('suite/two, main, 1 file')
        c('only committed', w.git('suite/two', 'rev-list', '--count', 'origin/main..main') == '1', w.titles('suite/two'))
        c('now it can be pushed', a.number('Push', 'suite/two, main, 1 unpushed'))
    c.step('only commit', local)

    def branch():
        head = w.git('studio/backend', 'rev-parse', 'main')
        a.choose('More for Commit & Push', 'Commit to New Branch…', 'studio/backend, main')
        a.do('wait 0.4')
        a.shot('branch')
        c.log += a.tree()[-14:]
        a.do('key cmd+a', 'type feat/from-needs', 'key return')
        a.until('the branch exists', lambda: w.git('studio/backend', 'rev-parse', '--verify', '-q', 'feat/from-needs', ok=False))
        a.do('wait 1')
        c('main is where it was', w.git('studio/backend', 'rev-parse', 'main') == head)
        c('the work is on the branch', w.git('studio/backend', 'rev-list', '--count', 'main..feat/from-needs') == '1')
        c(
            'the branch is pushed',
            w.remote(
                'studio-backend', 'rev-parse', '--verify', '-q', 'feat/from-needs', ok=False
            ) == w.git('studio/backend', 'rev-parse', 'feat/from-needs')
        )
    c.step('commit to a branch', branch)

    def stash():
        a.choose('More for Commit & Push', 'Stash', 'shop/storefront, main')
        a.until('stashed', lambda: w.git('shop/storefront', 'stash', 'list'))
        c('clean after stashing', w.status('shop/storefront') == [])
    c.step('stash', stash)

    def discard():
        a.choose('More for Commit', 'Discard All…', 'notes, main')
        a.do('wait 0.4')
        a.shot('discard')
        a.press('Discard', next(re.search('“([^”]*\\?)”', l).group(1) for l in a.tree() if '?”' in l))
        a.until('discarded', lambda: w.status('notes') == [])
        c('it can be brought back', 'refs/gitgem/discarded' in w.git('notes', 'for-each-ref'), w.git('notes', 'for-each-ref'))
    c.step('discard', discard)
    c('quits', a.quit() == 0)
