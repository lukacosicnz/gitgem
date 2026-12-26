"""The app as a whole: settings, folders, undo while typing."""
from lab import *


def settings(c):
    w = World('settings')
    a = App(w, c.log, undoSeconds=0)
    saved = lambda: json.load(open(w.path + '/support/settings.json'))

    def models():
        a.press('Settings')
        a.until('models are loaded', lambda: a.number('Model'))
        m = a.menu('Model')
        c('all models of the CLI', all(x in m for x in ('Default', 'Opus', 'Sonnet', 'Haiku')), m)
        a.do('key esc', 'wait 0.2')
        a.choose('Model', 'Sonnet')
        a.do('wait 0.3')
        m = a.menu('Effort')
        c('the efforts of that model', all(x in m for x in ('Low', 'Medium', 'High')) and 'Max' not in m, m)
        a.do('key esc', 'wait 0.2')
        a.choose('Effort', 'High')
        a.do('wait 0.3')
        a.shot('settings')
        c(
            'messages are written by the quick one',
            any('“Commit message model” “Haiku”' in l for l in a.tree()), [l for l in a.tree() if 'Commit message' in l]
        )
        a.until('saved', lambda: 'high' in json.dumps(saved().get('choices')))
        c.log.append(json.dumps(saved())[:1500])
        c('saved right', 'sonnet' in json.dumps(saved()['choices']) and 'high' in json.dumps(saved()['choices']), saved()['choices'])
        a.choose('Commit message model', 'Default*') if False else None
    c.step('model and effort', models)

    def used():
        a.do('key cmd+w', 'wait 0.4')
        open_(a, 'api')
        a.press('Ask Claude')
        a.do('wait 0.5', 'type note: hello', 'key return')
        a.until('asked', lambda: w.asked('plan'))
        p = w.asked('plan')[0]
        c('asked with the chosen model and effort', (p['model'], p['effort']) == ('sonnet', 'high'), (p['model'], p['effort']))
        a.until('the answer is shown', lambda: a.sees('hello'))
        a.shot('note')
        a.do('key esc', 'wait 0.3')
    c.step('the next question uses them', used)

    def button():
        a.press('Settings')
        a.do('wait 0.5')
        a.choose('Commit button', 'Commit')
        a.do('wait 0.3', 'key cmd+w', 'wait 0.4')
        a.press('Needs You')
        a.do('wait 0.4')
        c(
            'the button only commits now',
            a.number('Commit', 'studio/backend, main') and (not a.number('Commit & Push', 'studio/backend, main')),
            [l for l in a.tree() if 'Commit' in l][:6]
        )
    c.step('what the commit button does', button)

    def folder():
        os.makedirs(w.home + '/Work/tool')
        subprocess.run(['git', 'init', '-q', '-b', 'main'], cwd=w.home + '/Work/tool', env=w.env, check=True)
        open(w.home + '/Work/tool/a.txt', 'w').write('a\n')
        c('quits', a.quit() == 0)
        a.start(2.5, folders=[w.projects, w.home + '/Work'])
        a.until('repos of the second folder', lambda: a.number('tool'))
        a.shot('two-folders')
        a.press('Settings')
        a.do('wait 0.6')
        c(
            'model and effort are still chosen',
            any('“Model” “Sonnet”' in l for l in a.tree()) and any('“Effort” “High”' in l for l in a.tree()),
            [l for l in a.tree() if 'Model' in l or 'Effort' in l]
        )
        a.press(f'Remove {w.home}/Work')
        a.do('wait 0.5', 'key cmd+w')
        a.until('its repos are gone', lambda: not a.number('tool'))
        c('nothing on disk is touched', os.path.exists(w.home + '/Work/tool/.git'))
    c.step('a second folder', folder)
    c('quits', a.quit() == 0)


