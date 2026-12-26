"""The pages of one repo."""
from lab import *


def repo(c):
    w = World('repo')
    a = App(w, c.log, undoSeconds=0)

    def files():
        open_(a, 'backend', 'Changes')
        a.do('wait 0.5')
        a.press('Include größe.md')
        a.do('wait 0.3')
        c('the button counts', a.number('Commit & Push 3'), [l for l in a.tree() if 'Commit & Push' in l])
        n = a.number('Message') or 1
        a.do('click Message', 'key cmd+a', 'type My own words')
        a.do('wait 0.2')
        a.press('Commit & Push 3')
        a.until('committed', lambda: w.titles('studio/backend')[0] == 'My own words')
        c('one file is left', w.status('studio/backend') == ['?? "docs/gr\\303\\266\\303\\237e.md"'], w.status('studio/backend'))
        a.until('pushed', lambda: w.git('studio/backend', 'rev-parse', 'HEAD') == w.remote('studio-backend', 'rev-parse', 'main'))
    c.step('commit some files with a message of my own', files)

    def live():
        w.write('studio/backend/src/Live.cs', 'class Live {}\n')
        a.until('a new file shows up by itself', lambda: any('“Live.cs, new' in l for l in a.tree()), 5)
        os.remove(w.projects + '/studio/backend/src/Live.cs')
        a.until('and goes away again', lambda: not a.sees('Live.cs'), 5)
        w.git('studio/backend', 'switch', '-q', '-c', 'feat/outside')
        a.until('a switch from outside is seen', lambda: any('“Branch” “feat/outside”' in l for l in a.tree()), 5)
        w.git('studio/backend', 'switch', '-q', 'main')
        a.until('and back', lambda: any('“Branch” “main”' in l for l in a.tree()), 5)
    c.step('changes from outside', live)

    def hunk():
        w.write(
            'studio/backend/src/App.cs',
            w.read('studio/backend/src/App.cs').replace('Value0 { get; set; } = 0', 'Value0 { get; set; } = 100').replace(
                'Value18 { get; set; } = 18', 'Value18 { get; set; } = 118'
            )
        )
        a.until('listed', lambda: a.number('App.cs, changed, 2 added, 2 removed') or any('“App.cs, changed' in l for l in a.tree()))
        a.press(next(re.search('“([^”]*)”', l).group(1) for l in a.tree() if '“App.cs, changed' in l))
        a.do('wait 0.5')
        hunks = [re.search('“(Hunk[^”]*)”', l).group(1) for l in a.tree() if '“Hunk at' in l]
        c('two hunks', len(hunks) == 2, hunks)
        c.log.append('\n'.join(a.do('press ' + hunks[0], 'key esc')))
        a.do('press ' + hunks[0], 'menu Commit Only This Hunk')
        a.until('one more commit', lambda: 'Value0 { get; set; } = 100' in w.git('studio/backend', 'show', 'HEAD:src/App.cs'))
        c("the other hunk isn't in it", '118' not in w.git('studio/backend', 'show', 'HEAD:src/App.cs'))
        c('the other hunk is still here', '118' in w.read('studio/backend/src/App.cs'))
        a.until('one hunk left', lambda: sum('“Hunk at' in l for l in a.tree()) == 1)
        a.do('press ' + next(re.search('“(Hunk[^”]*)”', l).group(1) for l in a.tree() if '“Hunk at' in l), 'menu Discard Hunk…')
        a.confirm('Discard this hunk?', 'Discard')
        a.until('discarded', lambda: '118' not in w.read('studio/backend/src/App.cs'))
    c.step('one hunk', hunk)

    def fetch():
        w.write('../other-clone', '') if False else None
        o = w.path + '/o'
        subprocess.run(['git', 'clone', '-q', 'git@github.com:me/studio-frontend.git', o], env=w.env, check=True)
        open(o + '/new.txt', 'w').write('x\n')
        [
            subprocess.run(['git', *x], cwd=o, env=w.env, check=True, capture_output=True)
            for x in (('add', '-A'), ('commit', '-m', 'From elsewhere'), ('push',))
        ]
        open_(a, 'frontend')
        a.press('Fetch')
        a.until('Pull is offered', lambda: any(l.startswith('AXButton “Pull') for l in a.tree()))
        a.press(next(re.search('“([^”]*)”', l).group(1) for l in a.tree() if l.startswith('AXButton “Pull')))
        a.until('pulled', lambda: w.exists('studio/frontend/new.txt'))
    c.step('fetch, then pull', fetch)

    def revert():
        open_(a, 'frontend', 'History')
        a.press('Studio change 5')
        a.press('Revert')
        a.until('reverted', lambda: w.titles('studio/frontend')[0].startswith('Revert'))
        c('the file is gone', not w.exists('studio/frontend/app/page4.tsx'))
    c.step('revert a commit', revert)

    def publish():
        open_(a, 'notes')
        a.press('Publish…')
        a.do('wait 0.5')
        a.shot('publish')
        a.do('key return')
        a.until('it has a remote', lambda: w.git('notes', 'remote', 'get-url', 'origin', ok=False))
        a.until(
            'pushed',
            lambda: os.path.isdir(w.path + '/remotes/notes.git') and w.remote(
                'notes', 'rev-parse', 'main', ok=False
            ) == w.git('notes', 'rev-parse', 'main')
        )
    c.step('publish to GitHub', publish)
    a.shot('end')
    c('quits', a.quit() == 0)


