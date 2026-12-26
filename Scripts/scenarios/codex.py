#!/usr/bin/python3 -I
"""Stands in for a Codex whose user has nothing left to spend, until ../codex-works is there. Writes down each question in ../codex.jsonl."""
import json, os, sys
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
        if json.loads(line).get('id') == 2:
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
