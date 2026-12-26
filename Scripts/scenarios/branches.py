"""Branches: merging, resolving, deleting, and the rest of what can be done with them."""
from lab import *


def branches(c):
    w = World('branches')
    a = App(w, c.log)
    api = lambda *x, **k: w.git('shop/api', *x, **k)
    open_(a, 'api', 'Branches')

    def idle():
        a.press('claude/idle-owl')
        a.do('wait 0.6')
        c('a branch without commits shows none', not any('Merged1.cs' in l for l in a.tree()))
    c.step('a worktree without work', idle)

    def merge():
        a.press('feat/clean')
        a.press('Merge #12')
        a.until('merged on GitHub', lambda: next(p for p in w.pulls('shop-api') if p['number'] == 12)['state'] == 'MERGED')
        a.until('main came along', lambda: api('rev-parse', 'main') == w.remote('shop-api', 'rev-parse', 'main'))
        a.until("it's among the merged ones", lambda: any(l.startswith('AXButton “feat/clean” “merged') for l in a.tree()))
        c('the files are there', w.exists('shop/api/src/Health.cs') and w.status('shop/api') == [], w.status('shop/api'))
    c.step('merge #12 on GitHub', merge)

    def resolve():
        a.press('fix/conflict')
        a.press('Merge with AI')
        a.until('Merge is offered', lambda: a.number('Merge #13'))
        a.shot('resolved')
        c(
            'asked with the default model',
            w.asked('resolve') and w.asked('resolve')[0]['model'] is None, [m['model'] for m in w.asked('resolve')]
        )
        t = '\n'.join(a.tree())
        c('the answer is shown', 'Value20' in t and '1900' in t)
        a.press('Merge #13')
        a.until('merged', lambda: any(l.startswith('AXButton “fix/conflict” “merged') for l in a.tree()))
        c('main and the server agree', api('rev-parse', 'main') == w.remote('shop-api', 'rev-parse', 'main'))
        text = w.read('shop/api/src/App.cs')
        c('both sides are in it', '= 1900' in text and 'Value24' in text and ('partial' in text) and ('<<<<' not in text), text[-300:])
        c("it's a merge of both", api('rev-list', '--count', '--merges', '-1', 'main') == '1')
        c('clean', w.status('shop/api') == [], w.status('shop/api'))
    c.step('resolve with Claude, then merge', resolve)

    def worktree():
        a.press('feat/in-worktree')
        a.press('Merge')
        a.until('merged', lambda: any(l.startswith('AXButton “feat/in-worktree” “') and 'merged,' in l for l in a.tree()), 12)
        c('pushed', w.remote('shop-api', 'merge-base', '--is-ancestor', api('rev-parse', 'feat/in-worktree'), 'main', ok=False) is not None)
        a.press('Remove Worktree')
        a.until('removed', lambda: not w.exists('shop/api/.claude/worktrees/busy-fox'))
        c('its branch is still there', api('rev-parse', '--verify', '-q', 'feat/in-worktree', ok=False))
        a.until('now it can be deleted', lambda: a.number('Delete'))
    c.step("merge a worktree's branch, remove the worktree", worktree)

    def one():
        a.press('feat/merged-2')
        a.press('Delete', 'feat/merged-2')
        a.until('deleted', lambda: api('rev-parse', '--verify', '-q', 'feat/merged-2', ok=False) is None)
        a.until('gone from the list', lambda: not a.sees('“feat/merged-2”'))
    c.step('delete one', one)

    def all_():
        a.choose('More for Delete All', 'Delete Local & GitHub')
        a.until(
            'all deleted',
            lambda: api('for-each-ref', '--format=%(refname:short)', 'refs/heads').split('\n') in (['claude/idle-owl', 'main'], ['main']),
            15
        )
        c(
            'also on the server',
            w.remote('shop-api', 'for-each-ref', '--format=%(refname:short)', 'refs/heads').split('\n') == ['main'],
            w.remote('shop-api', 'for-each-ref', '--format=%(refname:short)', 'refs/heads')
        )
        a.shot('deleted')
    c.step('delete all, also on GitHub', all_)
    a.shot('end')
    c('quits', a.quit() == 0)


