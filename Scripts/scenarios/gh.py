#!/usr/bin/python3 -I
"""Stands in for GitHub's gh. Works on the bare repos in ../remotes and keeps its pull requests in ../gh.json."""
import json, os, re, subprocess, sys, time, datetime, fcntl
W = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STATE = W + '/gh.json'
A = sys.argv[1:]
lock = open(W + '/gh.lock', 'w')
fcntl.flock(lock, fcntl.LOCK_EX)
S = json.load(open(STATE)) if os.path.exists(STATE) else {}
open(W + '/gh.log', 'a').write(json.dumps(A) + '\n')


def save():
    json.dump(S, open(STATE, 'w'), indent=1)


def git(repo, *a, ok=True, inp=None, env={}):
    p = subprocess.run(
        ['git', *a], cwd=f'{W}/remotes/{repo}.git', capture_output=True, text=True, input=inp,
        env=dict(os.environ, GIT_CONFIG_NOSYSTEM='1', **env)
    )
    if ok and p.returncode:
        fail(p.stderr)
    return p.stdout.strip() if p.returncode == 0 else None


def fail(text):
    print(text, file=sys.stderr)
    sys.exit(1)


def opt(name):
    return A[A.index(name) + 1] if name in A else None
now = lambda: datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def tip(repo, ref):
    return git(repo, 'rev-parse', '--verify', '--quiet', ref, ok=False)


def tree(repo, base, head):
    p = subprocess.run(['git', 'merge-tree', '--write-tree', base, head], cwd=f'{W}/remotes/{repo}.git', capture_output=True, text=True)
    return p.stdout.split('\n')[0] if p.returncode == 0 else None


def pull(repo, p):
    head = tip(repo, 'refs/heads/' + p['head']) or p.get('tip')
    clean = p['state'] != 'OPEN' or tree(repo, p['base'], head) is not None
    return dict(
        number=p['number'], title=p['title'], url=f"https://github.com/me/{repo}/pull/{p['number']}",
        headRefName=p['head'], baseRefName=p['base'], state=p['state'], isDraft=p.get('draft', False),
        mergeable='MERGEABLE' if clean else 'CONFLICTING', mergeStateStatus='CLEAN' if clean else 'DIRTY',
        updatedAt=p['at'], closedAt=None if p['state'] == 'OPEN' else p['at'],
        headRefOid=p.get('tip') if p['state'] == 'MERGED' else head, isCrossRepository=False, headRepositoryOwner=dict(login='me'),
        reviewDecision=None,
        commits=dict(nodes=[dict(commit=dict(statusCheckRollup=dict(state=p.get('check', 'SUCCESS'))))])
    )
if A[:1] == ['api'] and 'user' in A:
    sys.exit(0)
if A[:2] == ['api', 'graphql']:
    q = json.load(sys.stdin)
    name = q['variables']['name']
    text = q['query']
    if not os.path.isdir(f'{W}/remotes/{name}.git'):
        print(json.dumps(dict(data=dict(repository=None), errors=[dict(type='NOT_FOUND', message='no such repo')])))
        sys.exit(1)
    pulls = S.get(name, [])
    out = {}
    if 'open: pullRequests' in text:
        open_ = [p for p in pulls if p['state'] == 'OPEN' and ('$head' not in text or p['head'] == q['variables'].get('head'))]
        out['open'] = dict(nodes=[pull(name, p) for p in open_])
    if 'viewerDefaultMergeMethod' in text:
        rules = S.get('rules', {}).get(name, ['merge', 'squash', 'rebase'])
        out.update(
            viewerDefaultMergeMethod=rules[0].upper(), mergeCommitAllowed='merge' in rules, squashMergeAllowed='squash' in rules,
            rebaseMergeAllowed='rebase' in rules
        )
    if 'ended: pullRequests' in text:
        out['ended'] = dict(nodes=[pull(name, p) for p in pulls if p['state'] != 'OPEN'])
    for alias, n in re.findall('(p\\d+): pullRequest\\(number: (\\d+)\\)', text):
        out[alias] = next((pull(name, p) for p in pulls if p['number'] == int(n)), None)
    for alias, sha in re.findall('(c\\w+): object\\(oid: \\"(\\w+)\\"\\)', text):
        out[alias] = dict(statusCheckRollup=dict(state='SUCCESS'))
    print(json.dumps(dict(data=dict(repository=out))))
    sys.exit(0)