def stash(c):
    """Putting work aside, seeing it, getting it back."""
    w = World('stash')
    a = App(w, c.log)
    r = 'studio/frontend'
    g = lambda *x, **k: w.git(r, *x, **k)
    count = lambda: len((g('stash', 'list') or '').splitlines())
    # The repo inside node_modules isn't part of what changed here.
    status = lambda: sorted(l for l in w.status(r) if 'node_modules' not in l)
    w.write(r + '/src/Late.cs', 'public class Late { }\n')
    w.write(r + '/README.md', 'changed\n')
    a.do('wait 1')
    open_(a, 'frontend', 'Changes')
    a.until('both files are there', lambda: a.number('Include Late.cs'))
    before = status()

    def aside():
        a.choose('More for Commit & Push 2', 'Stash')
        a.until('the tree is clean', lambda: status() == [] and count() == 1)
        a.until('it is listed', lambda: a.number('Pop'))
        a.shot('stashed')
    c.step('stash', aside)

    def look():
        title = g('log', '-1', '--format=%s')
        a.press(title)
        a.until('its files are shown', lambda: any('Late.cs' in l for l in a.tree()) and any('README.md' in l for l in a.tree()))
        a.shot('stash-shown')
        c('nothing happened to it', status() == [] and count() == 1)
    c.step('see what is in it', look)

    def misfit():
        w.write(r + '/README.md', 'something else\n')
        a.do('wait 1.2')
        a.press('Pop')
        a.until("it doesn't fit", lambda: a.number('Local changes in the way'), 8)
        a.shot('misfit')
        c('nothing changed', w.read(r + '/README.md') == 'something else\n' and count() == 1 and (not w.exists(r + '/src/Late.cs')))
        g('checkout', '--', 'README.md')
        a.do('wait 1.2')
        a.press(g('log', '-1', '--format=%s'))
        c('the button above still works', a.until("it's there", lambda: a.number('Pop'), 4))
    c.step("it doesn't fit", misfit)

    def pop():
        title = g('stash', 'list', '--format=%s').split(': ', 1)[1].split(' ', 1)[1]
        a.press('Local changes in the way', title)
        a.press('Try Again')
        a.until('it is back', lambda: count() == 0 and status() == before)
        c('as it was', w.read(r + '/README.md') == 'changed\n' and w.exists(r + '/src/Late.cs'))
        a.until('the list is gone', lambda: not a.number('Pop'))
    c.step('pop', pop)

    def drop():
        g('stash', 'push', '-m', 'from a terminal')
        a.until('one from a terminal shows up', lambda: a.number('from a terminal'), 6)
        commit = g('rev-parse', 'stash@{0}')
        a.press('from a terminal')
        a.choose('More for Pop', 'Drop…')
        a.until('it asks first', lambda: a.sees('from a terminal”?'))
        c('nothing is gone yet', count() == 1)
        a.press('Drop')
        a.until('it is gone', lambda: count() == 0)
        c('but not lost', commit in g('for-each-ref', '--format=%(objectname)', 'refs/gitgem/discarded'))
        c('the new file stayed', w.exists(r + '/src/Late.cs'))
    c.step('drop one that somebody else made', drop)
    a.shot('end')
    c('quits', a.quit() == 0)


