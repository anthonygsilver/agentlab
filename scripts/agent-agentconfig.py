#!/usr/bin/env python3
"""agentlab-agentconfig - edit OpenCode's prompts, standing instructions, tools and skills for the AgentLab app.
Installed on the agent VM as /usr/local/sbin/agentlab-agentconfig (root 755). Run as root (ops: sudo -n ...).

  get                 JSON: current settings + the built-in reference (prompts, tools, skills)
  set                 read settings JSON on stdin, validate, write files, rebuild /etc/opencode/opencode.json,
                      check that OpenCode still loads it (restores the backup if not)
  models              read {"default": key, "models": [...]} on stdin -> providers.llama.models + model (from the
                      host's llama-models.ps1); checked with `opencode models`, restored if it fails
  agent-set           read {"id": ..., description, model, system, denyTools, onlySkills, steps, color} (or
                      {"id": ..., "delete": true}) on stdin -> a custom primary agent (kept across `set`)
  capture             run OpenCode once against a local listener (nothing reaches the model or the network) and
                      print exactly what it would send: system prompt, tool names, advertised skills
  reference-refresh   re-capture the built-in reference (only while no prompts/tool/skill rules are set)

Only documented OpenCode V2 config fields are written (docs: agents, instructions, skills, permissions):
  agents.<id>.system        replaces the base prompt for that agent (empty = built-in)
  agents.<id>.permissions   tool / skill rules (ask|deny), appended after built-in rules (last match wins)
  instructions              ["/etc/opencode/agentlab-instructions.md"]  (loaded for every agent, live)
  skills                    ["/etc/opencode/skills"]                    (custom skills: <id>/SKILL.md)
Settings live in /etc/opencode/agentlab-ui.json (the source of truth for the generated sections).
"""
import datetime, glob, http.server, json, os, pwd, re, shutil, subprocess, sys, tempfile, threading

ETC = '/etc/opencode'
CONFIG = ETC + '/opencode.json'
STATE = ETC + '/agentlab-ui.json'
INSTR = ETC + '/agentlab-instructions.md'
SKILLDIR = ETC + '/skills'
BACKUPS = ETC + '/backups'
REFERENCE = '/usr/local/share/agentlab/opencode-reference.json'
AGENT_USER = 'agent'

PROMPT_AGENTS = ['build', 'plan', 'general', 'explore', 'title', 'summary']
TOOL_AGENTS = ['build', 'plan', 'general', 'explore']
EFFECTS = ('ask', 'deny')
SKILL_ID = re.compile(r'^[a-z0-9]+(-[a-z0-9]+)*$')
TOOL_ID = re.compile(r'^[a-z][a-z0-9_]{0,63}$')
MAX_TEXT = 200000


def die(msg, code=1):
    print(msg, file=sys.stderr)
    sys.exit(code)


def read(path, default=''):
    try:
        with open(path, encoding='utf-8') as f:
            return f.read()
    except FileNotFoundError:
        return default


