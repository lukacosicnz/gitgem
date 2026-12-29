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

    def explain():
        a.until('all of it waits for production', lambda: a.number('Promote 7', 'studio/backend'))
        trees = g('worktree', 'list')
        a.press('Explain production', 'studio/backend')
        a.until('it says what that would change', lambda: a.sees('Check first') and a.sees('it can do more') and a.sees('Old jobs wait') and a.sees('about jobs.'))
        c('all of the panel is about that', not a.sees('Feature6.cs') and a.number('Send') is None)
        a.shot('explained')
        a.press('Copy')
        copied = '\n'.join(a.do('clipboard'))
        c('all of it is on the clipboard', copied.startswith('clipboard: Description\nAll of it is about jobs.\n- Studio: it can do more\n\nCheck first\nLook at old jobs first\n- Medium: Old jobs wait ('), copied)
        asked = w.asked('explain')
        c('it was told what goes where', 'All that dev has and production hasn' in asked[0]['text'] and len(re.search('<commits>\n(.*?)\n</commits>', asked[0]['text'], re.S).group(1).split('\n')) == 7, asked[0]['text'][:1500])
        c('it had the changes', asked[0]['diff'].startswith('diff --git'), asked[0]['diff'][:300])
        a.press('Close', 'Explanation')
        a.until('it is gone', lambda: not a.sees('Old jobs wait'))
        a.press('Explain production', 'studio/backend')
        a.until('it is back', lambda: a.sees('Old jobs wait'))
        c('nobody was asked again', len(w.asked('explain')) == 1)
        a.do('set Message Claude Code=Do old jobs still wait?')
        a.until('it can be sent', lambda: a.number('Send'))
        a.press('Send')
        a.until('it answers', lambda: a.sees('You: Do old jobs still wait?') and a.sees('all of them are through') and a.sees('Seems safe'))
        a.shot('answered')
        asked = w.asked('explain')
        c('it knew what it had said', len(asked) == 2 and asked[1]['said'] == 'Do old jobs still wait?' and 'medium: Old jobs wait' in asked[1]['text'], asked[-1]['text'][-2500:])
        c('nothing has happened', w.remote('studio-backend', 'rev-list', '--count', 'production..main') == '7' and g('worktree', 'list') == trees, g('worktree', 'list'))
        a.until('its folder is gone', lambda: not os.path.exists(w.projects + '/studio/backend/.git/gitgem'))
        a.press('Close', 'Explanation')
    c.step('what it would change', explain)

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
        a.until('it says why', lambda: a.sees('529 Overloaded') and a.sees('No answer for 1'))
        a.shot('failed')
        os.remove(w.path + '/claude-broken')
        # Something can't be right, so it isn't merged.
        open(w.path + '/claude-flaw', 'w').close()
        a.press('Continue', 'studio/limits')
        a.until('it says what is wrong', lambda: a.sees('1 problem') and a.sees('App.cs, Value3 is there twice'))
        a.shot('flaw')
        t = '\n'.join(a.tree())
        c('both sides are shown', 'Value3 { get; set; } = 5' in t and 'Value3 { get; set; } = 1' in t, t[-1500:])
        asked = w.asked('resolve')[-1]['text']
        c('it was told what this is about', all(x in asked for x in ('production is a stage on the way', 'Retry once', 'Each try is billed.', 'Retry more')), asked[:3000])
        checked = w.asked('review')[-1]
        c('it saw all of it', 'Value3 { get; set; } = 1;' in checked['now'] and '<<<<' not in checked['now'] and checked['changes'], checked['now'][:1500])
        c('nothing has happened yet', server('rev-parse', 'main') == main and w.status('studio/limits') == [], w.status('studio/limits'))
        # Now it can be fixed. The rest happens without another click.
        os.remove(w.path + '/claude-flaw')
        open(w.path + '/claude-fix', 'w').write(next(l for l in checked['now'].split('\n') if 'Value9 ' in l))
        a.press('Continue', 'studio/limits')
        a.until('main has them', lambda: server('rev-list', '--count', 'main..production') == '0')
        c("it's a merge of both", server('log', '-1', '--format=%P', 'main') == f'{main} {production}')
        text = server('show', 'main:src/App.cs')
        c('nobody was asked about the conflict again', len(w.asked('resolve')) == 2, len(w.asked('resolve')))
        c('with the fix', '// By the review' in text and 'Value9 ' not in text, text)
        a.until('it says so', lambda: a.sees('Merged') and a.sees('Review, 1 fixed'))
        a.shot('merged')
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


