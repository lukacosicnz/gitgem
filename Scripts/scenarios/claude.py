#!/usr/bin/python3 -I
"""Stands in for Claude Code. Answers at once, the way the real one does, and writes down how it was asked in ../claude.jsonl.
While ../claude-hold is there it looks around in the files, and with ../claude-broken it fails."""
import json, os, queue, re, sys, threading, time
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


def talk(role):
    """One question, with all that it says until it has the answer. What it is told in the meantime counts."""
    lines, told, wished = queue.Queue(), [], lambda text: re.findall('take only (\\S+)', text)
    threading.Thread(target=lambda: ([lines.put(l) for l in sys.stdin], lines.put(None)), daemon=True).start()

    def say(**line):
        print(json.dumps(line), flush=True)

    def hear(line):
        message = json.loads(line)
        text = message['message']['content'][0]['text']
        say(type='user', isReplay=True, uuid=message['uuid'], message=message['message'])
        return text
    text = hear(lines.get())
    ids = [int(i) for i in re.findall('<conflict id="(\\d+)"', text)]
    log(kind='resolve', ids=ids, text=text)
    file = re.search('<conflict id="\\d+" file="([^"]*)"', text).group(1)
    say(type='system', subtype='init', session_id='s')
    say(type='assistant', uuid='a1', message=dict(content=[dict(type='text', text='I want to see how both values are used.')]))
    say(type='assistant', uuid='a2', message=dict(content=[dict(type='tool_use', id='t1', name='Read', input=dict(file_path=os.getcwd() + '/' + file))]))
    numbered = ''.join(f'{i + 1}\t{l}' for i, l in enumerate(open(file))) if os.path.exists(file) else ''
    say(type='user', message=dict(role='user', content=[dict(type='tool_result', tool_use_id='t1', content=numbered)]))
    end = time.time() + 40
    while os.path.exists(W + '/claude-hold') and time.time() < end or not lines.empty():
        try:
            line = lines.get(timeout=0.1)
        except queue.Empty:
            continue
        if line is None:
            break
        told.append(hear(line))
        say(type='assistant', uuid=f'b{len(told)}', message=dict(content=[dict(type='text', text='Understood.')]))
    if os.path.exists(W + '/claude-broken'):
        say(type='system', subtype='api_retry', attempt=1, max_retries=5, error='overloaded')
        say(type='result', subtype='success', is_error=True, result='API Error: 529 Overloaded')
        sys.exit(1)
    log(kind='told', told=told)
    # The last word counts. What was said before it was asked is in the question.
    wishes = [w for t in [text] + told for w in wished(t)]
    take = dict(main='trunk', production='branch').get(wishes[-1], 'trunk_branch') if wishes else 'trunk_branch'
    odd = os.path.exists(W + '/claude-doubts')
    say(type='assistant', uuid='a3', message=dict(content=[dict(type='tool_use', id='t2', name='StructuredOutput', input={})]))
    answer(value=dict(answers=[dict(id=i, trunk_did='tries more often', branch_did='tries once', contradict=odd and not wishes, branch_is='needed', take=take, lines=[]) for i in ids]))


if opt('--input-format') == 'stream-json' and opt('--system-prompt'):
    talk(opt('--system-prompt'))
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
log(kind='unknown', args=A)
print(json.dumps(dict(type='result', subtype='success', is_error=True, result="fake claude doesn't know that")))
sys.exit(1)
