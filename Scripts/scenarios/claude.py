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
        json.dumps(dict(model=opt('--model'), effort=opt('--effort'), free='--dangerously-skip-permissions' in A, cwd=os.getcwd(), **more)) + '\n'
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


def plan(text):
    """The commands somebody wants, or what to say to them."""
    request = re.search('<request>\\n(.*?)\\n</request>', text, re.S).group(1)
    log(kind='plan', request=request, text=text)
    # "run: git a; git b" is a plan by itself, "note: x" one without commands. "look: git a" wants to see what that writes, and says the end of it.
    if request.startswith('run: ') and '\n[failed] ' in text:
        answer(value=dict(commands=[], answer="It didn't work"))
    if request.startswith('run: '):
        answer(value=dict(commands=[c.strip() for c in request[5:].split(';')], answer=''))
    if request.startswith('note: '):
        answer(value=dict(commands=[], answer=request[6:]))
    if request.startswith('look: '):
        seen = re.search('<results>\\n(.*?)\\n</results>', text, re.S)
        answer(value=dict(commands=[] if seen else [request[6:]], answer='The last line is **' + seen.group(1).split('\n')[-1] + '**' if seen else ''))
    if 'onto a branch' in request:
        answer(
            value=dict(
                commands=[
                    'git switch -c feat/by-ai', 'git add -A', 'git commit -m "Work on a branch"', 'git push -u origin feat/by-ai',
                    'git switch main'
                ],
                answer=''
            )
        )
    answer(value=dict(commands=[], answer="I don't know that one"))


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
    if role.startswith('You help somebody with a git repo'):
        time.sleep(float(open(W + '/claude-slow').read()) if os.path.exists(W + '/claude-slow') else 0)
        plan(text)
    if role.startswith('You check the result of a merge'):
        # With ../claude-flaw something is wrong that it can't do anything about, and with ../claude-fix it can.
        file = re.search('<place file="([^"]*)"', text).group(1)
        log(kind='review', text=text, now=open(file).read(), changes=os.path.exists('.gitgem/branch.diff'))
        say(type='assistant', uuid='r1', message=dict(content=[dict(type='text', text='I look for who uses it.')]))
        fix = os.path.exists(W + '/claude-fix') and '<fixed>' not in text
        answer(value=dict(
            fixes=[dict(file=file, find=[open(W + '/claude-fix').read()], replace=['    // By the review'], why='it was still used')] if fix else [],
            flaws=[dict(file=file, line=7, what='Value3 is there twice')] if os.path.exists(W + '/claude-flaw') else []
        ))
    if role.startswith('You look at changes before they go live'):
        said = re.search('Now the person who decides about it says:\n- (.*)', text)
        log(kind='explain', text=text, diff=open('.gitgem/changes.diff').read(), said=said and said.group(1))
        if said:
            say(type='assistant', uuid='e2', message=dict(content=[dict(type='text', text='I look at the jobs.')]))
            answer(value=dict(reply='No, all of them are through', changed=True, verdict='safe', reason='Nothing waits', risks=[]))
        say(type='assistant', uuid='e1', message=dict(content=[dict(type='text', text='I look for what could break.')]))
        file = re.search('<files>\n(\\S+)', text).group(1)
        answer(value=dict(description='All of it is about jobs.', reply='', changes=['Studio: it can do more'], risks=[dict(level='medium', what='Old jobs wait', file=file, line=3)], verdict='check', reason='Look at old jobs first'))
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


if opt('--input-format') == 'stream-json' and opt('--append-system-prompt'):
    talk(opt('--append-system-prompt'))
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
text, role = sys.stdin.read(), opt('--append-system-prompt') or ''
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
log(kind='unknown', args=A)
print(json.dumps(dict(type='result', subtype='success', is_error=True, result="fake claude doesn't know that")))
sys.exit(1)
