"""From stage to stage, and back."""
import shutil
from lab import *


def disagree(w):
    """studio/limits: like studio/hotfix, but production's last fix is in a line that main has changed as well."""
    shutil.copytree(w.path + '/remotes/studio-hotfix.git', w.path + '/remotes/studio-limits.git')
    shutil.copytree(w.projects + '/studio/hotfix', w.projects + '/studio/limits')
    g = lambda *x: w.git('studio/limits', '-c', 'commit.template=', *x)
    g('remote', 'set-url', 'origin', 'git@github.com:me/studio-limits.git')
    app = w.read('studio/limits/src/App.cs')

    def commit(title, *changes):
        text = app
        for old, new in changes:
            assert old in text
            text = text.replace(old, new)
        w.write('studio/limits/src/App.cs', text)
        g('commit', '-qam', title)
        g('push', '-q')
    g('switch', '-q', '-c', 'production', 'origin/production')
    commit('Retry once\n\nEach try is billed.', ('Value3 { get; set; } = 3;', 'Value3 { get; set; } = 1;'), ('Value15 { get; set; } = 15;', 'Value15 { get; set; } = 1515;'))
    g('switch', '-q', 'main')
    g('branch', '-q', '-D', 'production')
    commit('Retry more', ('Value3 { get; set; } = 3;', 'Value3 { get; set; } = 5;'))


def promote(c):
    w = World('promote')
    disagree(w)
    a = App(w, c.log, undoSeconds=0)
    at = lambda repo, ref: w.remote(repo.replace('/', '-'), 'rev-parse', ref)
    g = lambda *x, **k: w.git('studio/backend', *x, **k)
    a.press('Promote')
    a.until('the table is there', lambda: a.number('studio/backend'))

    def first():
        a.press('Promote 2', 'studio/backend')
        a.until('dev is where main is', lambda: at('studio/backend', 'dev') == at('studio/backend', 'main'))
        c(
            'nothing local has changed',
            len(w.status('studio/backend')) == 4 and g('branch', '--show-current') == 'main', w.status('studio/backend')
        )
        a.until('nothing waits for dev', lambda: not a.number('2 →', 'studio/backend'))
        c("production didn't move", w.remote('studio-backend', 'rev-list', '--count', 'production..main') == '7')
        a.shot('promoted')
    c.step('main to dev', first)

    def table():
        a.press('Promote 7', 'studio/backend')
        a.until('production too', lambda: at('studio/backend', 'production') == at('studio/backend', 'main'))
    c.step('dev to production', table)

    def through():
        m = a.menu('More for Promote 3', 'studio/frontend')
        c('all the way is offered', 'main → dev → production' in m, m)
        a.do('menu main → dev → production')
        a.until('both stages', lambda: at('studio/frontend', 'dev') == at('studio/frontend', 'main') == at('studio/frontend', 'production'))
    c.step('all the way at once', through)

    def back():
        extra = w.git('studio/hotfix', 'log', '--format=%s', 'origin/main..origin/production').split('\n')
        a.press('Merge Back', 'studio/hotfix')
        a.until('main has them', lambda: w.remote('studio-hotfix', 'rev-list', '--count', 'main..production') == '0')
        a.do('wait 0.5')
        t = w.git('studio/hotfix', 'log', '--format=%s', '-8', 'origin/main')
        c('both hotfixes are in main', all(e in t for e in extra), t)
        a.until('now it can be promoted', lambda: a.number('Merge Back', 'studio/hotfix') is None)
        a.shot('back')
        c('clean', w.status('studio/hotfix') == [] and w.git('studio/hotfix', 'branch', '--show-current') == 'main')
    c.step('merge back', back)

    def solve():
        server = lambda *x: w.remote('studio-limits', *x)
        main, production = server('rev-parse', 'main'), server('rev-parse', 'production')
        a.until('git is known to fail', lambda: a.number('Merge with AI', 'studio/limits'))
        open(w.path + '/claude-broken', 'w').close()
        a.press('Merge with AI', 'studio/limits')
        a.until('it says why', lambda: any('Overloaded' in l for l in a.tree()))
        a.shot('failed')
        os.remove(w.path + '/claude-broken')
        a.press('Try Again')
        a.until('there are answers', lambda: a.number('Merge Back', 'studio/limits'))
        a.shot('solved')
        t = '\n'.join(a.tree())
        c('both sides are shown', 'Value3 { get; set; } = 5' in t and 'Value3 { get; set; } = 1' in t, t[-1500:])
        asked = w.asked('resolve')[-1]['text']
        c('it was told what this is about', all(x in asked for x in ('production is a stage on the way', 'Retry once', 'Each try is billed.', 'Retry more')), asked[:3000])
        c('nothing has happened yet', server('rev-parse', 'main') == main and w.status('studio/limits') == [], w.status('studio/limits'))
        a.press('Merge Back', 'studio/limits')
        a.until('main has them', lambda: server('rev-list', '--count', 'main..production') == '0')
        c("it's a merge of both", server('log', '-1', '--format=%P', 'main') == f'{main} {production}')
        text = server('show', 'main:src/App.cs')
        c('with the answer', all(x in text for x in ('Value3 { get; set; } = 5;', 'Value3 { get; set; } = 1;', '= 1515;')) and '<<<<' not in text, text)
        a.until('now it can be promoted', lambda: a.number('Merge with AI') is None and a.number('Merge Back', 'studio/limits') is None)
        c('clean', w.status('studio/limits') == [] and w.git('studio/limits', 'rev-parse', 'HEAD') == server('rev-parse', 'main'))
        c('no worktree is left', len(w.git('studio/limits', 'worktree', 'list').split('\n')) == 1)
    c.step('merge back with the AI', solve)

    def roll():
        open_(a, 'frontend', 'Promote')
        a.do('wait 0.6')
        a.shot('tab')
        t = a.tree()
        c.log.append('\n'.join(l for l in t if l.startswith('AXButton'))[-2500:])
        a.press(next(re.search('“([^”]*)”', l).group(1) for l in t if '“Studio change 3' in l))
        a.do('wait 0.6')
        a.shot('picked')
        t = a.tree()
        c.log.append('\n'.join(l for l in t if l.startswith('AXButton'))[-1500:])
        a.press('Roll Back 2')
        a.until('production went back', lambda: w.remote('studio-frontend', 'log', '-1', '--format=%s', 'production') == 'Studio change 3')
        c('dev stays', at('studio/frontend', 'dev') == at('studio/frontend', 'main'))
    c.step('roll back', roll)
    a.shot('end')
    c('quits', a.quit() == 0)
