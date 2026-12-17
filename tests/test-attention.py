"""Render regressions without a tmux server; run from test-team.sh."""
import os, pathlib, re, select, shlex, signal, subprocess, tempfile, time
import unicodedata
def cells(s):
    return sum(0 if unicodedata.combining(c) else 2 if unicodedata.east_asian_width(c) in ('W','F') else 1 for c in s)
repo = pathlib.Path(__file__).resolve().parents[1]
available_locales = {name.lower().replace('utf-8', 'utf8') for name in
    subprocess.run(['locale', '-a'], capture_output=True, text=True, check=True).stdout.splitlines()}
locales = ['C', 'C.UTF-8']
if 'en_us.utf8' in available_locales:
    locales.append('en_US.UTF-8')
# Exercise the shared filter explicitly under UTF-8, independent of suite locale.
for locale in locales:
    cleaned = subprocess.run([repo/'bin/ai-pane', '--clean'],
        input='\u0219漢\x1b[2Jx\x1b]52;c;QQ\x07y'.encode(),
        env=dict(os.environ, LC_ALL=locale), capture_output=True, check=True)
    assert cleaned.stdout == '\u0219漢xy'.encode() and not cleaned.stderr, cleaned
    sample = '\u0219 ▎ — 漢字'
    controls = bytes(c for c in range(32) if c != 10) + b'\x7f'
    cleaned = subprocess.run([repo/'bin/ai-pane', '--clean'],
        input=sample.encode()+controls+b'\n', env=dict(os.environ, LC_ALL=locale),
        capture_output=True, check=True)
    assert cleaned.stdout == sample.encode()+b'\n' and not cleaned.stderr, cleaned
