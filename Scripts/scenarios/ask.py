"""Ask: an AI tool makes a plan, the user looks at it, then it runs."""
from lab import *


def ask(c):
    w = World('ask')
    a = App(w, c.log, undoSeconds=0)
    g = lambda *x, **k: w.git('studio/backend', *x, **k)
    there = lambda n: g('rev-parse', '--verify', '-q', n, ok=False)

    def say(text):
        a.press('Ask Claude')
        a.do('wait 0.5', 'type ' + text, 'key return')

    def plan():
        open_(a, 'backend')
        say('Move my work onto a branch')
        a.until('a plan', lambda: a.number('Run 5'))
        a.shot('plan')
        t = a.tree()
        c(
            'the commands are listed',
            any('git switch -c feat/by-ai' in l for l in t) and any('git push -u origin feat/by-ai' in l for l in t)
        )
        c('nothing has run yet', there('feat/by-ai') is None and len(w.status('studio/backend')) == 4)
        c(
            'the AI knows the situation',
            'feat/v3-price' in w.asked('plan')[0]['text'] and 'production' in w.asked('plan')[0]['text'],
            w.asked('plan')[0]['text'][:600]
        )
        c('no secret in it', 'SECRET' not in w.asked('plan')[0]['text'])
        a.press('Run 5')
        a.until('all ran', lambda: a.number('Done'), 15)
        a.shot('ran')
        c(
            'the branch is there and pushed',
            there('feat/by-ai') and there('feat/by-ai') == w.remote('studio-backend', 'rev-parse', '--verify', '-q', 'feat/by-ai', ok=False)
        )
        c('back on main, clean', g('branch', '--show-current') == 'main' and w.status('studio/backend') == [], w.status('studio/backend'))
    c.step('a plan, looked at, then run', plan)

    def undo():
        a.press('Undo')
        a.until(
            'everything is as before',
            lambda: len(w.status('studio/backend')) == 4 and there('feat/by-ai') is None and (g('branch', '--show-current') == 'main')
        )
        a.do('wait 0.4')
        c('the panel is empty again', not a.number('Undo'))
        a.do('key esc', 'wait 0.3')
    c.step('undo a plan', undo)

    def fails():
        say('run: git switch -c feat/half; git merge no-such-branch; git push')
        a.until('a plan', lambda: a.number('Run 3'))
        a.press('Run 3')
        a.until('it stops at the second', lambda: any('failed' in l for l in a.tree()))
        a.shot('failed')
        c("the third didn't run", w.remote('studio-backend', 'rev-parse', '--verify', '-q', 'feat/half', ok=False) is None)
        a.press('Undo')
        a.until('back', lambda: there('feat/half') is None and g('branch', '--show-current') == 'main')
        a.do('key esc', 'wait 0.3')
    c.step('a plan that fails halfway', fails)

    def forbidden():
        say('run: rm -rf src; git status')
        a.until("it's refused", lambda: a.sees('Not allowed'))
        c("can't be run", not a.number('Run 2'))
        c('nothing is gone', w.exists('studio/backend/src/App.cs'))
        a.shot('forbidden')
        a.do('key esc', 'wait 0.3')
    c.step("a command that isn't git", forbidden)

    def isolated():
        a.press('Ask Claude')
        a.do('wait 0.4', 'key cmd+a', 'type run: git switch -c feat/isolated; git commit --allow-empty -m Isolated', 'key return')
        a.until('a plan', lambda: a.number('Run 2'))
        head = g('rev-parse', 'HEAD')
        a.choose('More for Run 2', 'Run in a Worktree')
        a.until('done', lambda: a.number('Done'), 15)
        c('the branch is there', there('feat/isolated') and g('log', '-1', '--format=%s', 'feat/isolated') == 'Isolated')
        c(
            'the checkout is untouched',
            g('rev-parse', 'HEAD') == head and len(w.status('studio/backend')) == 4 and (g('branch', '--show-current') == 'main')
        )
        c('no worktree is left', len(g('worktree', 'list').split('\n')) == 2, g('worktree', 'list'))
        a.press('Done')
        a.do('wait 0.3')
    c.step('in a worktree of its own', isolated)

    def stop():
        open(w.path + '/claude-slow', 'w').write('30')
        say('note: too late')
        a.until('it thinks', lambda: a.number('Stop'), 5)
        a.press('Stop')
        a.until('stopped', lambda: not a.number('Stop'), 5)
        os.remove(w.path + '/claude-slow')
        a.do('wait 0.3')
        c('no answer comes later', not a.sees('too late” '))
        a.do('key esc', 'wait 0.3')
    c.step('stop thinking', stop)
    c('quits', a.quit() == 0)