def unfinished(c):
    """An agent has left a merge and a rebase half done. The user puts the files right in an editor, and ends it in the app."""
    w = World('unfinished')
    r = 'studio/frontend'
    g = lambda *x, **k: w.git(r, *x, **k)
    one = lambda *x: g('log', '-1', *x)

    def both(branch, theirs, mine):
        g('switch', '-q', '-c', branch)
        for n, text in enumerate(theirs):
            w.write(r + '/README.md', text)
            g('commit', '-qam', f'{branch} {n + 1}')
        g('push', '-q', '-u', 'origin', branch)
        g('switch', '-q', 'main')
        w.write(r + '/README.md', mine)
        g('commit', '-qam', 'Main says ' + mine.strip())
    both('feat/left', ['theirs\n'], 'mine\n')
    g('merge', 'feat/left', ok=False)
    a = App(w, c.log)
    before = g('rev-parse', 'HEAD')
    commit = lambda label='Commit': a.until(label + ' is ready', lambda: a.number(label), 8) and a.press(label)
    status = lambda: [l for l in w.status(r) if 'node_modules' not in l]

    def merge():
        a.until("it's listed as a merge", lambda: any('studio/frontend, main Merge' in l for l in a.tree()))
        open_(a, 'frontend', 'Changes')
        a.until('the file is in conflict', lambda: any('README.md' in l and 'onflict' in l for l in a.tree()))
        a.shot('conflict')
        c('nothing can be committed yet', not a.number('Commit'))
        w.write(r + '/README.md', 'both\n')
        commit()
        a.until('merged', lambda: g('rev-parse', 'HEAD') != before)
        c("with git's own message", one('--format=%s') == "Merge branch 'feat/left'", one('--format=%B'))
        c("it's a merge of both", len(one('--format=%P').split()) == 2 and w.read(r + '/README.md') == 'both\n')
        c('clean', status() == [], status())
        a.shot('merged')
        a.until('Push is offered', lambda: a.number('Push 2') or a.number('Push'))
        c("it isn't pushed by itself", w.remote('studio-frontend', 'rev-parse', 'main') != g('rev-parse', 'main'))
    c.step('end a merge', merge)

    def solved():
        """Another repo has a merge that was solved, but never ended. That takes one click."""
        w.write('midmerge/a.txt', 'both\n') if w.exists('midmerge/a.txt') else [
            w.write('midmerge/' + f, 'both\n')
            for f in w.git('midmerge', 'diff', '--name-only', '--diff-filter=U').split('\n')
        ]
        a.press('Needs You')
        row = next(re.search('“([^”]*)”', l).group(1) for l in a.tree() if '“midmerge, ' in l)
        a.until('Commit is offered', lambda: a.number('Commit', row), 8)
        a.press('Commit', row)
        a.until('ended', lambda: len(w.git('midmerge', 'log', '-1', '--format=%P').split()) == 2)
        c('clean', w.status('midmerge') == [], w.status('midmerge'))
        a.press('frontend')
        a.do('wait 0.6')
    c.step('end a solved merge in Needs You', solved)

    def deleted():
        """One side has deleted the file that the other one has changed. No editor can settle that."""
        g('switch', '-q', '-c', 'feat/gone')
        g('rm', '-q', 'README.md')
        g('commit', '-qm', 'Remove the readme')
        g('switch', '-q', 'main')
        w.write(r + '/README.md', 'newer\n')
        g('commit', '-qam', 'Newer readme')
        g('merge', 'feat/gone', ok=False)
        a.until('the file is in conflict', lambda: any('README.md' in l and 'onflict' in l for l in a.tree()))
        name = next(re.search('“([^”]*README.md[^”]*)”', l).group(1) for l in a.tree() if 'README.md' in l and 'onflict' in l)
        c.log.append('\n'.join(a.do('rightclick ' + name, 'items')))
        a.shot('sides')
        a.do('menu Use Theirs')
        commit()
        a.until('merged', lambda: len(one('--format=%P').split()) == 2)
        c("it's gone", not w.exists(r + '/README.md') and status() == [], status())
        w.write(r + '/README.md', 'both\n')
        g('add', 'README.md')
        g('commit', '-qm', 'Readme again')
    c.step('a file that one side has deleted', deleted)

    def rebase():
        both('feat/two', ['first\n', 'second\n'], 'again\n')
        g('switch', '-q', 'feat/two')
        g('rebase', 'main', ok=False)
        a.until('the next conflict', lambda: any('README.md' in l and 'onflict' in l for l in a.tree()))
        for n, text in enumerate(['first and again\n', 'second and again\n']):
            head = g('rev-parse', 'HEAD')
            w.write(r + '/README.md', text)
            commit('Continue')
            a.until(f'step {n + 1}', lambda: g('rev-parse', 'HEAD') != head)
            a.shot(f'rebase-{n + 1}')
        a.until('the branch is back', lambda: g('rev-parse', '--abbrev-ref', 'HEAD') == 'feat/two')
        c('in order, with their messages', w.titles(r, n=3) == ['feat/two 2', 'feat/two 1', 'Main says again'], w.titles(r, n=3))
        c('clean', status() == [], status())
    c.step('end a rebase', rebase)

    def force():
        old = w.remote('studio-frontend', 'rev-parse', 'feat/two')
        a.until('a push by force is offered', lambda: a.number('Force Push…'))
        a.shot('rewritten')
        c('instead of pulling', not any(l.startswith('AXButton “Pull ') for l in a.tree()))
        a.press('Force Push…')
        a.confirm('Force push feat/two?', 'Force Push')
        a.until('the server has it', lambda: w.remote('studio-frontend', 'rev-parse', 'feat/two') == g('rev-parse', 'HEAD'))
        c('it was different before', old != g('rev-parse', 'HEAD'))
        a.until('nothing is left to do', lambda: a.number('Fetch'))
    c.step('push what was rewritten', force)

    def amend():
        g('commit', '--amend', '-qm', 'Better')
        a.until('offered again', lambda: a.number('Force Push…'))
        a.press('Needs You')
        row = 'studio/frontend, feat/two'
        a.until('also in Needs You', lambda: a.number('Force Push…', row))
        a.shot('needs')
        a.press('Force Push…', row)
        a.confirm('Force push feat/two?', 'Force Push')
        a.until('the server has it', lambda: w.remote('studio-frontend', 'log', '-1', '--format=%s', 'feat/two') == 'Better')
    c.step('an amended commit', amend)
    a.shot('end')
    c('quits', a.quit() == 0)