with tempfile.TemporaryDirectory() as tmp:
    root = pathlib.Path(tmp); run = root / 'run'; run.mkdir(); mock = root / 'bin'; mock.mkdir()
    (mock / 'tmux').write_text('#!/bin/sh\ncase "$1" in show) echo "${TEST_FOCUS:-}";; display-message) echo "1 1 0 1";; esac\nexit 0\n'); (mock / 'tmux').chmod(0o755)
    env = dict(os.environ, PATH=f'{mock}:'+os.environ['PATH'], TERM='xterm', COLUMNS='140', LINES='12', AI_LAYOUT='classic', LC_ALL='C.UTF-8')
    env.pop('NO_COLOR', None)  # Palette assertions explicitly enable colour.
    def render(mode, rows=12, cols=140):
        p = subprocess.Popen([repo/'bin/ai-pane', mode, run], env=dict(env, LINES=str(rows), COLUMNS=str(cols)), stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
        out = b''; deadline = time.monotonic()+5
        try:
            while time.monotonic()<deadline:
                if b'\x1b[J' in out: break
                if select.select([p.stdout], [], [], .1)[0]:
                    chunk = os.read(p.stdout.fileno(), 65536)
                    if not chunk: break
                    out += chunk
        finally:
            os.killpg(p.pid, signal.SIGKILL)
            tail, err = p.communicate()
            out += tail
        assert b'\x1b[J' in out, (mode, out, err)
        assert not err, err
        render.raw = out
        # Replay cursor moves and erases in a bounded terminal; never flatten overwrites.
        screen = [[' '] * cols for _ in range(rows)]; y = x = 0
        for token in re.findall(r'\x1b\[[0-9;?]*[A-Za-z]|[^\x1b]', out.decode()):
            if token.startswith('\x1b'):
                code = token[-1]; args = token[2:-1]
                if code == 'H':
                    parts = [int(v or 1) for v in args.split(';')]
                    assert not args or 1 <= parts[0] <= rows, (rows, token, out)
                    y = min(rows-1, (parts[0] if args else 1)-1)
                    x = min(cols-1, (parts[1] if len(parts)>1 else 1)-1)
                elif code in ('J', 'K'):
                    if args == '2': screen = [[' '] * cols for _ in range(rows)]
                    else:
                        for col in range(min(x,cols),cols): screen[y][col]=' '
                        if code == 'J':
                            for row in range(y+1,rows): screen[row]=[' ']*cols
                continue
            if token == '\n': y=min(rows-1,y+1); x=0; continue
            if token == '\r': x=0; continue
            n=cells(token)
            if not n: continue
            if x+n>cols:
                y+=1; x=0
                if y>=rows: screen.pop(0); screen.append([' ']*cols); y=rows-1
            screen[y][x]=token
            if n==2: screen[y][x+1]=''
            x+=n
        return '\n'.join(''.join(row).rstrip() for row in screen)
    (run/'team.env').write_text('codex=review\nagy=review\n')
    for a, state in [('codex','idle'),('agy','done')]:
        (run/f'{a}.status').write_text(state); (run/f'{a}.cur').write_text('2\t1\t0\n')
        (run/f'{a}.log').write_text(''); (run/f'{a}.last.md').write_text('answer\n'*30)
    stamp = subprocess.check_output(['stat', '-c', '%.9Y', run/'agy.status'], text=True)
    (run/'agy.2.seen').write_text(stamp)
    (run/'verdicts.jsonl').write_text('{"agent":"agy","task":1,"verdict":"confirmed"}\n')
    for skin in ('emerald', 'catppuccin', 'cobalt', 'brass', 'poarta', 'vatra', 'v7'):
        env['AI_THEME'] = skin
        palette = subprocess.check_output(['bash', '-c',
            '. "$1/share/theme.sh"; printf "%s\\n" "$T_GROUND" "$T_HINT" "$T_OK"',
            'bash', str(repo)], env=env, text=True).splitlines()
        def ansi_color(value, background=False):
            return ('\x1b[' + ('48' if background else '38') + ';2;' +
                    ';'.join(str(int(value[i:i+2], 16)) for i in (1,3,5)) + 'm').encode()
        for mode in ('--roster', '--detail', '--plan'):
            render(mode)
            if palette[0]:
                assert ansi_color(palette[0], True) in render.raw, (skin, mode)
            else:
                assert b'\x1b[48;' not in render.raw, (skin, mode)
            if mode == '--roster':
                assert ansi_color(palette[1]) in render.raw and ansi_color(palette[2]) in render.raw, skin
    env.pop('AI_THEME')
    # Verify the exact theme boundaries in PLAN and NOW, plus their plain mode.
    import json
    palette = subprocess.check_output(['bash', '-c',
        '. "$1/share/theme.sh"; printf "%s\n" "$T_RUN" "$T_HINT" "$T_MUTED" "$T_INK"',
        'bash', str(repo)], env=env, text=True).splitlines()
    run_color, hint, muted, ink = [ansi_color(c) for c in palette]
    (run/'plan.md').write_text('- [x] Done\n- [~] Active\n- [ ] Next\n')
    render('--plan')
    bar = next(row for row in render.raw.splitlines() if '━'.encode() in row)
    assert run_color + '━'.encode() in bar and hint + '─'.encode() in bar, bar
    (run/'agy.phases').write_text(json.dumps(dict(task='2', time=100,
        phase='reading', action='cd "/project"cat README.md')) + '\n')
    render('--detail')
    assert re.search(re.escape(muted) + rb'\d{2}:\d{2}:\d{2}  ' +
                     re.escape(run_color + b'read' + ink + b'  README.md'), render.raw), render.raw
    env['NO_COLOR'] = '1'
    for mode in ('--plan', '--detail'):
        render(mode)
        assert not re.search(rb'\x1b\[[0-9;]*m', render.raw), (mode, render.raw)
    env.pop('NO_COLOR')
    (run/'plan.md').unlink()
    (run/'agy.phases').unlink()
    out = render('--roster')
    lines = [l for l in out.splitlines() if re.match('  [○✓].*(codex|agy)', l)]
    assert len(lines)==2, out
    assert 'idle' in lines[0] and 'answered' in lines[1], lines
    assert lines[0].index('review') == lines[1].index('review'), lines
    assert 'confirmed' not in lines[1] and 'unchecked' in lines[1], lines
    (run/'verdicts.jsonl').write_text('{"agent":"codex","task":2,"verdict":"partial"}\nBROKEN\n{"agent":"agy","task":2,"verdict":"confirmed"}\n')
    out=render('--roster'); lines=out.splitlines(); assert 'partial' not in lines[1] and 'confirmed' in lines[2], out
    # Exact task identity, JSON order/types, and truncated records.
    (run/'verdicts.jsonl').write_text('{"verdict":"rejected","task":20,"agent":"agy"}\n'
        '{"verdict":"partial","task":"2","agent":"agy"}\n'
        '{"agent":"agy","task":2,"verdict":"confirmed"')
    out=render('--roster')
    assert 'partial' in out and 'rejected' not in out and 'confirmed' not in out, out
    bar=subprocess.check_output([repo/'bin/ai-pane','--bar',run,'260','0'],env=env,text=True)
    assert '2 verdicts' in bar, bar
    # Terminal-cell alignment: accents and CJK consume different byte/cell widths.
    (run/'team.env').write_text('codex=\u0219tiin\u021b\u0103\nagy=漢字\n')
    out=render('--roster')
    lines=[l for l in out.splitlines() if re.match('  [○✓].*(codex|agy)', l)]
    assert cells(lines[0].split('\u0219tiin\u021b\u0103')[0]) == cells(lines[1].split('漢字')[0]), lines
    assert cells(lines[0].rsplit('—',1)[0]) == cells(lines[1].split('partial')[0]), lines
    out=render('--detail',8); assert out.splitlines()[6].strip() == '… +26 more lines', out
    assert out.count('prefix z zoom') == 1, out
    tiny=render('--detail',6,12)
    assert '✓0' not in tiny and '~0' not in tiny and '✗0' not in tiny, tiny
    narrow=render('--detail',6,30); assert all(cells(line)<=30 for line in narrow.splitlines()), narrow
    (run/'agy.last.md').write_text('short answer\n'); assert 'more lines' not in render('--detail',8)
    assert (run/'agy.2.seen').read_text() == stamp

    (run/'plan.md').write_text(''); empty=render('--plan'); assert 'no steps yet' in empty
    (run/'plan.md').write_text('text'); assert 'plan.md has no checklist lines' in render('--plan')
    (run/'plan.md').write_text('- [x] one\n- [x] two\n- [~] current\n- [ ] next step\n- [ ] five\n- [ ] six\n')
    out=render('--plan'); assert not any(t in out.split() for t in ('one','five','six')), out
    assert '✓ two' in out and '● current ← now' in out and '○ next step' in out, out
    (run/'claude.status').write_text('waiting'); out=render('--roster'); assert 'ACT NOW' in out and 'claude needs you' in out and 'reply in the left pane' in out
    out=render('--roster',6)
    assert 'codex' in out and 'agy' in out and 'ACT NOW' in out, out
    (run/'claude.status').write_text('permission'); assert 'claude approve' in render('--roster')
    (run/'claude.status').write_text('running'); out=render('--roster'); assert 'ACT NOW' not in out and out.splitlines()[0].startswith('    AGENT'), out
    # Numeric verdict identity, inactive stale tasks, queue and exact row attribution.
    (run/'claude.status').write_text('running')
    (run/'agy.cur').write_text('01\t1\t0\n')
    (run/'verdicts.jsonl').write_text('{"agent":"agy","task":10,"verdict":"confirmed"}\n'
        '{"verdict":"rejected","task":"1","agent":"agy"}\n'
        '{"agent":"codex","task":"-","verdict":"confirmed"}\n')
    out=render('--roster'); lines=out.splitlines()
    assert 'rejected' in lines[2] and 'confirmed' not in out, out
    (run/'jobs/codex.1').mkdir(parents=True)
    out=render('--roster'); assert 'queued' in out.splitlines()[1] and '+1' in out.splitlines()[1] and '#2' not in out.splitlines()[1], out
    (run/'claude.status').write_text('waiting')
    out=render('--roster',3,30)
    assert len(out.splitlines()) == 3 and out.splitlines()[0].startswith('ACT NOW') and 'codex' in out.splitlines()[2] and 'AGENT' not in out, out
    assert all(cells(line)<=30 for line in out.splitlines()), out
    (run/'claude.status').write_text('running')
    for count in (3,5,7):
        names=['codex','agy','qwen','w1','w2','w3','w4'][:count]
        (run/'team.env').write_text(''.join(a+'=review\n' for a in names))
        for a in names: (run/(a+'.status')).write_text('idle')
        # Empty queue fixture so every agent has exactly one idle row.
        if (run/'jobs/codex.1').exists(): (run/'jobs/codex.1').rmdir()
        out=render('--roster',count+1)
        assert [line.split()[1] for line in out.splitlines()[1:]] == names, out
        assert out.count('idle')==count, out
    env['TEST_FOCUS']='codex'
    (run/'codex.status').write_text('failed')
    (run/'agy.status').write_text('stalled')
    (run/'qwen.status').write_text('running')
    (run/'w1.status').write_text('running')
    out=render('--roster',4,100)
    assert out.splitlines()[1].startswith('▸ ✗ codex') and out.splitlines()[2].startswith('  ! agy'), out
    assert out.splitlines()[3].startswith('  +5 · qwen w1 w2 w3 w4'), out
    out=render('--roster',8,70)
    assert len(out.splitlines()) == 8 and out.splitlines()[1].startswith('▸ ✗ codex'), out
    assert all(cells(line)<=70 for line in out.splitlines()), out
    env.pop('TEST_FOCUS')
    (run/'team.env').write_text('agy=review\n')
    (run/'agy.status').write_text('done')
    # Controls from repository answers/logs must disappear before adding ANSI styles.
    hostile='hello\x1b[2J\x1b]52;c;PAYLOAD\x07world\rOVER\tTAB'
    (run/'agy.last.md').write_text(hostile+'\n')
    out=render('--detail',8)
    assert 'helloworldOVERTAB' in out and 'PAYLOAD' not in out, out
    (run/'agy.status').write_text('running'); (run/'agy.log').write_text(hostile+'\n')
    out=render('--detail',12)
    assert 'helloworldOVERTAB' in out and 'PAYLOAD' not in out, out
    (run/'plan.md').write_text('- [x] only\n')
    assert 'All 1 step done · last: only' in render('--plan')
    (run/'plan.md').write_text('- [x] first\n- [x] last\n')
    assert 'All 2 steps done · last: last' in render('--plan')
    # A model beginning with '-' remains byte-for-byte intact; focus marker visible.
    (run/'agy.tasks').write_text('1\tstart\t0\t-x\n')
    env['TEST_FOCUS']='agy'
    out=render('--roster'); assert out.splitlines()[1].startswith('▸ ● agy') and '-x' in out.splitlines()[1], out
    env.pop('TEST_FOCUS')
    # A missing status mtime between reads falls back to now, no arithmetic error.
    (mock/'stat').write_text('#!/bin/sh\ncase "$*" in *claude.status*) exit 1;; esac\nexec /usr/bin/stat "$@"\n')
    (mock/'stat').chmod(0o755)
    (run/'claude.status').write_text('waiting')
    assert 'claude needs you' in render('--roster')
    (mock/'stat').unlink()
    (run/'claude.status').write_text('running'); (run/'agy.status').write_text('idle')
    p=subprocess.Popen([repo/'bin/ai-pane','--roster',run],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True)
    time.sleep(2.2)
    os.killpg(p.pid,signal.SIGKILL); output,err=p.communicate()
    assert not err and output.count(b'\x1b[H')==1, (output,err)
    # Invalid bytes in each disk input must leave TEAM visible.
    for filename in ('agy.role', 'team.env', 'agy.tasks'):
        path=run/filename; old=path.read_bytes() if path.exists() else None
        if filename=='team.env': path.write_bytes(b'agy=rev\xff\x9biew\n')
        elif filename.endswith('.tasks'): path.write_bytes(b'1\tstart\t1\trev\xff\x9biew\n')
        else: path.write_bytes(b'rev\xff\x9biew\n')
        assert 'AGENT' in render('--roster'), filename
        if old is None: path.unlink()
        else: path.write_bytes(old)
    # Corrupt phase ledger and current task must keep roster alive, including codex.
    (run/'team.env').write_text('codex=review\nagy=review\n')
    (run/'codex.status').write_text('running')
    (run/'codex.cur').write_text('1\t1\tbad\n')
    (run/'codex.phases').write_bytes(b'\xff\xfe')
    assert 'codex' in render('--roster')
    (run/'codex.cur').write_bytes(b'\xff\xfe')
    assert 'codex' in render('--roster')
    (run/'team.env').write_text('agy=review\n')
    cur=run/'agy.cur'; old=cur.read_bytes() if cur.exists() else None
    cur.write_text('9'*5000+'\t1\t0\n'); (run/'agy.status').write_text('running')
    assert 'AGENT' in render('--roster')
    if old is None: cur.unlink()
    else: cur.write_bytes(old)
    (run/'agy.status').write_text('idle')
    # Generated brief view is tested as executed shell, with hostile repo content.
    source=(repo/'bin/ai-team').read_text()
    view=source.split("cat <<'VIEW'\n",1)[1].split('\nVIEW',1)[0]
    (root/'brief.md').write_text('header\nheader\n'+hostile+'\n')
    script=root/'brief-view.sh'; script.write_text('ink=; rule=;\ncleaner='+str(repo/'bin/ai-pane')+'\n'+view)
    p=subprocess.Popen(['bash',script],env=dict(env,COLUMNS='25',LINES='1'),stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True)
    try:
        assert select.select([p.stdout],[],[],3)[0]
        output=os.read(p.stdout.fileno(),65536)
    finally:
        os.killpg(p.pid,signal.SIGKILL); _,err=p.communicate()
    assert not err,err
    assert b'PAYLOAD' not in output and b'\x1b]52' not in output and b'\r' not in output and b'\t' not in output,output
    # Real terminal output: stale inherited dimensions cannot override tmux pane size.
    (mock/'tmux').write_text('#!/bin/sh\ncase "$*" in *pane_width*) echo 30;; *pane_height*) echo 3;; esac\n')
    master,slave=os.openpty()
    p=subprocess.Popen([repo/'bin/ai-pane','--roster',run],env=dict(env,TMUX_PANE='%1'),stdout=slave,stderr=subprocess.PIPE,start_new_session=True)
    os.close(slave); output=b''
    try:
        deadline=time.monotonic()+3
        while time.monotonic()<deadline and b'\x1b[J' not in output:
            if select.select([master],[],[],.1)[0]: output+=os.read(master,65536)
    finally:
        os.killpg(p.pid,signal.SIGKILL); _,err=p.communicate(); os.close(master)
    assert not err and b'\x1b[J' in output,(output,err)
    assert all(int(r)<=3 for r in re.findall(rb'\x1b\[(\d+);1H',output)),output
    # Transient empty tmux dimensions fall back before calling renderer.
    (mock/'tmux').write_text('#!/bin/sh\nexit 0\n')
    master,slave=os.openpty()
    p=subprocess.Popen([repo/'bin/ai-pane','--roster',run],env=dict(env,TMUX_PANE='%1'),stdout=slave,stderr=subprocess.PIPE,start_new_session=True)
    os.close(slave); output=b''
    try:
        deadline=time.monotonic()+3
        while time.monotonic()<deadline and b'\x1b[J' not in output:
            if select.select([master],[],[],.1)[0]: output+=os.read(master,65536)
    finally:
        os.killpg(p.pid,signal.SIGKILL); _,err=p.communicate(); os.close(master)
    assert not err and b'AGENT' in output,(output,err)
    # Exercise the generated layout hook without a server, including its exact geometry.
    source=(repo/'bin/ai-team').read_text()
    hook=source.split("cat <<'LAYOUT'\n",1)[1].split('\nLAYOUT',1)[0]
    (mock/'tmux').write_text('#!/bin/sh\ncase "$*" in *window_height*) echo "$TEST_HEIGHT";; *window_width*) echo 209;; *select-layout*) printf "%s" "$4" > "$TEST_LAYOUT";; esac\n')
    layout=root/'layout.sh'
    for n,h,expected in [(3,49,[4,36,4,1]),(7,49,[8,32,4,1]),(1,16,[2,6,3,1]),(2,16,[3,5,3,1]),(3,16,[3,5,3,1]),(7,15,[3,4,3,1])]:
        layout.write_text(f'preset=classic; bp=%4; pp=%3; lp=%1; dp=%2; main=%0; n={n}\n'+hook)
        subprocess.run(['bash',layout],env=dict(env,TEST_HEIGHT=str(h),TEST_LAYOUT=str(root/'geometry')),check=True)
        geometry=(root/'geometry').read_text()
        checksum,body=geometry.split(',',1); value=0
        for c in body: value=(((value>>1)|((value&1)<<15))+ord(c))&65535
        assert int(checksum,16)==value
        leaves=re.findall(r'(\d+)x(\d+),(\d+),(\d+),(\d+)(?=[,}\]])',body)
        right=leaves[1:]
        actual=[int(cell[1])-(i==0) for i,cell in enumerate(right)]
        assert actual==expected, (n,h,geometry,actual)
        assert sum(int(cell[1]) for cell in right)+3==h, geometry
print('attention: terminal buffer, control injection, verdicts, focus, redraw and 6 layout geometries passed')

# Direct renderer: invalid UTF-8/C1, huge numeric keys, malformed rows/times/sizes.
with tempfile.TemporaryDirectory() as tmp:
    root=pathlib.Path(tmp)
    huge='9'*5000
    (root/'verdicts.jsonl').write_text('{"agent":"codex","task":"'+huge+'","verdict":"confirmed"}\n')
    args=['python3','-I',str(repo/'share/team-render.py'),tmp,'','','100','codex','\x1b]52;c;PAYLOAD\x07needs you\u009b','0']+['']*6
    data=('broken\n'+'\t'.join(['extra']*11)+'\n'+'\t'.join(['codex','done',huge,'bad','','0','review','model','1','answer'])+'\n').encode()
    data+=b'codex\trunning\t1\tbad\tbad\t0\trev\xff\x9b\xc2\x9b\x1b[2Jiew\tmodel\t0\tanalyzing\n'
    result=subprocess.run(args,input=data,capture_output=True,check=True)
    assert not result.stderr and b'confirmed' in result.stdout and b'PAYLOAD' not in result.stdout, result
    assert b'\xef\xbf\xbd' in result.stdout and b'\xc2\x9b' not in result.stdout, result
    # Zero-width categories keep ROLE/MODEL alignment identical.
    args[4:6]=['140','10']
    def direct(role):
        row='\t'.join(['codex','idle','-','0','0','0',role,'MODEL','0','queued'])+'\n'
        return subprocess.run(args,input=row.encode(),capture_output=True,check=True).stdout.decode()
    assert direct('ab') == direct('a\u200b\ufe0f\u0e31b').translate(dict.fromkeys(map(ord, '\u200b\ufe0f\u0e31')))
    for locale in locales:
        result=subprocess.run([repo/'bin/ai-pane','--clean'],input=b'a\x9b\xc2\x9bb\n',env=dict(os.environ,AI_THEME='bogus',LC_ALL=locale),capture_output=True,check=True)
        assert result.stdout==b'ab\n' and not result.stderr,result
    # Layout waits during zoom, and all emitted pane heights stay positive.
    mock=root/'tmux'; geometry=root/'geometry'
    mock.write_text('#!/bin/sh\ncase "$*" in *window_zoomed_flag*) echo "$ZOOM";; *window_height*) echo "$HEIGHT";; *window_width*) echo 160;; *select-layout*) printf "%s" "$4" > "$GEOMETRY";; esac\n')
    mock.chmod(0o755)
    hook=(repo/'bin/ai-team').read_text().split("cat <<'LAYOUT'\n",1)[1].split('\nLAYOUT',1)[0]
    script=root/'layout.sh'; script.write_text('preset=classic; bp=%4; pp=%3; lp=%1; dp=%2; main=%0; n=7\n'+hook)
    (root/'claude.status').write_text('waiting')
    for n,h in ((n,h) for n in (1,2,7) for h in range(5,17)):
        script.write_text(f'preset=classic; bp=%4; pp=%3; lp=%1; dp=%2; main=%0; n={n}\n'+hook)
        geometry.unlink(missing_ok=True)
        e=dict(os.environ,PATH=str(root)+':'+os.environ['PATH'],ZOOM='0',HEIGHT=str(h),GEOMETRY=str(geometry))
        subprocess.run(['bash',script],env=e,capture_output=True)
        if geometry.exists():
            assert not (root/'layout.pending').exists()
            leaves=re.findall(r'(\d+)x(\d+),(\d+),(\d+),(\d+)(?=[,}\]])',geometry.read_text())[1:]
            heights=[int(c[1])-(i==0) for i,c in enumerate(leaves)]
            assert min(heights)>0,(h,heights)
            if h>=15: assert heights[0]>=4,(h,heights)
        geometry.unlink(missing_ok=True)
        result=subprocess.run(['bash',script],env=dict(e,ZOOM='1'),capture_output=True)
        assert result.returncode != 0 and not geometry.exists(),result
        assert (root/'layout.pending').exists()
    # BRIEF remains valid UTF-8 and within terminal cells even under C.
    view=(repo/'bin/ai-team').read_text().split("cat <<'VIEW'\n",1)[1].split('\nVIEW',1)[0]
    (root/'brief.md').write_text('header\nheader\n'+'漢字\u0219\u021b\u0103\u00ee\u00e2'*10)
    script=root/'brief-view.sh'; script.write_text('ink=; rule=;\ncleaner='+str(repo/'bin/ai-pane')+'\n'+view)
    for locale in locales:
        p=subprocess.Popen(['bash',script],env=dict(os.environ,TERM='xterm',COLUMNS='20',LC_ALL=locale),stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True)
        try:
            assert select.select([p.stdout],[],[],3)[0]
            output=os.read(p.stdout.fileno(),65536).decode()
            assert cells(re.sub(r'\x1b\[[0-9;]*[A-Za-z]','',output))<=20,output
        finally:
            os.killpg(p.pid,signal.SIGKILL); p.communicate()
print('attention: malformed input, huge keys, controls, zoom, short layouts and brief cells passed')

# A transient renderer failure produces readable fallback and retries identical state.
with tempfile.TemporaryDirectory() as tmp:
    import shutil
    root=pathlib.Path(tmp); (root/'bin').mkdir(); (root/'share').mkdir(); (root/'run').mkdir()
    shutil.copy2(repo/'bin/ai-pane',root/'bin/ai-pane')
    shutil.copy2(repo/'share/theme.sh',root/'share/theme.sh')
    shutil.copy2(repo/'share/config.sh',root/'share/config.sh')
    shutil.copy2(repo/'share/agents.tsv',root/'share/agents.tsv')
    shutil.copy2(repo/'share/phases.py',root/'share/phases.py')
    shutil.copytree(repo/'share/themes',root/'share/themes')
    (root/'share/team-render.py').write_text("import pathlib,sys\np=pathlib.Path(sys.argv[1])/'attempt'\nif not p.exists():\n p.touch(); sys.exit(1)\nprint('RENDER RECOVERED\\x1b[J',end='')\n")
    (root/'run/team.env').write_text('codex=review\n')
    (root/'run/codex.status').write_text('idle')
    (root/'bin/tmux').write_text('#!/bin/sh\nexit 0\n'); (root/'bin/tmux').chmod(0o755)
    p=subprocess.Popen([root/'bin/ai-pane','--roster',root/'run'],env=dict(os.environ,PATH=str(root/'bin')+':'+os.environ['PATH'],TERM='xterm',COLUMNS='80',LINES='10'),stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True)
    output=b''
    try:
        deadline=time.monotonic()+5
        while time.monotonic()<deadline and b'RENDER RECOVERED' not in output:
            if select.select([p.stdout],[],[],.1)[0]: output+=os.read(p.stdout.fileno(),65536)
        assert b'TEAM render failed; retrying' in output and b'RENDER RECOVERED' in output,output
    finally:
        os.killpg(p.pid,signal.SIGKILL); _,err=p.communicate()
    assert not err,err
print('attention: transient renderer failure retries identical frame')

# load_team must not launch Python as agent/frame count grows.
with tempfile.TemporaryDirectory() as tmp:
    root=pathlib.Path(tmp); mock=root/'bin'; mock.mkdir(); run=root/'run'; run.mkdir()
    import shutil
    real_python=shutil.which('python3')
    calls=root/'calls'
    (mock/'python3').write_text(f'#!/bin/sh\necho call >> "{calls}"\nexec "{real_python}" "$@"\n')
    (mock/'python3').chmod(0o755)
    source=(repo/'bin/ai-pane').read_text()
    loader=source[source.index('load_team() {'):source.index('# ai-team starts every log')]
    num=source[source.index('num() {'):].splitlines()[0]
    agents=f'BIN={shlex.quote(str(repo / "bin"))}\n. {shlex.quote(str(repo / "share/config.sh"))}\n'+source[source.index('# Valid agent names'):source.index('load_team() {')]
    cleaner=source[source.index('clean() {'):source.index('\nnum() {')]
    names=['codex','agy','qwen','w1','w2','w3','w4']
    for count in (1,7):
        (run/'team.env').write_text(''.join(a+'=review\n' for a in names[:count]))
        for a in names:
            (run/(a+'.status')).write_text('done')
            (run/(a+'.role')).write_bytes(b'rev\xff\x9biew')
            (run/(a+'.tasks')).write_text('1\tstart\t0\tmodel\n')
        script='set -uo pipefail\n'+cleaner+'\n'+num+'\n'+agents+loader+'\ndeclare -A ST ROLE MODEL TASK T0 T1 Q ACT OFF END UNSEEN\nrun=$1\nfor frame in 1 2 3; do load_team; done\n'
        result=subprocess.run(['bash','-c',script,'bash',run],env=dict(os.environ,PATH=str(mock)+':'+os.environ['PATH']),capture_output=True)
        assert result.returncode==0 and not result.stderr, result
        assert not calls.exists(), calls.read_text() if calls.exists() else ''
    # Force size() through tmux on a real PTY; empty dimensions must be harmless.
    import pty
    (mock/'tmux').write_text('#!/bin/sh\nexit 0\n'); (mock/'tmux').chmod(0o755)
    master,slave=pty.openpty()
    p=subprocess.Popen([repo/'bin/ai-pane','--plan',run],env=dict(os.environ,PATH=str(mock)+':'+os.environ['PATH'],TERM='xterm',TMUX_PANE='%1'),stdout=slave,stderr=subprocess.PIPE,start_new_session=True)
    os.close(slave)
    try:
        assert select.select([master],[],[],3)[0]
        os.read(master,65536)
    finally:
        os.killpg(p.pid,signal.SIGKILL); _,err=p.communicate(); os.close(master)
    assert not err,err
print('attention: no Python in load_team; empty tmux plan dimensions passed')


# Exercise away cursors and the popup single-key attention action.
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('session_state', ROOT / 'share/session-state.py')
state = importlib.util.module_from_spec(spec)
spec.loader.exec_module(state)


class AwayTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.run = Path(self.temp.name)
        (self.run / 'plan.md').write_text('- [ ] first\n')
        (self.run / 'claude.status').write_text('running')
        (self.run / 'codex.tasks').write_text('1\tstart\t12:00\n')
        self.before = state.snapshot(self.run)

    def test_silent_without_changes_even_after_long_absence(self):
        self.before['detached_at'] = 0
        self.assertEqual(state.summary(self.run, self.before), '')

    def test_all_completions_and_failures_since_cursor(self):
        with (self.run / 'codex.tasks').open('a') as handle:
            handle.write('1\tdone\t12:01\n2\tstart\t12:02\n2\tdone\t12:03\n3\ttimeout\t12:04\n')
        (self.run / 'plan.md').write_text('- [x] first\n')
        result = state.summary(self.run, self.before)
        self.assertIn('#1 answered', result)
        self.assertIn('#2 answered', result)
        self.assertIn('#3 failed (timeout)', result)
        self.assertIn('plan 0 → 1/1', result)
        self.assertIn('u next unseen', result)
        (self.run / 'codex.1.seen').touch()
        self.assertIn('#1 answered', state.summary(self.run, self.before))

    def test_plan_comments_and_missing_files(self):
        (self.run / 'plan.md').write_text('\n# Comment\n- [ ] first\n\n')
        self.assertEqual(state.summary(self.run, self.before), '')
        (self.run / 'plan.md').unlink()
        (self.run / 'claude.status').unlink()
        (self.run / 'new.tasks').write_text('1\tstart\t12:00\n1\tdone\t12:01\n')
        self.assertIn('◆ new #1 answered', state.summary(self.run, self.before))
        self.assertEqual(state.snapshot(self.run)['plan'], [0, 0])

    def test_failure_reasons_and_new_ledger(self):
        (self.run / 'new.tasks').write_text('1\tfailed\t12:01\n2\tfailed\t12:02\tqueue-timeout\n')
        result = state.summary(self.run, self.before)
        self.assertIn('✗ new #1 failed\n', result)
        self.assertNotIn('failed (failed)', result)
        self.assertIn('✗ new #2 failed (queue-timeout)', result)

    def test_detached_sessions_precede_blocking_popup_and_fallback(self):
        other = self.run / 'zzz'
        other.mkdir()
        calls = []
        def tm(*args):
            calls.append(args)
            if args[0] == 'list-sessions':
                return f'$0\t1\t{self.run}\n$1\t0\t{other}'
            if args[0] == 'show': return '1'
            if args[0] == 'list-clients': return '/dev/pts/1'
            if args[0] == 'display':
                return dimensions if 'window_width' in args[-1] else '@1'
            if args[0] == 'display-popup':
                self.assertTrue((other / 'detach.json').exists())
                self.assertTrue((self.run / 'away-popup').exists())
            return ''
        for dimensions, failed in (('100 30', False), ('35 12', False), ('80 9', False), ('100 30', True)):
            with self.subTest(dimensions=dimensions, failed=failed):
                calls.clear()
                (self.run / 'detach.json').write_text(json.dumps(self.before))
                (self.run / 'new.tasks').write_text('1\tdone\t12:01\n')
                (self.run / 'claude.status').write_text('failed' if failed else 'running')
                (self.run / 'away-summary.txt').unlink(missing_ok=True)
                with patch.object(state, 'tmux', side_effect=tm): state.event()
                self.assertFalse((self.run / 'detach.json').exists())
                self.assertFalse((self.run / 'away-popup').exists())
                self.assertEqual(any(c[0] == 'display-popup' for c in calls), not failed and dimensions == '100 30')
                self.assertEqual(any(c[0] == 'display-message' for c in calls), not failed and dimensions != '100 30')
                self.assertEqual((self.run / 'away-summary.txt').exists(), not failed)

    def test_popup_colors_spacing_and_plain_summary(self):
        message = '◆ codex #1 answered\n✗ agy #2 failed\n'
        path = self.run / 'away-summary.txt'
        path.write_text(message)
        real_read = os.read
        for plain in (False, True):
            with patch.dict(os.environ, {'AI_THEME': 'cobalt', 'NO_COLOR': '1' if plain else ''}), \
                 patch.object(state.termios, 'tcgetattr', return_value=[]), \
                 patch.object(state.termios, 'tcsetattr'), patch.object(state.tty, 'setraw'), \
                 patch.object(state.os, 'read', side_effect=lambda fd, n: b'x' if fd == sys.stdin.fileno() else real_read(fd, n)), \
                 patch('builtins.print') as output:
                state.popup(self.run, '@1')
                rendered = output.call_args.args[0]
                self.assertEqual(re.sub(r'\x1b\[[0-9;]*m', '', rendered), message.replace('\n', '\r\n'))
                if plain:
                    self.assertNotIn('\x1b', rendered)
                else:
                    colors = subprocess.check_output(['bash', '-c',
                        '. "$1/share/theme.sh"; ansi "$T_OK"; printf "\\n"; ansi "$T_BAD"',
                        'bash', str(ROOT)], text=True).splitlines()
                    self.assertIn(colors[0] + '◆ codex', rendered)
                    self.assertIn(colors[1] + '✗ agy', rendered)
                self.assertEqual(path.read_text(), message)

    def test_bare_u_jumps_and_other_key_dismisses(self):
        (self.run / 'away-summary.txt').write_text('Summary')
        for key in (b'u', b'x'):
            with patch.object(state.termios, 'tcgetattr', return_value=[]), \
                 patch.object(state.termios, 'tcsetattr'), patch.object(state.tty, 'setraw'), \
                 patch.object(state.os, 'read', return_value=key), \
                 patch.object(state.subprocess, 'run') as command:
                state.popup(self.run, '@1')
                self.assertEqual(command.call_count, int(key == b'u'))
                if key == b'u':
                    self.assertEqual(command.call_args.args[0][1:], ['--attention', str(self.run), '@1'])


class TmuxAwayTests(unittest.TestCase):
    def test_switch_away_and_popup_on_return(self):
        import pty
        import select
        import uuid
        socket = 'away-test-' + uuid.uuid4().hex
        with tempfile.TemporaryDirectory() as directory:
            run = Path(directory)
            (run / 'plan.md').write_text('- [ ] First\n')
            (run / 'claude.status').write_text('running')
            (run / 'team.env').write_text('codex=review\n')
            def tm(*args):
                return subprocess.check_output(['tmux', '-L', socket, *args], text=True).strip()
            def wait_for(predicate):
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    if predicate(): return
                    time.sleep(.05)
                self.fail('Timed out waiting for tmux away state')
            master, slave = pty.openpty()
            client = None
            try:
                tm('new-session', '-d', '-s', 'aaa', '-x', '100', '-y', '30')
                tm('new-session', '-d', '-s', 'zzz')
                tm('set', '-t', 'aaa', '@team_run', str(run))
                command = shlex.join(['python3', '-I', str(ROOT / 'share/session-state.py'), 'event'])
                hook = 'run-shell -b ' + shlex.quote(command)
                for event in ('client-attached', 'client-detached', 'client-session-changed'):
                    tm('set-hook', '-t', 'aaa', event, hook)
                tm('set-hook', '-g', 'client-session-changed[7949]', hook)
                client = subprocess.Popen(['tmux', '-L', socket, 'attach', '-t', 'aaa'],
                    stdin=slave, stdout=slave, stderr=slave, env=dict(os.environ, TERM='xterm-256color'))
                wait_for(lambda: tm('show', '-qv', '-t', 'aaa', '@team_watched') == '1')
                self.assertFalse((run / 'detach.json').exists())
                extra_master, extra_slave = pty.openpty()
                extra = subprocess.Popen(['tmux', '-L', socket, 'attach', '-t', 'aaa'],
                    stdin=extra_slave, stdout=extra_slave, stderr=extra_slave,
                    env=dict(os.environ, TERM='xterm-256color'))
                try:
                    wait_for(lambda: tm('display', '-p', '-t', 'aaa', '#{session_attached}') == '2')
                    tm('detach-client', '-t', os.ttyname(extra_slave))
                    extra.wait(timeout=5)
                    wait_for(lambda: tm('display', '-p', '-t', 'aaa', '#{session_attached}') == '1')
                    self.assertFalse((run / 'detach.json').exists())
                finally:
                    if extra.poll() is None: extra.terminate(); extra.wait(timeout=5)
                    os.close(extra_master)
                    os.close(extra_slave)
                tm('switch-client', '-t', 'zzz')
                wait_for(lambda: (run / 'detach.json').exists())
                tm('switch-client', '-t', 'aaa')
                wait_for(lambda: not (run / 'detach.json').exists())
                self.assertFalse((run / 'away-summary.txt').exists())
                tm('detach-client', '-t', os.ttyname(slave))
                client.wait(timeout=5)
                wait_for(lambda: (run / 'detach.json').exists())
                (run / 'codex.tasks').write_text('1\tdone\t23:59\n2\tdone\t00:01\n3\ttimeout\t00:02\n')
                (run / 'codex.status').write_text('failed')
                (run / 'codex.cur').write_text('3\t0\t0\n')
                tm('split-window', '-t', 'aaa', shlex.join([str(ROOT/'bin/ai-pane'), '--detail', str(run)]))
                client = subprocess.Popen(['tmux', '-L', socket, 'attach', '-t', 'aaa'],
                    stdin=slave, stdout=slave, stderr=slave, env=dict(os.environ, TERM='xterm-256color'))
                wait_for(lambda: (run / 'away-summary.txt').exists())
                text = (run / 'away-summary.txt').read_text()
                self.assertIn('#1 answered', text)
                self.assertIn('#2 answered', text)
                self.assertIn('#3 failed (timeout)', text)
                output = b''
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline and b'while you were away' not in output:
                    if select.select([master], [], [], .1)[0]: output += os.read(master, 65536)
                self.assertIn(b'while you were away', output)
                self.assertFalse((run / 'codex.3.seen').exists())
                os.write(master, b'u')
                wait_for(lambda: tm('show', '-wqv', '-t', 'aaa', '@team_pin') == 'codex')
                wait_for(lambda: (run / 'codex.3.seen').exists())
                # A popup on the first team must not defer the second team's snapshot.
                other = run / 'zzz'
                other.mkdir()
                tm('set', '-t', 'zzz', '@team_run', str(other))
                tm('switch-client', '-t', 'zzz')
                wait_for(lambda: tm('show', '-qv', '-t', 'zzz', '@team_watched') == '1')
                wait_for(lambda: (run / 'detach.json').exists())
                with (run / 'codex.tasks').open('a') as handle: handle.write('4\tdone\t00:03\n')
                tm('switch-client', '-t', 'aaa')
                wait_for(lambda: (run / 'away-popup').exists())
                self.assertTrue((other / 'detach.json').exists())
                self.assertFalse((run / 'detach.json').exists())
                # The marker precedes display-popup; wait for its rendered contents before typing.
                output = b''
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline and b'#4 answered' not in output:
                    if select.select([master], [], [], .1)[0]: output += os.read(master, 65536)
                self.assertIn(b'#4 answered', output)
                os.write(master, b'x')
                wait_for(lambda: not (run / 'away-popup').exists())
            finally:
                subprocess.run(['tmux', '-L', socket, 'kill-server'], capture_output=True)
                os.close(master)
                os.close(slave)
                if client is not None:
                    if client.poll() is None: client.kill()
                    client.wait(timeout=5)


if __name__ == '__main__':
    unittest.main()
