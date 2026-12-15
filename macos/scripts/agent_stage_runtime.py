"""Explicitly owned preview jobs. Call mutations under Stage's registry lock."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import socket
import subprocess
import time
from urllib.parse import urlsplit


def validate(specification, target, protected_ports):
    lifecycle = specification.get('lifecycle')
    recipe = specification.get('runtime')
    if lifecycle is not None:
        if not isinstance(lifecycle, dict):
            raise ValueError('lifecycle must be an object')
        if not isinstance(lifecycle.get('purpose'), str) or not lifecycle['purpose'].strip():
            raise ValueError('lifecycle needs a purpose')
        if lifecycle.get('retire_after') not in ('dev', 'production', 'superseded', 'manual'):
            raise ValueError('retire_after must be dev, production, superseded or manual')
        if type(lifecycle.get('retain', False)) is not bool:
            raise ValueError('retain must be true or false')
        if 'feature' in lifecycle and not isinstance(lifecycle['feature'], str):
            raise ValueError('feature must be text')
        lifecycle = {k:v for k,v in lifecycle.items() if k in ('purpose','feature','retire_after','retain')}
        lifecycle.setdefault('retain', False)
    if recipe is not None:
        if lifecycle is None:
            raise ValueError('a managed runtime needs lifecycle instructions')
        if not isinstance(recipe, dict) or set(recipe) != {'argv', 'cwd'}:
            raise ValueError('runtime must contain only argv and cwd')
        argv, cwd = recipe['argv'], recipe['cwd']
        if not isinstance(argv, list) or not argv or not all(isinstance(a,str) and a and '\0' not in a for a in argv):
            raise ValueError('argv must be a nonempty list of nonempty arguments')
        if not Path(argv[0]).is_absolute() or not os.access(argv[0], os.X_OK) or not Path(argv[0]).is_file():
            raise ValueError('argv[0] must be an absolute executable path')
        if not isinstance(cwd,str) or not Path(cwd).is_absolute() or not Path(cwd).is_dir():
            raise ValueError('cwd must be an absolute existing directory')
        url = urlsplit(target)
        if url.scheme != 'http' or url.hostname not in ('localhost','127.0.0.1','::1') or url.username or url.password:
            raise ValueError('managed previews require a local HTTP URL')
        if (url.port or 80) in protected_ports or (url.port or 80) < 1024:
            raise ValueError('this server port is reserved and cannot be managed')
        recipe = {'argv':argv, 'cwd':str(Path(cwd).resolve()), 'url':target}
    return lifecycle, recipe


def identify(state, group, recipe):
    key = json.dumps([str(state.resolve()), group, recipe], sort_keys=True)
    return dict(recipe, id=hashlib.sha256(key.encode()).hexdigest()[:24])


def label(recipe):
    if not re.fullmatch('[a-f0-9]{24}', recipe.get('id','')):
        raise ValueError('invalid runtime identity')
    return 'com.marx.agent-stage.preview.' + recipe['id']


def directory(state, recipe):
    label(recipe)
    root = state / 'runtimes'
    path = root / recipe['id']
    if root.is_symlink() or path.is_symlink():
        raise OSError('Runtime state must not be a symlink')
    return path


def launchctl(*args):
    return subprocess.run(['/bin/launchctl', *args], capture_output=True, text=True, timeout=10)


def job(recipe):
    result = launchctl('print', f'gui/{os.getuid()}/' + label(recipe))
    if result.returncode:
        if result.returncode in (3, 113):
            return None
        raise OSError('Could not inspect the preview job')
    pid = re.search(r'^\s*pid = (\d+)\s*$', result.stdout, re.M)
    return {'pid':int(pid.group(1)) if pid else None}


def listeners(port):
    result = subprocess.run(['/usr/sbin/lsof','-nP','-a',f'-iTCP:{port}','-sTCP:LISTEN','-Fp'],
                            capture_output=True, text=True, timeout=2)
    if result.returncode not in (0,1):
        raise OSError('Could not check preview port ownership')
    return {int(line[1:]) for line in result.stdout.splitlines() if re.fullmatch(r'p\d+',line)}


def owns(pids, parent):
    if not parent or not pids:
        return False
    result = subprocess.run(['/bin/ps','-axo','pid=,ppid='], capture_output=True, text=True, timeout=2)
    if result.returncode:
        raise OSError('Could not verify preview process ancestry')
    parents = {int(p):int(pp) for p,pp in (line.split() for line in result.stdout.splitlines())}
    for child in pids:
        seen = set()
        while child != parent and child > 1 and child not in seen:
            seen.add(child)
            child = parents.get(child, 0)
        if child != parent:
            return False
    return True


def status(state, recipe):
    try:
        current = job(recipe)
        url = urlsplit(recipe['url'])
        pids = listeners(url.port or 80)
        if pids:
            if not current or not owns(pids, current['pid']):
                return {'state':'conflict','message':'Port belongs to another server; it was left alone.'}
            with socket.create_connection((url.hostname,url.port or 80), timeout=0.5):
                return {'state':'running','message':'Preview is running.'}
        if current and current['pid']:
            return {'state':'starting','message':'Waiting for the preview server.'}
        if current:
            return {'state':'failed','message':'Preview exited. Check its local log, then try starting again.'}
        return {'state':'stopped','message':'Preview is stopped.'}
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        return {'state':'failed','message':'Could not verify preview status. Check the local job and log.'}


def stop(recipe):
    if job(recipe) is None:
        return
    result = launchctl('bootout', f'gui/{os.getuid()}/' + label(recipe))
    if job(recipe) is not None:
        raise OSError('Could not stop the owned preview job; nothing was removed.')
    if result.returncode not in (0,3,113):
        raise OSError('Preview stop was uncertain; its files were preserved.')


def action(state, recipe, action):
    if action not in ('start','restart','stop'):
        raise ValueError('unknown preview action')
    if action == 'stop':
        stop(recipe)
        return status(state, recipe)
    url = urlsplit(recipe['url'])
    current = job(recipe)
    pids = listeners(url.port or 80)
    if pids and (not current or not owns(pids, current['pid'])):
        raise OSError('Port belongs to another server; it was left alone.')
    if action == 'start' and current and current['pid']:
        return status(state, recipe)
    if current:
        stop(recipe)
    # Recheck after stopping, so a reused port is never adopted.
    if listeners(url.port or 80):
        raise OSError('Port is still occupied; no new server was started.')
    root = directory(state, recipe)
    root.mkdir(parents=True, exist_ok=True)
    plist = root / 'job.plist'
    if plist.is_symlink() or (root / 'server.log').is_symlink():
        raise OSError('Runtime files must not be symlinks')
    config = {'Label':label(recipe), 'ProgramArguments':recipe['argv'],
              'WorkingDirectory':recipe['cwd'], 'RunAtLoad':True, 'KeepAlive':False,
              'AbandonProcessGroup':False, 'StandardOutPath':str(root / 'server.log'),
              'StandardErrorPath':str(root / 'server.log'),
              'EnvironmentVariables':{'PATH':'/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin'}}
    plist.write_bytes(plistlib.dumps(config))
    result = launchctl('bootstrap', f'gui/{os.getuid()}', str(plist))
    if result.returncode:
        raise OSError('Could not start the preview job. Check its local log and startup recipe.')
    deadline = time.monotonic() + 8
    while True:
        observed = status(state, recipe)
        if observed['state'] == 'running':
            return observed
        if observed['state'] == 'conflict':
            raise OSError(observed['message'])
        # bootstrap acknowledges registration before launchd necessarily spawns
        # the job. Give that scheduling gap the same bounded startup grace.
        if time.monotonic() >= deadline:
            if observed['state'] == 'starting':
                return observed
            raise OSError(observed['message'])
        time.sleep(0.15)


def cleanup(state, recipe):
    stop(recipe)
    root = directory(state, recipe)
    if root.exists():
        shutil.rmtree(root)