def tools(c):
    """Codex has nothing left, Claude stands in for it, Antigravity isn't signed in."""
    import shutil
    w = World('tools')
    shutil.copy(HERE + '/codex.py', w.path + '/bin/codex')
    open(w.path + '/bin/agy', 'w').write('#!/bin/sh\n[ "$1" = --version ] && echo 1.5.23 && exit\necho "Error: Please sign in to view available models." >&2\nexit 1\n')
    for name in ('codex', 'agy'):
        os.chmod(w.path + '/bin/' + name, 0o755)
    a = App(w, c.log, undoSeconds=0, message='files')
    asked = lambda: len(open(w.path + '/codex.jsonl').readlines()) if os.path.exists(w.path + '/codex.jsonl') else 0

    def next_():
        open_(a, 'backend')
        a.until('Codex comes first', lambda: a.number('Ask Codex'))
        a.press('Ask Codex')
        a.do('wait 0.5', 'type run: git switch -c feat/next', 'key return')
        a.until('there is a plan anyway', lambda: a.number('Run') or a.number('Run 1'))
        c('Codex was asked once, then Claude', asked() == 1 and len(w.asked('plan')) == 1, f"{asked()} {len(w.asked('plan'))}")
        a.shot('stood-in')
        lines = a.menu('AI')
        c('Codex says why it is greyed out', any('Codex – You' in l and 'usage limit' in l and '(disabled)' in l for l in lines.split('\n')), lines)
        c('so does Antigravity', 'Antigravity – Not signed in (disabled)' in lines and '✓ Claude Code' in lines, lines)
        a.press('Cancel')
        a.do('wait 0.3')
    c.step('the next one answers', next_)

    def rests():
        a.until('the button says who is asked', lambda: a.number('Ask Claude'))
        a.press('Ask Claude')
        a.do('wait 0.5', 'type run: git switch -c feat/other', 'key return')
        a.until('a plan', lambda: a.number('Run') or a.number('Run 1'))
        c('Codex was left alone', asked() == 1 and len(w.asked('plan')) == 2)
        a.press('Cancel')
        a.do('wait 0.3')
        a.quit()
        a.start()
        open_(a, 'backend')
        a.until('it is known after the next launch', lambda: a.number('Ask Claude') and not a.number('Ask Codex'))
        c('still nobody has asked Codex', asked() == 1)
    c.step('nobody tries again', rests)

    def again():
        a.press('Ask Claude')
        a.do('wait 0.5')
        a.choose('AI', 'Check Again')
        a.until('it was asked once more', lambda: asked() == 2)
        a.do('wait 0.5')
        c('and still has nothing', a.number('Ask Codex') is None)
        open(w.path + '/codex-works', 'w').close()
        a.choose('AI', 'Check Again')
        a.until('it is back', lambda: a.number('Ask Codex'))
        texts = [json.loads(l)['text'] for l in open(w.path + '/codex.jsonl')][1:]
        c("nothing of the user's was in that", all('hello.txt' in t and 'backend' not in t for t in texts), texts)
        a.do('key esc', 'wait 0.3')
        a.press('Ask Codex')
        a.do('wait 0.5', 'type anything', 'key return')
        a.until('a plan of its own', lambda: a.number('Run') or a.number('Run 1'))
        c('from Codex', a.sees('git switch -c feat/by-codex') and len(w.asked('plan')) == 2)
        a.press('Cancel')
    c.step('check again', again)
    c('quits', a.quit() == 0)