def write(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    os.chmod(tmp, mode)
    os.chown(tmp, 0, 0)
    os.replace(tmp, path)


def load_state():
    s = json.loads(read(STATE, '{}') or '{}')
    s.setdefault('instructions', '')
    s.setdefault('prompts', {})
    s.setdefault('tools', {})
    s.setdefault('skills', {})
    s.setdefault('customAgents', {})
    s['customSkills'] = read_custom_skills()
    return s


def read_custom_skills():
    out = {}
    for f in sorted(glob.glob(SKILLDIR + '/*/SKILL.md')):
        sid = os.path.basename(os.path.dirname(f))
        text = read(f)
        m = re.match(r'^---\n(.*?)\n---\n?(.*)$', text, re.S)
        meta, body = (m.group(1), m.group(2)) if m else ('', text)
        name = desc = ''
        for line in meta.split('\n'):
            k, _, v = line.partition(':')
            v = v.strip()
            try:
                v = json.loads(v) if v.startswith('"') else v
            except Exception:
                pass
            if k.strip() == 'name':
                name = v
            elif k.strip() == 'description':
                desc = v
        out[sid] = {'name': name, 'description': desc, 'body': body}
    return out


# ------------------------------------------------------------------ capture (local listener, no model, no network)
def as_agent(args, env, cwd, timeout):
    pw = pwd.getpwnam(AGENT_USER)
    def demote():
        os.setgid(pw.pw_gid)
        os.initgroups(AGENT_USER, pw.pw_gid)
        os.setuid(pw.pw_uid)
    return subprocess.run(args, env=env, cwd=cwd, preexec_fn=demote, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=timeout)


def capture():
    """Run `opencode run --standalone` in a throwaway HOME with a provider that points at a local listener.
    Same provider settings as the real one (only the baseURL differs), so OpenCode builds the same request."""
    got = []

    class H(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            got.append(self.rfile.read(int(self.headers.get('Content-Length', 0))))
            self.send_response(400)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            self.wfile.write(b'{"error":{"message":"agentlab capture only"}}')

        def do_GET(self):
            self.send_response(404)
            self.end_headers()

        def log_message(self, *a):
            pass

    srv = http.server.HTTPServer(('127.0.0.1', 0), H)
    port = srv.server_address[1]
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    pw = pwd.getpwnam(AGENT_USER)
    home = tempfile.mkdtemp(prefix='agentlab-capture-')
    try:
        sysconf = json.loads(read(CONFIG))
        # The system config outranks the throwaway user config. If it defined a "capture" provider, ours would be
        # ignored and the request would go to that provider's real URL - refuse instead.
        if 'capture' in sysconf.get('providers', {}):
            die('refusing to capture: /etc/opencode/opencode.json defines a provider named "capture"')
        llama = sysconf['providers']['llama']
        prov = json.loads(json.dumps(llama))
        prov['name'] = 'capture'
        prov.setdefault('settings', {})['baseURL'] = 'http://127.0.0.1:%d/v1' % port
        model_key = sorted(llama['models'])[0]
        os.makedirs(home + '/.config/opencode')
        os.makedirs(home + '/ws')
        with open(home + '/.config/opencode/opencode.json', 'w') as f:
            # its own provider ID: /etc/opencode has the highest precedence, so redefining "llama" would not stick
            json.dump({'$schema': 'https://opencode.ai/config.json', 'providers': {'capture': prov}}, f)
        for root, dirs, files in os.walk(home):
            for p in [root] + [os.path.join(root, x) for x in files]:
                os.chown(p, pw.pw_uid, pw.pw_gid)
        env = {'HOME': home, 'PATH': '/usr/local/bin:/usr/bin:/bin', 'LLAMA_API_KEY': 'capture-dummy',
               'LANG': 'C.UTF-8'}
        # LLAMA_API_KEY is a dummy on purpose: even if a request ever went to the real server it would be refused.
        r = as_agent(['opencode', 'run', '--standalone', '-m', 'capture/' + model_key, 'Say hi.'], env, home + '/ws', 240)
        agents_out = as_agent(['opencode', 'debug', 'agents', '--standalone'], env, home + '/ws', 120)
    finally:
        srv.shutdown()
        shutil.rmtree(home, ignore_errors=True)
    main = None
    for body in got:
        try:
            d = json.loads(body)
        except Exception:
            continue
        if d.get('tools'):
            main = d
            break
    if main is None:
        die('capture failed: OpenCode sent no main request (rc=%s): %s' % (r.returncode, (r.stderr or r.stdout)[-500:]))
    system = main['messages'][0]['content']
    if not isinstance(system, str):
        system = '\n'.join(p.get('text', '') for p in system if isinstance(p, dict))
    skills = [{'id': m[0], 'name': m[1], 'description': m[2]} for m in re.findall(
        r'<skill>\s*<id>(.*?)</id>\s*<name>(.*?)</name>\s*<description>(.*?)</description>\s*</skill>', system, re.S)]
    tools = [{'name': t.get('function', {}).get('name', ''), 'description': t.get('function', {}).get('description', '')}
             for t in main['tools']]
    agents = []
    try:
        agents = json.loads(agents_out.stdout)
    except Exception:
        pass
    return {'system': system, 'tools': tools, 'skills': skills,
            'agentPrompts': {a['id']: a.get('system', '') for a in agents if isinstance(a, dict) and a.get('id')}}


def base_prompt_from(system):
    for marker in ('\n# Your Model', '\n# Code Mode', '\nSkills provide specialized'):
        i = system.find(marker)
        if i > 0:
            return system[:i].rstrip() + '\n'
    return system


def reference(refresh=False):
    if not refresh and os.path.exists(REFERENCE):
        return json.loads(read(REFERENCE))
    s = load_state()
    if s['prompts'] or s['tools'] or s['skills']:
        die('reference capture needs the built-in settings: clear custom prompts and tool/skill rules first')
    c = capture()
    ref = {'captured': datetime.datetime.now(datetime.timezone.utc).isoformat(timespec='seconds'),
           'opencodeVersion': subprocess.run(['opencode', '--version'], capture_output=True, text=True).stdout.strip(),
           'basePrompt': base_prompt_from(c['system']),
           'agentPrompts': {k: v for k, v in c['agentPrompts'].items() if k in PROMPT_AGENTS and v},
           'tools': c['tools'], 'builtinSkills': c['skills']}
    for a in ('build', 'plan', 'general'):
        ref['agentPrompts'].setdefault(a, ref['basePrompt'])
    write(REFERENCE, json.dumps(ref, indent=1))
    return ref


# ------------------------------------------------------------------ set
def validate(new, ref):
    if not isinstance(new, dict):
        die('settings must be a JSON object')
    tools_known = {t['name'] for t in ref['tools']} | {'browser', 'patch'}
    instr = new.get('instructions', '')
    if not isinstance(instr, str) or len(instr) > MAX_TEXT:
        die('instructions: text too long or not text')
    prompts = new.get('prompts', {})
    for k, v in prompts.items():
        if k not in PROMPT_AGENTS:
            die('unknown agent: %s' % k)
        if not isinstance(v, str) or len(v) > MAX_TEXT:
            die('prompt for %s: text too long or not text' % k)
    for k, v in new.get('tools', {}).items():
        if not TOOL_ID.match(k) or k not in tools_known:
            die('unknown tool: %s' % k)
        if v not in EFFECTS:
            die('tool %s: setting must be ask or deny' % k)
    for k, v in new.get('skills', {}).items():
        if not SKILL_ID.match(k):
            die('invalid skill id: %s' % k)
        if v not in EFFECTS:
            die('skill %s: setting must be ask or deny' % k)
    for k, v in new.get('customSkills', {}).items():
        if not SKILL_ID.match(k) or len(k) > 64:
            die('invalid skill id: %s (use lowercase letters, digits and single hyphens)' % k)
        for f in ('name', 'description', 'body'):
            if not isinstance(v.get(f, ''), str) or len(v.get(f, '')) > MAX_TEXT:
                die('skill %s: %s too long or not text' % (k, f))
        if not v.get('description', '').strip():
            die('skill %s needs a description (OpenCode only advertises skills that have one)' % k)


def build_config(cfg, state):
    if state['instructions'].strip():
        cfg['instructions'] = [INSTR]
    else:
        cfg.pop('instructions', None)
    if state['customSkills']:
        cfg['skills'] = [SKILLDIR]
    else:
        cfg.pop('skills', None)
    agents = {}
    for a, text in state['prompts'].items():
        if text.strip():
            agents.setdefault(a, {})['system'] = text
    rules = [{'action': t, 'resource': '*', 'effect': e} for t, e in sorted(state['tools'].items())]
    rules += [{'action': 'skill', 'resource': s, 'effect': e} for s, e in sorted(state['skills'].items())]
    if rules:
        for a in TOOL_AGENTS:
            agents.setdefault(a, {})['permissions'] = rules
    # custom primary agents (e.g. one tuned for a small model): global tool/skill rules first, then the agent's own
    # (last match wins). Only documented agent fields: mode, description, model, system, steps, color, permissions.
    for aid, ca in sorted(state.get('customAgents', {}).items()):
        own = [{'action': t, 'resource': '*', 'effect': 'deny'} for t in ca.get('denyTools', [])]
        if ca.get('onlySkills') is not None:
            own.append({'action': 'skill', 'resource': '*', 'effect': 'deny'})
            own += [{'action': 'skill', 'resource': s, 'effect': 'allow'} for s in ca['onlySkills']]
        entry = {'mode': 'primary', 'description': ca['description'], 'model': ca['model']}
        if ca.get('system', '').strip():
            entry['system'] = ca['system']
        if ca.get('steps'):
            entry['steps'] = ca['steps']
        if ca.get('color'):
            entry['color'] = ca['color']
        if ca.get('requestBody'):
            entry['request'] = {'body': ca['requestBody']}
        if rules or own:
            entry['permissions'] = rules + own
        agents[aid] = entry
    if agents:
        cfg['agents'] = agents
    else:
        cfg.pop('agents', None)
    return cfg


AGENT_ID = re.compile(r'^[a-z][a-z0-9-]{1,31}$')
COLOR = re.compile(r'^#[0-9a-fA-F]{6}$')


def validate_agent(aid, ca, ref, cfg):
    if not AGENT_ID.match(aid) or aid in PROMPT_AGENTS or aid in ('compaction',):
        die('invalid or reserved agent id: %s' % aid)
    if not isinstance(ca, dict):
        die('agent %s: settings must be an object' % aid)
    desc = ca.get('description', '')
    if not isinstance(desc, str) or not desc.strip() or len(desc) > 500:
        die('agent %s: needs a short description' % aid)
    model = ca.get('model', '')
    if not (isinstance(model, str) and model.startswith('llama/') and
            model[6:] in cfg.get('providers', {}).get('llama', {}).get('models', {})):
        die('agent %s: model must be llama/<a model key that is in the model list>' % aid)
    if not isinstance(ca.get('system', ''), str) or len(ca.get('system', '')) > MAX_TEXT:
        die('agent %s: system prompt too long or not text' % aid)
    tools_known = {t['name'] for t in ref['tools']}
    for t in ca.get('denyTools', []):
        if t not in tools_known:
            die('agent %s: unknown tool %s' % (aid, t))
    only = ca.get('onlySkills')
    if only is not None and (not isinstance(only, list) or any(not SKILL_ID.match(s) for s in only)):
        die('agent %s: onlySkills must be a list of skill ids' % aid)
    steps = ca.get('steps')
    if steps is not None and not (isinstance(steps, int) and 1 <= steps <= 500):
        die('agent %s: steps must be 1..500' % aid)
    if ca.get('color') and not COLOR.match(ca['color']):
        die('agent %s: color must look like #1e90ff' % aid)
    # extra fields for llama-server's request body (agents.<id>.request.body); sampling numbers + thinking on/off only
    body = ca.get('requestBody', {})
    if not isinstance(body, dict):
        die('agent %s: requestBody must be an object' % aid)
    for k, v in body.items():
        if k in ('temperature', 'top_p', 'top_k', 'min_p', 'presence_penalty', 'repeat_penalty'):
            if not isinstance(v, (int, float)) or isinstance(v, bool):
                die('agent %s: requestBody.%s must be a number' % (aid, k))
        elif k == 'chat_template_kwargs':
            if not (isinstance(v, dict) and set(v) <= {'enable_thinking'} and all(isinstance(x, bool) for x in v.values())):
                die('agent %s: chat_template_kwargs may only hold enable_thinking: true/false' % aid)
        else:
            die('agent %s: requestBody.%s is not allowed' % (aid, k))


def cmd_agent_set():
    """stdin: {"id": "frost", ...agent settings...} or {"id": "frost", "delete": true}. Saved in the AgentLab state,
    so Setup-tab saves keep it; checked with `opencode debug agents`, everything restored if OpenCode rejects it."""
    new = json.loads(sys.stdin.read())
    aid = new.get('id', '')
    ref = reference()
    cfg = json.loads(read(CONFIG))
    state = load_state()
    if new.get('delete'):
        if aid not in state['customAgents']:
            die('no custom agent %s' % aid)
        state['customAgents'].pop(aid)
    else:
        ca = {k: new[k] for k in ('description', 'model', 'system', 'denyTools', 'onlySkills', 'steps', 'color', 'requestBody') if k in new}
        validate_agent(aid, ca, ref, cfg)
        state['customAgents'][aid] = ca
    os.makedirs(BACKUPS, exist_ok=True)
    bdir = os.path.join(BACKUPS, datetime.datetime.now().strftime('%Y%m%d-%H%M%S') + '-agent')
    os.makedirs(bdir)
    for f in (CONFIG, STATE):
        if os.path.exists(f):
            shutil.copy2(f, bdir)
    try:
        write(CONFIG, json.dumps(build_config(cfg, state), indent=2) + '\n')
        write(STATE, json.dumps({k: state[k] for k in ('instructions', 'prompts', 'tools', 'skills', 'customAgents')}, indent=1) + '\n')
        pw = pwd.getpwnam(AGENT_USER)
        env = {'HOME': pw.pw_dir, 'PATH': '/usr/local/bin:/usr/bin:/bin', 'LANG': 'C.UTF-8'}
        r = as_agent(['opencode', 'debug', 'agents', '--standalone'], env, pw.pw_dir, 120)
        if r.returncode != 0:
            raise RuntimeError(r.stderr[-400:])
        if not new.get('delete') and aid not in r.stdout:
            raise RuntimeError('agent %s not listed by opencode debug agents' % aid)
    except Exception as e:
        for f in (CONFIG, STATE):
            b = os.path.join(bdir, os.path.basename(f))
            if os.path.exists(b):
                shutil.copy2(b, f)
        die('OpenCode rejected the agent, previous config restored: %s' % e)
    print('%s agent %s (backup %s)' % ('deleted' if new.get('delete') else 'saved', aid, bdir))


def cmd_set():
    ref = reference()
    new = json.loads(sys.stdin.read())
    validate(new, ref)
    state = {'instructions': new.get('instructions', ''),
             'prompts': {k: v for k, v in new.get('prompts', {}).items() if v.strip()},
             'tools': dict(new.get('tools', {})), 'skills': dict(new.get('skills', {}))}
    custom = new.get('customSkills', {})
    state['customAgents'] = load_state()['customAgents']     # managed by agent-set; keep them on Setup-tab saves

    os.makedirs(BACKUPS, exist_ok=True)
    stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
    bdir = os.path.join(BACKUPS, stamp)
    os.makedirs(bdir)
    for f in (CONFIG, STATE, INSTR):
        if os.path.exists(f):
            shutil.copy2(f, bdir)
    if os.path.isdir(SKILLDIR):
        shutil.copytree(SKILLDIR, os.path.join(bdir, 'skills'))

    def restore():
        for f in (CONFIG, STATE, INSTR):
            b = os.path.join(bdir, os.path.basename(f))
            if os.path.exists(b):
                shutil.copy2(b, f)
            elif os.path.exists(f):
                os.remove(f)
        if os.path.isdir(SKILLDIR):
            shutil.rmtree(SKILLDIR)
        if os.path.isdir(os.path.join(bdir, 'skills')):
            shutil.copytree(os.path.join(bdir, 'skills'), SKILLDIR)

    try:
        # instructions file
        if state['instructions'].strip():
            write(INSTR, state['instructions'].rstrip() + '\n')
        elif os.path.exists(INSTR):
            os.remove(INSTR)
        # custom skills: write wanted ones, remove ones no longer listed (backup above keeps them)
        os.makedirs(SKILLDIR, exist_ok=True)
        os.chmod(SKILLDIR, 0o755)
        for sid in os.listdir(SKILLDIR):
            if sid not in custom and os.path.isdir(os.path.join(SKILLDIR, sid)):
                shutil.rmtree(os.path.join(SKILLDIR, sid))
        for sid, sk in custom.items():
            fm = '---\nname: %s\ndescription: %s\n---\n' % (json.dumps(sk.get('name') or sid), json.dumps(sk['description']))
            d = os.path.join(SKILLDIR, sid)
            os.makedirs(d, exist_ok=True)
            os.chmod(d, 0o755)
            write(os.path.join(d, 'SKILL.md'), fm + sk.get('body', '').rstrip() + '\n')
        state['customSkills'] = custom
        cfg = build_config(json.loads(read(CONFIG)), state)
        write(CONFIG, json.dumps(cfg, indent=2) + '\n')
        write(STATE, json.dumps({k: state[k] for k in ('instructions', 'prompts', 'tools', 'skills', 'customAgents')}, indent=1) + '\n')
        # does OpenCode still load it?
        pw = pwd.getpwnam(AGENT_USER)
        env = {'HOME': pw.pw_dir, 'PATH': '/usr/local/bin:/usr/bin:/bin', 'LANG': 'C.UTF-8'}
        r = as_agent(['opencode', 'debug', 'agents', '--standalone'], env, pw.pw_dir, 120)
        json.loads(r.stdout)
        if r.returncode != 0:
            raise RuntimeError(r.stderr[-400:])
    except SystemExit:
        restore()
        raise
    except Exception as e:
        restore()
        die('OpenCode rejected the new settings, previous settings restored: %s' % e)
    print('saved (backup: %s)' % bdir)


MODEL_KEY = re.compile(r'^[a-z0-9][a-z0-9._-]{0,63}$')
# the name llama-server (router mode) serves the model under: the preset section name = the key
MODEL_ID = MODEL_KEY
MODEL_NAME = re.compile(r'^[A-Za-z0-9 ._:()+/-]{1,80}$')


def cmd_models():
    """stdin: {"default": key, "models": [{key, modelID, name, context, output}]} -> providers.llama.models + model.
    Same documented fields the provider was set up with (providers.<id>.models.<key>.{modelID,name,limit,capabilities})."""
    new = json.loads(sys.stdin.read())
    models = new.get('models')
    if not isinstance(models, list) or not models:
        die('models: need a non-empty list')
    out = {}
    for m in models:
        k, mid, name = m.get('key', ''), m.get('modelID', ''), m.get('name', '')
        ctx, outp = m.get('context'), m.get('output')
        if not MODEL_KEY.match(k) or k in out:
            die('bad or duplicate model key: %r' % k)
        if not MODEL_ID.match(mid):
            die('bad model id: %r' % mid)
        if not MODEL_NAME.match(name):
            die('bad model name: %r' % name)
        if not (isinstance(ctx, int) and isinstance(outp, int) and 2048 <= ctx <= 1048576 and 256 <= outp <= ctx):
            die('bad context/output for %s' % k)
        out[k] = {'modelID': mid, 'name': name, 'limit': {'context': ctx, 'output': outp}, 'capabilities': {'tools': True}}
    if new.get('default') not in out:
        die('default model must be one of the listed keys')

    os.makedirs(BACKUPS, exist_ok=True)
    bdir = os.path.join(BACKUPS, datetime.datetime.now().strftime('%Y%m%d-%H%M%S') + '-models')
    os.makedirs(bdir)
    shutil.copy2(CONFIG, bdir)
    try:
        cfg = json.loads(read(CONFIG))
        cfg['providers']['llama']['models'] = out
        cfg['model'] = 'llama/' + new['default']
        write(CONFIG, json.dumps(cfg, indent=2) + '\n')
        pw = pwd.getpwnam(AGENT_USER)
        env = {'HOME': pw.pw_dir, 'PATH': '/usr/local/bin:/usr/bin:/bin', 'LANG': 'C.UTF-8'}
        r = as_agent(['opencode', 'models', '--standalone'], env, pw.pw_dir, 120)
        missing = [k for k in out if 'llama/' + k not in r.stdout]
        if r.returncode != 0 or missing:
            raise RuntimeError('opencode models: rc=%s missing=%s %s' % (r.returncode, missing, r.stderr[-300:]))
    except Exception as e:
        shutil.copy2(os.path.join(bdir, os.path.basename(CONFIG)), CONFIG)
        die('OpenCode rejected the model list, previous config restored: %s' % e)
    print('models: %s (default %s; backup %s)' % (', '.join(out), new['default'], bdir))


def cmd_get():
    ref = reference()
    json.dump({'state': load_state(), 'reference': ref, 'promptAgents': PROMPT_AGENTS,
               'toolAgents': TOOL_AGENTS}, sys.stdout)


if __name__ == '__main__':
    if os.geteuid() != 0:
        die('run as root (sudo -n agentlab-agentconfig ...)')
    a = sys.argv[1:]
    if a == ['get']:
        cmd_get()
    elif a == ['set']:
        cmd_set()
    elif a == ['models']:
        cmd_models()
    elif a == ['agent-set']:
        cmd_agent_set()
    elif a == ['capture']:
        json.dump(capture(), sys.stdout)
    elif a == ['reference-refresh']:
        reference(refresh=True)
        print('reference refreshed: ' + REFERENCE)
    else:
        die(__doc__, 2)
