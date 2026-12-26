"""Makes a small world of throwaway repos with bare repos as their remotes. Usage: world.py <folder>"""
import os, shutil, subprocess, sys, time
W = os.path.abspath(sys.argv[1])
assert '/gitgem-scenarios/' in W, 'what is there gets deleted'
shutil.rmtree(W, ignore_errors=True)
HOME, P, R = W + '/home', W + '/home/Projects', W + '/remotes'
for d in (HOME, P, R, W + '/bin', W + '/support'):
    os.makedirs(d)
open(HOME + '/template.txt', 'w').write('\n# a template\n')
open(HOME + '/.gitignore_global', 'w').write('.DS_Store\n')
open(HOME + '/.gitconfig', 'w').write(f'''[user]
	name = Test Person
	email = test@example.com
[init]
	defaultBranch = main
[commit]
	template = {HOME}/template.txt
[core]
	excludesfile = {HOME}/.gitignore_global
	sshCommand = {W}/bin/fake-ssh
[push]
	default = simple
[ssh]
	variant = simple
''')
shutil.copy(os.path.dirname(os.path.abspath(__file__)) + '/gh.py', W + '/bin/gh')
os.chmod(W + '/bin/gh', 0o755)
# It is called with: git@github.com "git-upload-pack 'me/shop-api.git'"
open(W + '/bin/fake-ssh', 'w').write(f"""#!/bin/sh
service=${{2%% *}}; name=${{2##*/}}
exec /usr/bin/git "${{service#git-}}" "{R}/${{name%\\'}}"
""")
os.chmod(W + '/bin/fake-ssh', 0o755)
shutil.copy(os.path.dirname(os.path.abspath(__file__)) + '/claude.py', W + '/bin/claude')
os.chmod(W + '/bin/claude', 0o755)
open(HOME + '/.zprofile', 'w').write(f'export PATH={W}/bin:/usr/bin:/bin:/usr/sbin:/sbin\n')
ENV = {'HOME': HOME, 'PATH': '/usr/bin:/bin', 'GIT_CONFIG_NOSYSTEM': '1', 'LANG': 'en_US.UTF-8'}
clock = [int(time.time()) - 20 * 86400]
CLAUDE = '\n\nCo-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>'


def git(d, *a, ok=True, **kw):
    e = dict(ENV, **kw.pop('env', {}))
    p = subprocess.run(['git', *a], cwd=d, env=e, capture_output=True, text=True)
    assert not ok or p.returncode == 0, (d, a, p.stdout, p.stderr)
    return p.stdout.strip()


def write(d, f, t):
    os.makedirs(os.path.dirname(f'{d}/{f}'), exist_ok=True)
    open(f'{d}/{f}', 'w').write(t)


def commit(d, title, agent=True, age=None, files=None):
    for f, t in (files or {}).items():
        write(d, f, t)
    clock[0] += 3600
    when = str(int(time.time() - age) if age is not None else min(clock[0], int(time.time()) - 60))
    git(d, 'add', '-A')
    git(
        d, 'commit', '--allow-empty', '-m', title + (CLAUDE if agent else ''),
        env={'GIT_AUTHOR_DATE': when + ' +0000', 'GIT_COMMITTER_DATE': when + ' +0000'}
    )
    return git(d, 'rev-parse', 'HEAD')


def code(name, n=12, extra=''):
    return 'using System;\n\nnamespace App;\n\npublic sealed class ' + name + '\n{\n' + ''.join(
        f'    public int Value{i} {{ get; set; }} = {i};\n' for i in range(n)
    ) + extra + '}\n'


def make(path, remote=True):
    d = f'{P}/{path}'
    os.makedirs(d)
    git(d, 'init', '-b', 'main')
    commit(
        d, 'First commit', agent=False,
        files={
            'README.md': f'# {path}\n', 'src/App.cs': code('App', 20), 'src/Data/Store.cs': code('Store', 30),
            'tests/AppTests.cs': code('AppTests', 5)
        }
    )
    if remote:
        r = f"{R}/{path.replace('/', '-')}.git"
        git(R, 'init', '--bare', '-b', 'main', r)
        git(d, 'remote', 'add', 'origin', f"git@github.com:me/{path.replace('/', '-')}.git")
        git(d, 'push', '-u', 'origin', 'main')
        git(d, 'remote', 'set-head', 'origin', 'main')
    return d