if A[:1] == ['api'] and opt('--method') == 'POST':
    name = re.search('repos/me/([^/]+)/pulls', ' '.join(A)).group(1)
    o = json.load(sys.stdin)
    pulls = S.setdefault(name, [])
    if not tip(name, 'refs/heads/' + o['head']):
        print(json.dumps(dict(message='Validation Failed', errors=[dict(resource='PullRequest', field='head', code='invalid')])))
        sys.exit(1)
    p = dict(
        number=max([x['number'] for x in pulls] or [0]) + 1, title=o['title'], head=o['head'], base=o['base'],
        state='OPEN', at=now(), body=o.get('body', '')
    )
    pulls.append(p)
    save()
    print(
        json.dumps(
            dict(
                number=p['number'], title=p['title'],
                html_url=f"https://github.com/me/{name}/pull/{p['number']}", draft=False, head=dict(ref=p['head']),
                base=dict(ref=p['base']), updated_at=p['at']
            )
        )
    )
    sys.exit(0)
if A[:2] == ['pr', 'merge']:
    name = opt('--repo').split('/')[-1]
    p = next((x for x in S.get(name, []) if x['number'] == int(A[2])), None)
    if not p:
        fail('no pull requests found')
    way = next(m for m in ('merge', 'squash', 'rebase') if '--' + m in A)
    if way not in S.get('rules', {}).get(name, [way]):
        ways = dict(merge='Merge commits', squash='Squash merges', rebase='Rebase merges')[way]
        fail(f'GraphQL: {ways} are not allowed on this repository. (mergePullRequest)')
    head = tip(name, 'refs/heads/' + p['head'])
    base = tip(name, 'refs/heads/' + p['base'])
    if head != opt('--match-head-commit'):
        fail('GraphQL: Head branch was modified. Review and try the merge again. (mergePullRequest)')
    t = tree(name, base, head)
    if not t:
        fail('X Pull request is not mergeable: the merge commit cannot be cleanly created.')
    who = dict(
        GIT_AUTHOR_NAME='Test Person', GIT_AUTHOR_EMAIL='test@example.com', GIT_COMMITTER_NAME='GitHub',
        GIT_COMMITTER_EMAIL='noreply@github.com'
    )
    if '--merge' in A:
        parents, message = ['-p', base, '-p', head], f"Merge pull request #{p['number']} from me/{p['head']}\n\n{p['title']}"
    else:
        parents, message = ['-p', base], f"{p['title']} (#{p['number']})"
    new = git(name, 'commit-tree', t, *parents, '-m', message, env=who)
    git(name, 'update-ref', 'refs/heads/' + p['base'], new, base)
    p.update(state='MERGED', at=now(), tip=head)
    save()
    sys.exit(0)
if A[:2] == ['repo', 'create']:
    name = A[2]
    bare = f'{W}/remotes/{name}.git'
    src = opt('--source')
    if os.path.isdir(bare):
        fail('GraphQL: Name already exists on this account (createRepository)')
    subprocess.run(['git', 'init', '-q', '--bare', '-b', 'main', bare], check=True)
    subprocess.run(['git', 'remote', 'add', 'origin', f'git@github.com:me/{name}.git'], cwd=src, check=True)
    if '--push' in A:
        subprocess.run(['git', 'push', '-q', '-u', 'origin', 'HEAD'], cwd=src, check=True, stdout=2)
    print(f'https://github.com/me/{name}')
    sys.exit(0)
fail("fake gh doesn't know: " + ' '.join(A))