def local(c):
    """The rest of what can be done with branches."""
    w = World('local')
    a = App(w, c.log, undoSeconds=0)
    api = lambda *x, **k: w.git('shop/api', *x, **k)
    open_(a, 'api', 'Branches')
    a.press('feat/clean')
    a.do('wait 0.5')

    def rebase():
        a.choose('More', 'Rebase onto main')
        a.until('on top of main', lambda: api('merge-base', 'main', 'feat/clean') == api('rev-parse', 'main'))
        c('still on main', api('branch', '--show-current') == 'main')
        c('two commits', api('rev-list', '--count', 'main..feat/clean') == '2')
        a.do('wait 0.5')
        c('the server has it too', api('rev-parse', 'feat/clean') == w.remote('shop-api', 'rev-parse', 'feat/clean'), '')
    c.step('rebase onto main', rebase)

    def without():
        before = w.remote('shop-api', 'rev-parse', 'main')
        a.do('wait 0.3')
        a.shot('rebased')
        a.choose('More for Merge #12', 'Merge Without Pushing')
        a.until('merged here', lambda: api('rev-list', '--count', 'main..feat/clean') == '0')
        c('not pushed', w.remote('shop-api', 'rev-parse', 'main') == before)
        c('the files are there', w.exists('shop/api/src/Health.cs') and w.status('shop/api') == [], w.status('shop/api'))
    c.step('merge without pushing', without)

    def out():
        a.press('fix/conflict')
        a.choose('More', 'Check Out')
        a.until('checked out', lambda: api('branch', '--show-current') == 'fix/conflict')
        a.until('shown at the top', lambda: any('“Branch” “fix/conflict”' in l for l in a.tree()))
        a.press('Branch')
        a.do('wait 0.4', 'key esc', 'wait 0.2')
        a.choose('Branch', 'main')
        a.until('back on main', lambda: api('branch', '--show-current') == 'main')
    c.step('check out and back', out)

    def new():
        a.choose('Branch', 'New Branch…')
        a.do('wait 0.4', 'type feat/new-one', 'key return')
        a.until('made', lambda: api('branch', '--show-current') == 'feat/new-one')
        a.choose('Branch', 'main')
        a.until('back', lambda: api('branch', '--show-current') == 'main')
    c.step('a new branch', new)

    def pull():
        a.press('feat/in-worktree')
        a.choose('More', 'Open Pull Request…')
        a.until('there is one', lambda: any(p['head'] == 'feat/in-worktree' for p in w.pulls('shop-api')))
        a.until('its number is shown', lambda: any('“feat/in-worktree”' in l and '#14' in l for l in a.tree()))
        c(
            "it's pushed",
            w.remote('shop-api', 'rev-parse', '--verify', '-q', 'feat/in-worktree', ok=False) == api('rev-parse', 'feat/in-worktree')
        )
    c.step('open a pull request', pull)

    def unmerged():
        a.press('fix/conflict')
        a.choose('More', 'Delete…')
        a.confirm('Delete fix/conflict?', 'Delete')
        a.until('deleted', lambda: api('rev-parse', '--verify', '-q', 'fix/conflict', ok=False) is None)
        c('also on the server', w.remote('shop-api', 'rev-parse', '--verify', '-q', 'fix/conflict', ok=False) is None)
    c.step('delete an unmerged one', unmerged)
    a.shot('end')
    c('quits', a.quit() == 0)


def squash(c):
    """A repo that only takes squashed pull requests."""
    w = World('squash')
    g = json.load(open(w.path + '/gh.json'))
    g['rules'] = {'shop-api': ['squash']}
    json.dump(g, open(w.path + '/gh.json', 'w'))
    a = App(w, c.log, undoSeconds=0)
    api = lambda *x, **k: w.git('shop/api', *x, **k)

    def needs():
        m = a.menu('More for Merge #12', 'shop/api, feat/clean')
        c('only what is allowed', 'Squash' in m and 'Merge Commit' not in m and ('Rebase' not in m), m)
        a.do('key esc', 'wait 0.2')
        a.press('Merge #12', 'shop/api, feat/clean')
        a.until('merged', lambda: next(p for p in w.pulls('shop-api') if p['number'] == 12)['state'] == 'MERGED')
        a.until('main came along', lambda: api('rev-parse', 'main') == w.remote('shop-api', 'rev-parse', 'main'))
        c(
            'as one commit',
            len(api('log', '-1', '--format=%P', 'main').split()) == 1 and w.titles('shop/api')[0] == 'Add a health check (#12)',
            w.titles('shop/api')[0]
        )
        a.gone('shop/api, feat/clean')
    c.step('from Needs You', needs)

    def merged():
        open_(a, 'api', 'Branches')
        a.until('it counts as merged', lambda: any(l.startswith('AXButton “feat/clean” “merged') for l in a.tree()))
        a.press('feat/clean')
        a.press('Delete', 'feat/clean')
        a.until('deleted', lambda: api('rev-parse', '--verify', '-q', 'feat/clean', ok=False) is None)
    c.step('then its branch can go', merged)
    c('quits', a.quit() == 0)