def stage(d, name, back):
    git(d, 'push', 'origin', f'main~{back}:refs/heads/{name}')


def dirty(d):
    write(
        d, 'src/App.cs',
        code('App', 20, '    public string Name => "app";\n').replace('Value3 { get; set; } = 3', 'Value3 { get; set; } = 33')
    )
    write(d, 'src/New File.cs', code('NewFile', 4))
    os.remove(d + '/tests/AppTests.cs')
    write(d, 'docs/größe.md', '# Größe\n\nEin Text.\n')
# main → dev → production, with changes and a worktree
b = make('studio/backend')
for i in range(9):
    commit(
        b,
        [
            'Add quotes', 'Cache price books', 'Queue upscales', 'Retry failed uploads', 'Add end frames',
            'Log the provider', 'Refund cancelled jobs', 'Limit uploads', 'Return the quote expiry'
        ][i],
        files={f'src/Feature{i}.cs': code(f'Feature{i}', 6 + i)}
    )
git(b, 'push')
stage(b, 'dev', 2)
stage(b, 'production', 7)
git(b, 'fetch')
dirty(b)
git(b, 'worktree', 'add', '-b', 'feat/v3-price', P + '/studio/backend-v3-price')
commit(P + '/studio/backend-v3-price', 'Ask for v3 prices', files={'src/Price.cs': code('Price', 9)})
write(P + '/studio/backend-v3-price', 'src/Price.cs', code('Price', 12))
f = make('studio/frontend')
for i in range(5):
    commit(
        f, f'Studio change {i + 1}',
        files={f'app/page{i}.tsx': f'export default function Page{i}() {{\n  return <main>{i}</main>\n}}\n'}
    )
git(f, 'push')
stage(f, 'dev', 1)
stage(f, 'production', 4)
git(f, 'fetch')
git(f, 'remote', 'set-head', 'origin', 'dev')
# production has commits of its own
h = make('studio/hotfix')
for i in range(4):
    commit(h, f'Work {i + 1}', files={f'src/Work{i}.cs': code(f'Work{i}')})
git(h, 'push')
stage(h, 'production', 3)
git(h, 'fetch')
git(h, 'switch', '-c', 'production', 'origin/production')
commit(h, 'Hotfix the webhook order', files={'src/Hot.cs': code('Hot')})
commit(h, 'Hotfix the retry count', files={'src/Hot.cs': code('Hot', 14)})
git(h, 'push')
git(h, 'switch', 'main')
git(h, 'branch', '-D', 'production')
# unpushed commits, and the remote moved on
s = make('shop/storefront')
other = W + '/other'
git(W, 'clone', 'git@github.com:me/shop-storefront.git', other)
commit(other, 'Change from another Mac', agent=False, files={'src/Other.cs': code('Other')})
git(other, 'push')
shutil.rmtree(other)
commit(s, 'Fix the cart total', files={'src/Cart.cs': code('Cart')}, age=5000)
commit(s, 'Speed up the cart', files={'src/Cart.cs': code('Cart', 15)}, age=4000)
write(s, 'src/Cart.cs', code('Cart', 16))
write(s, 'src/Badge.cs', code('Badge', 3))
# branches of every kind
a = make('shop/api')
base = git(a, 'rev-parse', 'HEAD')
for i in range(6):
    commit(a, f'Api change {i + 1}', files={'src/App.cs': code('App', 20 + i), f'src/Api{i}.cs': code(f'Api{i}')})
git(a, 'push')


def branch(name, start='main', push=True, **files):
    git(a, 'switch', '-c', name, start)
    for t, fs in files.items():
        commit(a, t.replace('_', ' '), files=fs)
    if push:
        git(a, 'push', '-u', 'origin', name)
    git(a, 'switch', 'main')