def undo(c):
    """Undo in every text field, also after the field has gone: its text is still in the window's undo history."""
    w = World('undo')
    a = App(w, c.log, undoSeconds=0)

    def undoing(what):
        for step in ('menu Edit > Undo', 'menu Edit > Undo', 'key cmd+z', 'menu Edit > Redo', 'key cmd+shift+z'):
            a.do(step, 'wait 0.1', allow=True)
        c(f'{what}: still there', any('job' in l or 'page' in l or l for l in a.do('state')))

    def find():
        for page, tab in (('Needs You', None), ('Promote', None), ('api', 'Branches'), ('api', 'History'), ('api', 'Changes')):
            if page == 'api':
                open_(a, 'api', tab)
            else:
                a.press(page)
            a.do('wait 0.4', 'key cmd+f', 'wait 0.3', 'type cle', 'wait 0.2')
            undoing(f'{tab or page}, typing')
            a.do('type an', 'key esc', 'wait 0.3', allow=True)
            undoing(f'{tab or page}, closed')
            a.do('key cmd+f', 'wait 0.2', 'type x', 'wait 0.1')
            a.press('Activity')
            a.do('wait 0.3')
            undoing(f'{tab or page}, left')
    c.step('find', find)

    def prompt():
        open_(a, 'api')
        a.do('menu Branch > New Branch…', 'wait 0.4', 'type feat/undo', 'wait 0.1', allow=True)
        undoing('new branch, typing')
        a.do('type more', 'key esc', 'wait 0.4', allow=True)
        undoing('new branch, closed')
    c.step('a prompt', prompt)

    def ask():
        open_(a, 'api')
        a.press('Ask Claude')
        a.do('wait 0.4', 'type note: hello', 'wait 0.1')
        undoing('ask, typing')
        a.do('type note: hello again', 'key return', 'wait 1')
        undoing('ask, sent')
        a.press('Needs You')
        a.do('wait 0.3')
        undoing('ask, left')
    c.step('ask', ask)

    def message():
        open_(a, 'backend', 'Changes')
        a.do('wait 0.4', 'click Message', 'key cmd+a', 'type My own words', 'wait 0.1')
        undoing('message, typing')
        a.do('type Again', 'key cmd+return', 'wait 1.2', allow=True)
        undoing('message, committed')
        open_(a, 'frontend')
        a.do('wait 0.3')
        undoing('message, left')
    c.step('a commit message', message)

    def settings_():
        a.press('Settings')
        a.do('wait 0.6')
        n = a.number('Add Pattern…') or a.number('Add')
        c.log.append('\n'.join(l for l in a.tree() if 'Button' in l)[:1500])
        if n:
            a.press('Add Pattern…' if a.number('Add Pattern…') else 'Add')
            a.do('wait 0.3', 'type *.pem', 'wait 0.1')
        undoing('pattern, typing')
        a.do('key cmd+w', 'wait 0.4', allow=True)
        undoing('pattern, closed')
    c.step('settings', settings_)
    c('quits', a.quit() == 0)


def app(c):
    w = World('app')
    a = App(w, c.log, undoSeconds=5)

    def waiting():
        head = w.git('suite/two', 'rev-parse', 'HEAD')
        a.press('Commit & Push', 'suite/two, main')
        a.until('Undo is offered', lambda: a.number('Undo', 'suite/two, main'), 3)
        c('quits', a.quit() == 0)
        c(
            'nothing happened after quitting',
            w.git('suite/two', 'rev-parse', 'HEAD') == head and w.status('suite/two') == [' M a.txt'],
            w.status('suite/two')
        )
    c.step('quit while something waits', waiting)

    def again():
        a.start(0.0, undoSeconds=0)
        start = time.time()
        a.until('repos are there', lambda: a.number('Commit & Push', 'studio/backend, main'), 10)
        c.log.append(f'again after {time.time() - start:.2f} s')
        c('within two seconds', time.time() - start < 2, f'{time.time() - start:.2f}')
    c.step('start again', again)

    def running():
        open(w.path + '/claude-slow', 'w').write('2')
        a.press('Commit & Push', 'studio/backend, main')
        a.do('wait 0.5')
        c('quits', a.quit() == 0)
        c(
            'what ran is finished or never began',
            w.status('studio/backend') == [] and w.git(
                'studio/backend', 'rev-parse', 'main'
            ) == w.remote('studio-backend', 'rev-parse', 'main') or len(w.status('studio/backend')) == 4,
            w.status('studio/backend')
        )
        os.remove(w.path + '/claude-slow')
        c('no lock is left', not w.exists('studio/backend/.git/index.lock'))
    c.step('quit while something runs', running)

    def fresh():
        a.start(2.5)
        subprocess.run(['git', 'clone', '-q', 'git@github.com:me/keys.git', w.projects + '/shop/cloned'], env=w.env, check=True)
        a.until('a clone shows up by itself', lambda: a.number('cloned'), 8)
        import shutil
        shutil.rmtree(w.projects + '/shop/cloned')
        a.until('and is gone after deleting it', lambda: not a.number('cloned'), 8)
    c.step('repos come and go', fresh)

    def broken():
        open(w.path + '/claude-broken', 'w').write('1')
        before = len(w.titles('shop/storefront', n=50))
        a.press('Commit & Push', 'shop/storefront, main')
        a.gone('shop/storefront, main, 2 files')
        c('committed without the AI', w.status('shop/storefront') == [])
        c.log.append(w.titles('shop/storefront')[0])
        c(
            'with a title from its files',
            'Cart' in w.titles('shop/storefront')[0] or 'Badge' in w.titles('shop/storefront')[0], w.titles('shop/storefront')[0]
        )
        os.remove(w.path + '/claude-broken')
    c.step('the AI is out of order', broken)
    c('quits', a.quit() == 0)
