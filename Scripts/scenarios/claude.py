#!/usr/bin/python3 -I
"""Stands in for Claude Code. Answers at once, the way the real one does, and writes down how it was asked in ../claude.jsonl."""
import json, os, re, sys, time
W = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
A = sys.argv[1:]


def opt(name):
    return A[A.index(name) + 1] if name in A else None


def log(**more):
    open(W + '/claude.jsonl', 'a').write(
        json.dumps(dict(model=opt('--model'), effort=opt('--effort'), tools=opt('--tools'), cwd=os.getcwd(), **more)) + '\n'
    )


def answer(text=None, value=None):
    print(
        json.dumps(
            dict(
                type='result', subtype='success', is_error=False, result=text if text is not None else json.dumps(value),
                **{} if value is None else dict(structured_output=value)
            )
        ),
        flush=True
    )
    sys.exit(0)
if '--version' in A:
    print('2.1.346 (Claude Code)')
    sys.exit(0)
if A[:2] == ['auth', 'status']:
    print(json.dumps(dict(loggedIn=True)))
    sys.exit(0)
if opt('--input-format') == 'stream-json':
    sys.stdin.readline()
    all_ = ['low', 'medium', 'high', 'xhigh', 'max']
    models = [
        dict(value='default', displayName='Default (recommended)', description='Opus', supportedEffortLevels=all_),
        dict(value='opus', displayName='Opus', description='Most capable', supportedEffortLevels=all_),
        dict(value='sonnet', displayName='Sonnet', description='Everyday', supportedEffortLevels=['low', 'medium', 'high']),
        dict(value='haiku', displayName='Haiku', description='Fastest', supportedEffortLevels=[])
    ]
    print(
        json.dumps(
            dict(
                type='control_response',
                response=dict(subtype='success', request_id='models', response=dict(models=models, account=dict(tokenSource='oauth')))
            )
        )
    )
    sys.stdin.read()
    sys.exit(0)
text, role = sys.stdin.read(), opt('--system-prompt') or ''
slow = float(open(W + '/claude-slow').read()) if os.path.exists(W + '/claude-slow') else 0
time.sleep(slow)
if os.path.exists(W + '/claude-broken'):
    print(json.dumps(dict(type='result', subtype='success', is_error=True, result='API Error: 529 Overloaded')))
    sys.exit(1)
if role.startswith('You write the titles'):
    files = re.findall('^(?:diff --git a/(\\S+)|(?:[AMDR]|new|changed|deleted)\\S*\\s+(\\S+))', text.split('<changes>')[-1], re.M)
    names = [a or b for a, b in files]
    log(kind='message', text=text)
    answer('Fake title for ' + (os.path.basename(names[0]) if names else 'these changes'))
if role.startswith('You turn what somebody'):
    request = re.search('<request>\\n(.*?)\\n</request>', text, re.S).group(1)
    log(kind='plan', request=request, text=text)
    # "run: git a; git b" is a plan by itself, "note: x" one without commands.
    if request.startswith('run: '):
        answer(value=dict(commands=[c.strip() for c in request[5:].split(';')], note=''))
    if request.startswith('note: '):
        answer(value=dict(commands=[], note=request[6:]))
    if 'onto a branch' in request:
        answer(
            value=dict(
                commands=[
                    'git switch -c feat/by-ai', 'git add -A', 'git commit -m "Work on a branch"', 'git push -u origin feat/by-ai',
                    'git switch main'
                ],
                note=''
            )
        )
    answer(value=dict(commands=['git status'], note="I don't know that one"))
if role.startswith('You merge two versions'):
    ids = [int(i) for i in re.findall('<conflict id="(\\d+)"', text)]
    log(kind='resolve', ids=ids, text=text)
    answer(value=dict(answers=[dict(id=i, trunk_did='a', branch_did='b', contradict=False, take='trunk_branch', lines=[]) for i in ids]))
log(kind='unknown', args=A)
print(json.dumps(dict(type='result', subtype='success', is_error=True, result="fake claude doesn't know that")))
sys.exit(1)