branch(
    'feat/clean', Add_a_health_check={'src/Health.cs': code('Health')},
    Cover_the_health_check={'tests/HealthTests.cs': code('HealthTests')}
)
branch(
    'fix/conflict', base,
    Rename_the_values={
        'src/App.cs': code('App', 20).replace(
            'Value19 { get; set; } = 19', 'Value19 { get; set; } = 1900'
        ).replace('sealed class App', 'sealed partial class App')
    },
    Touch_another_file={'src/Free.cs': code('Free')}
)
for i in range(4):
    branch(f'feat/merged-{i}', Merged_work={f'src/Merged{i}.cs': code(f'Merged{i}')})
    git(a, 'merge', '--no-ff', '-m', f"Merge branch 'feat/merged-{i}'", f'feat/merged-{i}')
branch('feat/squashed', Squash_one={'src/Squash.cs': code('Squash')}, Squash_two={'src/Squash.cs': code('Squash', 14)})
git(a, 'merge', '--squash', 'feat/squashed')
commit(a, 'Add squash (#7)')
git(a, 'push')
git(a, 'push', 'origin', '--delete', 'feat/merged-2', 'feat/merged-3')
git(a, 'fetch', '--prune')
git(a, 'worktree', 'add', '-b', 'feat/in-worktree', a + '/.claude/worktrees/busy-fox')
commit(a + '/.claude/worktrees/busy-fox', 'Work in a worktree', files={'src/Fox.cs': code('Fox')})
git(a, 'worktree', 'add', '-b', 'claude/idle-owl', a + '/.claude/worktrees/idle-owl', 'main~3')
write(a, '.git/info/exclude', '.claude/\n')
import json
at = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() - 7200))
json.dump(
    {
        'shop-api': [
            dict(
                number=7, title='Add squash', head='feat/squashed', base='main', state='MERGED', at=at,
                tip=git(a, 'rev-parse', 'feat/squashed')
            ),
            dict(number=12, title='Add a health check', head='feat/clean', base='main', state='OPEN', at=at),
            dict(number=13, title='Rename the values', head='fix/conflict', base='main', state='OPEN', at=at)
        ]
    },
    open(W + '/gh.json', 'w')
)
# no remote; no commits; only a secret; rejected by the server; a merge that stopped; no branch
n = make('notes', remote=False)
write(n, 'todo.md', '- one\n- two\n')
os.makedirs(P + '/fresh')
git(P + '/fresh', 'init', '-b', 'main')
write(P + '/fresh', 'index.html', '<h1>Hi</h1>\n')
write(P + '/fresh', 'style.css', 'h1 { color: red }\n')
k = make('keys')
write(k, '.env.local', 'TOKEN=not-a-real-token\n')
j = make('guarded')
open(R + '/guarded.git/hooks/pre-receive', 'w').write("""#!/bin/sh
while read old new ref; do
    [ "$ref" = refs/heads/main ] || continue
    echo 'error: GH013: Repository rule violations found for refs/heads/main.' >&2
    echo '- Changes must be made through a pull request.' >&2
    exit 1
done
""")
os.chmod(R + '/guarded.git/hooks/pre-receive', 0o755)
write(j, 'src/App.cs', code('App', 21))
m = make('midmerge')
git(m, 'switch', '-c', 'side')
commit(m, 'Side', files={'src/App.cs': code('App', 20).replace('Value5 { get; set; } = 5', 'Value5 { get; set; } = 55')})
git(m, 'switch', 'main')
commit(m, 'Main', files={'src/App.cs': code('App', 20).replace('Value5 { get; set; } = 5', 'Value5 { get; set; } = 56')})
git(m, 'merge', 'side', ok=False)
z = make('detached')
commit(z, 'Second', files={'src/Two.cs': code('Two')})
git(z, 'push')
git(z, 'checkout', 'HEAD~1')
# a repo that contains others, and copies that must not be found
c = make('suite', remote=False)
for x in ('suite/one', 'suite/two'):
    commit(make(x), 'Inside', files={'a.txt': 'a\n'})
    git(P + '/' + x, 'push')
write(P + '/suite/two', 'a.txt', 'changed\n')
shutil.copytree(P + '/notes', P + '/.stversions/notes')
os.makedirs(P + '/studio/frontend/node_modules/pkg')
shutil.copytree(P + '/notes/.git', P + '/studio/frontend/node_modules/pkg/.git')
print('made', W)
