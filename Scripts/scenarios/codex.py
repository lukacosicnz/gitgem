#!/usr/bin/python3 -I
"""Stands in for a Codex whose user has nothing left to spend, until ../codex-works is there. Writes down each question in ../codex.jsonl."""
import json, os, re, sys
W = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
A = sys.argv[1:]


def say(**line):
    print(json.dumps(line), flush=True)


if '--version' in A:
    print('codex-cli 0.180.0')
elif A[:2] == ['login', 'status']:
    print('Logged in using ChatGPT')
elif A[:1] == ['app-server']:
    for line in sys.stdin:
        message = json.loads(line)
        method, told = message.get('method'), message.get('params', {})
        if method == 'initialize':
            say(id=message['id'], result=dict(userAgent='codex'))
        elif method == 'config/read':
            say(id=message['id'], result=dict(config=dict()))
        elif method == 'thread/start':
            say(id=message['id'], result=dict(thread=dict(id='T'), approvalPolicy='never', sandbox=dict(type='readOnly')))
        elif method == 'turn/start':
            # It looks at something first. Then it has to do with the limit as well.
            text = told['input'][0]['text']
            open(W + '/codex.jsonl', 'a').write(json.dumps(dict(text=text)) + '\n')
            say(id=message['id'], result=dict(turn=dict(id='t', status='inProgress')))
            say(method='item/completed', params=dict(threadId='T', item=dict(type='agentMessage', id='1', phase='commentary', text='I look for where it is used.')))
            step = dict(type='commandExecution', id='2', command="/bin/zsh -lc 'rg -n Value3 src'", commandActions=[])
            say(method='item/started', params=dict(threadId='T', item=step))
            say(method='item/completed', params=dict(threadId='T', item=dict(step, exitCode=0, aggregatedOutput='src/App.cs:7:    public int Value3\n')))
            works = os.path.exists(W + '/codex-works')
            if works:
                ids = [int(i) for i in re.findall('<conflict id="(\\d+)"', text)]
                answers = [dict(id=i, trunk_did='a', branch_did='b', contradict=False, branch_is='needed', take='trunk_branch', lines=[]) for i in ids]
                say(method='item/completed', params=dict(threadId='T', item=dict(type='agentMessage', id='3', phase='final_answer', text=json.dumps(dict(answers=answers)))))
            error = None if works else dict(message="You've hit your usage limit. Upgrade to Pro or try again in 5 days")
            say(method='turn/completed', params=dict(threadId='T', turn=dict(id='t', status='completed' if works else 'failed', error=error)))
        elif message.get('id') == 2:
            models = [dict(model='gpt-6.3-astra', displayName='GPT-6.3-Astra', isDefault=True), dict(model='gpt-6-luna', displayName='GPT-6-Luna')]
            say(id=2, result=dict(data=models))
else:
    text = sys.stdin.read()
    open(W + '/codex.jsonl', 'a').write(json.dumps(dict(text=text)) + '\n')
    if not os.path.exists(W + '/codex-works'):
        say(type='turn.failed', error=dict(message="You've hit your usage limit. Upgrade to Pro or try again in 5 days"))
        sys.exit(1)
    plan = dict(commands=['git switch -c feat/by-codex'], note='')
    say(type='item.completed', item=dict(type='agent_message', text=json.dumps(plan) if '<request>' in text else 'Written by Codex'))
    say(type='turn.completed')
