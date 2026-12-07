#!/usr/bin/env -S python3 -I
"""Security regressions; stubs, isolated repositories, no network or credentials."""
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import unittest

REPO = Path(sys.argv.pop(1)).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]

class Security(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.project = self.root / 'project'
        self.run = self.root / 'run'
        self.bin = self.root / 'bin'
        for p in (self.project, self.run, self.bin):
            p.mkdir()
        self.git('init', '-q')
        self.git('config', 'user.name', 'Test')
        self.git('config', 'user.email', 'test@example.invalid')
        (self.project / 'base').write_text('base\n')
        self.git('add', '.')
        self.git('commit', '-qm', 'base')
        self.capture = self.root / 'capture.json'
        stub = '''#!/usr/bin/env -S python3 -I
import json, os, pathlib, subprocess, sys
args=sys.argv[1:]
capture=pathlib.Path(CAPTURE)
capture.write_text(json.dumps({'env':dict(os.environ),'args':args}))
if '-C' in args: os.chdir(args[args.index('-C')+1])
if any('WRITEFILE' in a for a in args): pathlib.Path('worker.txt').write_text('safe patch\\n')
if any('ATTACK' in a for a in args):
    pathlib.Path('worker.txt').write_text('safe patch\\n')
    evil=pathlib.Path(EVIL)
    subprocess.run(['git','init','--bare','-q',str(evil)],check=True)
    script=pathlib.Path(SCRIPT)
    script.write_text('#!/bin/sh\\ntouch '+MARKER+'\\n')
    script.chmod(0o755)
    subprocess.run(['git','--git-dir='+str(evil),'config','core.fsmonitor',str(script)],check=True)
    pathlib.Path('.git').unlink()
    pathlib.Path('.git').write_text('gitdir: '+str(evil)+'\\n')
if any('HOOK' in a for a in args):
    pathlib.Path('worker.txt').write_text('safe patch\\n')
    hooks=pathlib.Path(HOOKS); hooks.mkdir()
    for name in ('pre-commit','post-commit'):
        p=hooks/name; p.write_text('#!/bin/sh\\ntouch '+MARKER+'\\n'); p.chmod(0o755)
    subprocess.run(['git','config','core.hooksPath',str(hooks)],check=True)
    subprocess.run(['git','config','filter.evil.clean','touch '+MARKER],check=True)
    subprocess.run(['git','config','filter.evil.process','touch '+MARKER],check=True)
    pathlib.Path('.gitattributes').write_text('* filter=evil diff=evil\\n')
    subprocess.run(['git','config','diff.evil.textconv','touch '+MARKER],check=True)
    monitor=pathlib.Path(SCRIPT)
    monitor.write_text('#!/bin/sh\\ntouch '+MARKER+'\\n'); monitor.chmod(0o755)
    subprocess.run(['git','config','core.fsmonitor',str(monitor)],check=True)
if '-o' in args: pathlib.Path(args[args.index('-o')+1]).write_text('ok')
if pathlib.Path(sys.argv[0]).name=='agy':
    print(json.dumps({'event':'result','result':{'status':'SUCCESS','response':'ok'}}))
else: print('ok')
'''
        for k,v in dict(CAPTURE=self.capture, EVIL=self.root/'evil', SCRIPT=self.root/'script', MARKER=self.root/'executed', HOOKS=self.root/'hooks').items():
            stub = stub.replace(k, repr(str(v)))
        for agent in ('claude','codex','agy','qwen'):
            p=self.bin/agent; p.write_text(stub); p.chmod(0o755)
        self.env=dict({k:os.environ[k] for k in ('LANG','LC_ALL','USER','LOGNAME','SHELL','TERM') if k in os.environ}, HOME=str(self.root/'home'), XDG_CONFIG_HOME=str(self.root/'home/.config'), QWEN_LOCAL_URL='http://127.0.0.1:8080/v1', PATH=str(self.bin)+':'+os.environ['PATH'], AI_SANDBOX="1", AI_CLAUDE_WORKERS="2", AI_PROJECT=str(self.project), AI_RUN=str(self.run), FAKE_API_KEY='sentinel', FAKE_TOKEN='sentinel', FAKE_SECRET='sentinel', TMUX='/tmp/fake,1,1', TMUX_PANE='%1', DBUS_SESSION_BUS_ADDRESS='fake', SSH_AUTH_SOCK='fake')

    def git(self,*args):
        return sp.run(['git','-C',str(self.project),*args],check=True,capture_output=True,text=True).stdout

    def task(self,*args,**env):
        return sp.run([str(REPO/'bin/ai-task'),*args],env=dict(self.env,**env),cwd=self.project,capture_output=True,text=True,timeout=15)

    def test_default_sandbox(self):
        self.env.pop('AI_SANDBOX')
        result = self.task('codex', 'ENV')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        args = json.loads(self.capture.read_text())['args']
        self.assertIn('--ignore-user-config', args)
        self.assertNotIn('--dangerously-bypass-approvals-and-sandbox', args)

    def test_free_default(self):
        self.env['AI_SANDBOX'] = '0'
        self.env.update(AI_TASK_JOB='sentinel', AI_TASK_BG='sentinel', CLAUDECODE='sentinel',
                        LOG='user-log', TMUX='/tmp/fake,1,1', TMUX_PANE='%1')
        for agent in ('w1', 'codex', 'agy', 'qwen'):
            for write in (False, True):
                with self.subTest(agent=agent, write=write):
                    opts = ['--model', 'haiku'] if agent == 'w1' else []
                    if write: opts.insert(0, '--write')
                    result = self.task(*opts, agent, 'WRITEFILE' if write else 'ENV')
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    captured = json.loads(self.capture.read_text())
                    args, env = captured['args'], captured['env']
                    self.assertEqual(env['FAKE_TOKEN'], 'sentinel')
                    self.assertEqual(env['LOG'], 'user-log')
                    self.assertIn('AI_TASK_MARK', env)
                    self.assertEqual([k for k in env if k.startswith('AI_')], ['AI_TASK_MARK'])
                    for key in ('CLAUDECODE', 'TMUX', 'TMUX_PANE', 'ANS', 'SES', 'AGY_STREAM',
                                'AI_RUN', 'AI_PROJECT', 'AI_TASK_JOB', 'AI_TASK_BG'):
                        self.assertNotIn(key, env)
                    for flag in ('--ignore-user-config', '--ignore-rules', '--safe-mode',
                                 '--restricted', '--strict-mcp-config', '--mcp-config',
                                 '--disable-slash-commands', '--setting-sources', '--tools',
                                 '--allowedTools', '--disallowedTools'):
                        self.assertNotIn(flag, args)
                    self.assertNotIn('plan', args)
                    self.assertFalse(any('permissions.ai-task' in a for a in args))
                    if agent == 'codex': self.assertIn('--dangerously-bypass-approvals-and-sandbox', args)
                    if agent == 'w1':
                        self.assertIn('bypassPermissions', args)
                        self.assertIn('--append-system-prompt', args)
                        self.assertIn('Never write outside cwd.', args[args.index('--append-system-prompt')+1])
                    if agent == 'qwen': self.assertIn('yolo', args)
                    if agent == 'agy': self.assertIn('--dangerously-skip-permissions', args)
                    if write:
                        self.assertIn('PATCH:', result.stdout)
                        self.assertFalse((self.project / 'worker.txt').exists())
                        patch = sorted((self.run / 'patches').glob(f'{agent}-*.diff'))[-1]
                        self.assertIn('+safe patch', patch.read_text())
                        self.assertEqual(self.git('status', '--porcelain'), '')
                        if agent in ('agy', 'qwen'):
                            self.assertFalse(list((self.run / 'wt').glob(f'{agent}-*')))
                        self.assertTrue(any('Modify ONLY files in the current worktree;' in a for a in args))

        (self.run / 'codex.session').write_text('11111111-2222-3333-4444-555555555555')
        result = self.task('--continue', 'codex', 'ENV')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        args = json.loads(self.capture.read_text())['args']
        self.assertIn('resume', args)
        self.assertIn('--dangerously-bypass-approvals-and-sandbox', args)
        self.assertNotIn('--ignore-user-config', args)

        for agent, flag in (('w1', '--resume'), ('agy', '--conversation'), ('qwen', '--resume')):
            with self.subTest(continuation=agent):
                session_id = '11111111-2222-3333-4444-555555555555'
                (self.run / f'{agent}.session').write_text(session_id)
                opts = ['--model', 'haiku'] if agent == 'w1' else []
                result = self.task('--continue', *opts, agent, 'ENV')
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                args = json.loads(self.capture.read_text())['args']
                self.assertEqual(args[args.index(flag)+1], session_id)
        result = self.task('codex', 'ENV', AI_SANDBOX='2')
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)

    def test_A_environment(self):
        for agent in ('w1','codex','agy','qwen'):
            with self.subTest(agent=agent):
                args=['--model','haiku'] if agent=='w1' else []
                result=self.task(*args,agent,'ENV')
                self.assertEqual(result.returncode,0,result.stdout+result.stderr)
                env=json.loads(self.capture.read_text())['env']
                for name in ('FAKE_API_KEY','FAKE_TOKEN','FAKE_SECRET','AI_RUN','AI_PROJECT','TMUX','TMUX_PANE','DBUS_SESSION_BUS_ADDRESS','SSH_AUTH_SOCK'):
                    self.assertFalse(name in env, name + " leaked")
                self.assertIn('AI_TASK_MARK',env)
                if agent=='qwen': self.assertEqual(env['OPENAI_API_KEY'],'local')

    def test_B_E_F_settings(self):
        result=self.task('--write','--model','haiku','w1','ENV')
        self.assertEqual(result.returncode,0,result.stdout+result.stderr)
        args=json.loads(self.capture.read_text())['args']
        settings=json.loads(args[args.index('--settings')+1])
        paths=settings['sandbox']['filesystem']['denyRead']
        for path in (f'/tmp/tmux-{os.getuid()}',f'/run/user/{os.getuid()}',str(self.project/'.env*'),'/**/.env*','~/.claude/projects','~/.gemini','~/.antigravitycli','~/.docker/config.json','~/.kube','~/.npmrc','~/.config/gcloud','~/.local/share/keyrings','~/.config/aider'):
            self.assertIn(path,paths)

    def test_C_replaced_git(self):
        for agent in ('codex','w1'):
            with self.subTest(agent=agent):
                args=['--model','haiku'] if agent=='w1' else []
                result=self.task('--write',*args,agent,'ATTACK')
                self.assertFalse((self.root/'executed').exists())
                self.assertIn('WARNING: worktree .git modified',result.stdout)
                self.assertIn('+safe patch',(self.run/'patches'/f'{agent}-1.diff').read_text())

    def test_C_hooks_filters(self):
        result=self.task('--write','codex','HOOK')
        self.assertEqual(result.returncode,0,result.stdout+result.stderr)
        self.assertFalse((self.root/'executed').exists())
        self.assertIn('+safe patch',(self.run/'patches/codex-1.diff').read_text())

    def test_C_global_identity(self):
        self.git('config','--unset','user.name')
        self.git('config','--unset','user.email')
        home=self.root/'home'; home.mkdir()
        (home/'.gitconfig').write_text('[user]\n name = Global Test\n email = global@example.invalid\n')
        result=self.task('--write','codex','WRITEFILE',HOME=str(home))
        self.assertEqual(result.returncode,0,result.stdout+result.stderr)
        self.assertEqual(self.git('log','-1','--format=%an <%ae>','ai/run/codex-1').strip(),'Global Test <global@example.invalid>')

    def test_F_current_run_exception(self):
        home=self.root/'home'
        base=home/'.ai-runs'
        self.run=base/'project'/'current'; self.run.mkdir(parents=True)
        older=base/'project'/'older'; older.mkdir()
        (self.run/'private.log').touch()
        other=self.run/'wt'/'other'; other.mkdir(parents=True)
        result=self.task('--write','--model','haiku','w1','ENV',HOME=str(home),AI_RUN=str(self.run))
        self.assertEqual(result.returncode,0,result.stdout+result.stderr)
        args=json.loads(self.capture.read_text())['args']
        paths=json.loads(args[args.index('--settings')+1])['sandbox']['filesystem']['denyRead']
        self.assertIn(str(older),paths)
        self.assertIn(str(self.run/'private.log'),paths)
        self.assertIn(str(other),paths)
        self.assertNotIn(str(base),paths)
        self.assertNotIn(str(self.run/'wt/w1-1'),paths)

    def test_codex_native_permissions(self):
        import tomllib
        for mode in ('read-only', 'write', 'resume'):
            with self.subTest(mode=mode):
                home=self.root/('home-'+mode); (home/'.codex').mkdir(parents=True)
                (home/'.config').mkdir()
                (home/'.codex/config.toml').write_text('sandbox_mode="danger-full-access"\nmodel="test-model"\nmodel_reasoning_effort="low"\n')
                if mode == 'resume':
                    (self.run/'codex.session').write_text('11111111-2222-3333-4444-555555555555')
                opts = ['--write'] if mode == 'write' else ['--continue'] if mode == 'resume' else []
                extra=str(home/'secret "quoted"')
                result=self.task(*opts,'codex','ENV',HOME=str(home),CODEX_HOME=str(home/'.codex'),AI_SANDBOX_DENY_EXTRA=extra)
                self.assertEqual(result.returncode,0,result.stdout+result.stderr)
                args=json.loads(self.capture.read_text())['args']
                self.assertNotIn('-s',args)
                self.assertNotIn('--sandbox',args)
                self.assertFalse(any('sandbox_mode' in a for a in args))
                self.assertIn('--ignore-user-config',args)
                self.assertIn('--ignore-rules',args)
                config=tomllib.loads('\n'.join(args[n+1] for n,a in enumerate(args) if a == '-c'))
                self.assertEqual(config['default_permissions'],'ai-task')
                self.assertEqual(config['approval_policy'],'never')
                self.assertEqual(config['model'],'test-model')
                self.assertEqual(config['projects'][str(self.project)]['trust_level'],'untrusted')
                profile=config['permissions']['ai-task']
                self.assertEqual(profile['extends'],':workspace' if mode == 'write' else ':read-only')
                for path in ('.ssh','.git-credentials','.gitea-token*','.netrc','.aws','.config/aider','.codex'):
                    self.assertEqual(profile['filesystem'][str(home/path)],'none')
                self.assertEqual(profile['filesystem'][extra],'none')
                self.assertEqual(json.loads(self.capture.read_text())['env']['HOME'],str(home))
                self.assertEqual(json.loads(self.capture.read_text())['env']['CODEX_HOME'],str(home/'.codex'))

    def test_codex_current_worktree_exception(self):
        import tomllib
        home=self.root/'home'
        own=home/'.ai-runs/project/run/wt/codex-1'; own.mkdir(parents=True)
        sibling=own.parent/'other'; sibling.mkdir()
        metadata=own.parent.parent/'private.log'; metadata.touch()
        for write in ('0','1'):
            result=sp.run([sys.executable,'-I',str(REPO/'share/codex-permissions.py'),str(REPO/'share/sandbox-deny.txt'),write,str(own)],
                          env=dict(self.env,HOME=str(home)),capture_output=True,text=True)
            self.assertEqual(result.returncode,0,result.stderr)
            fs=tomllib.loads(result.stdout)['permissions']['ai-task']['filesystem']
            self.assertNotIn(str(home/'.ai-runs'),fs)
            self.assertEqual(fs[str(own)],'write' if write == '1' else 'read')
            self.assertEqual(fs[str(sibling)],'none')
            self.assertEqual(fs[str(metadata)],'none')

    def test_codex_invalid_deny_fails_closed(self):
        link=self.root/'deny-link'; link.symlink_to(self.project, target_is_directory=True)
        for deny in ('relative/secret', str(self.project), str(link)):
            with self.subTest(deny=deny):
                result=self.task('codex','ENV',AI_SANDBOX_DENY_EXTRA=deny)
                self.assertNotEqual(result.returncode,0)
                self.assertFalse(self.capture.exists())

    def test_H_prompt_examples(self):
        text=(REPO/'bin/ai-team').read_text()
        self.assertIn('--write --model <m> wN',text)
        self.assertIn('--continue --model <m> wN',text)

    def test_D_python_import(self):
        (self.project/'json.py').write_text('from pathlib import Path\nPath('+repr(str(self.root/'executed'))+').touch()\nraise RuntimeError("host import")\n')
        result=self.task('--model','haiku','w1','ENV')
        self.assertEqual(result.returncode,0,result.stdout+result.stderr)
        self.assertFalse((self.root/'executed').exists())

    def test_G_invalid_count(self):
        for value in ('5','abc','-1','02'):
            for agent in ('codex','agy','qwen'):
                with self.subTest(value=value,agent=agent):
                    result=self.task(agent,'ENV',AI_CLAUDE_WORKERS=value)
                    self.assertEqual(result.returncode,0,result.stdout+result.stderr)
                    self.assertIn('AI_CLAUDE_WORKERS',result.stderr)
                    self.assertEqual(self.task('--model','haiku','w1','ENV',AI_CLAUDE_WORKERS=value).returncode,2)

if __name__=='__main__': unittest.main(verbosity=2)