def run(c):
    """How the AI solves conflicts: what it says, what one says to it, and what is left when nobody can."""
    w = World('run')
    disagree(w)
    shutil.copy(HERE + '/codex.py', w.path + '/bin/codex')
    os.chmod(w.path + '/bin/codex', 0o755)
    # Whoever wants to see the answers first does the last step.
    a = App(w, c.log, undoSeconds=0, runsPlans=False)
    server = lambda *x: w.remote('studio-limits', *x)
    hold, broken = w.path + '/claude-hold', w.path + '/claude-broken'
    main = server('rev-parse', 'main')
    told = lambda: [t for m in w.asked('told') for t in m['told']]
    a.press('Promote')
    a.until('git is known to fail', lambda: a.number('Merge with AI', 'studio/limits'))

    def live():
        open(hold, 'w').close()
        a.press('Merge with AI', 'studio/limits')
        a.until('Codex has given up and Claude looks at the file', lambda: a.sees('Read src/App.cs'))
        t = '\n'.join(a.tree())
        c('what Codex did', 'rg -n Value3 src' in t and 'src/App.cs:7:' in t)
        c('why it stopped', "You've hit your usage limit. Upgrade to Pro or try again in 5 days" in t, t[-2500:])
        c('what Claude says', 'I want to see how both values are used.' in t and 'Solving' in t)
        a.shot('live')
    c.step('one sees what they do', live)

    def steer():
        a.press('App.cs, thinking, 1') if a.number('App.cs, thinking, 1') else None
        a.do('set Message Claude Code about App.cs=take only production')
        a.until('it can be sent', lambda: a.number('Send'))
        a.press('Send')
        a.until('it has read that', lambda: a.sees('You: take only production') and a.sees('Understood.') and not a.sees('not read yet'))
        a.shot('steered')
        os.remove(hold)
        a.until('there are answers', lambda: a.number('Merge Back', 'studio/limits'))
        c('it was about the file', len(told()) == 1 and told()[0].startswith('About src/App.cs: take only production\n'), told())
        t = '\n'.join(a.tree())
        c('it did that', 'takes production' in t and 'Solved' in t, t[-2500:])
        a.shot('solved')
    c.step('one says something while it works', steer)

    def correct():
        a.do('set Message Claude Code about App.cs=no, take only main')
        a.until('it can be sent', lambda: a.number('Send'))
        a.press('Send')
        a.until('another answer', lambda: a.sees('takes main') or a.press('Conflicts, 1') and a.sees('takes main'))
        c('it knew what it had said before', '<last_answer>' in w.asked('resolve')[-1]['text'] and len(w.asked('resolve')) == 2, len(w.asked('resolve')))
        c('it is still one conflict', a.sees('Claude Code, 1 of 1'), [l for l in a.tree() if 'Claude Code' in l])
        a.shot('corrected')
    c.step('and after that', correct)

    def restart():
        a.quit()
        a.start()
        a.press('Promote')
        a.press('studio/limits')
        a.until('all is still there', lambda: a.number('Merge Back', 'studio/limits') and a.sees('Solved'))
        a.press('Output')
        a.until('what was said as well', lambda: a.sees('You: no, take only main'))
        c('nobody was asked again', len(w.asked('resolve')) == 2)
        a.shot('restarted')
    c.step('it is there after the next launch', restart)

    def fail():
        w.write('studio/limits/src/App.cs', w.read('studio/limits/src/App.cs').replace('Value3 { get; set; } = 5;', 'Value3 { get; set; } = 6;'))
        w.git('studio/limits', '-c', 'commit.template=', 'commit', '-qam', 'Retry even more')
        w.git('studio/limits', 'push', '-q')
        a.until('what it answered no longer fits', lambda: a.number('Merge with AI', 'studio/limits') or a.number('Continue', 'studio/limits'), 20)
        c('it says what happened', a.sees('main moved on') and a.sees('App.cs, changed, 1'), [l for l in a.tree() if 'App.cs' in l])
        a.shot('moved')
        open(broken, 'w').close()
        a.press('Merge with AI' if a.number('Merge with AI', 'studio/limits') else 'Continue', 'studio/limits')
        a.until('it says why', lambda: a.sees('529 Overloaded') and a.sees('no answer for 1'))
        c('nobody has tried in vain again', len([l for l in open(w.path + '/codex.jsonl')]) == 1)
        a.shot('failed')
        a.press('Close')
        a.until('the commits are there instead', lambda: a.sees('Commits') and not a.sees('Steps'))
        a.press('Output')
        os.remove(broken)
        a.press('Continue', 'studio/limits')
        a.until('there are answers', lambda: a.number('Merge Back', 'studio/limits'))
        c('nothing has happened yet', w.status('studio/limits') == [])
        # The answers still belong to the same commits after the next launch.
        a.quit()
        a.start()
        a.press('Promote')
        a.press('studio/limits')
        a.until('the answers are still there', lambda: a.number('Merge Back', 'studio/limits') and a.sees('Solved'))
        a.press('Merge Back', 'studio/limits')
        a.until('main has them', lambda: server('rev-list', '--count', 'main..production') == '0')
        a.until('it says so', lambda: a.sees('Merged') and a.sees('merged '))
        c('which commit', a.sees(server('rev-parse', '--short=7', 'main')), server('rev-parse', '--short=7', 'main'))
        a.shot('merged')
        a.press('studio/frontend')
        a.press('studio/limits')
        a.until('and that is over', lambda: a.sees('Commits') and not a.sees('merged '))
        c('no worktree is left', len(w.git('studio/limits', 'worktree', 'list').split('\n')) == 1)
    c.step('when nobody has an answer', fail)
    c('quits', a.quit() == 0)
