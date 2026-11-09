"""Control the guard's login items.

The guard is registered with the modern ServiceManagement API
(SMAppService) through the app binary itself. Older installs that used a
``~/Library/LaunchAgents`` plist are migrated automatically: the legacy job is
booted out and its plist removed before the modern agent is registered.

The binary is the single source of truth for both plist formats, so the Swift
generators and this script never disagree. "Start at login" means the service
is registered, not merely that a plist file exists.
"""

import ctypes
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

LABEL = 'com.github.siri-attention-guard'


def service_target():
    return f'gui/{os.getuid()}/{LABEL}'


def agent_path():
    return Path.home() / 'Library' / 'LaunchAgents' / f'{LABEL}.plist'


def lock_path():
    return Path(tempfile.gettempdir()) / f'attention-siri-guard-{os.getuid()}.lock'


def log_path():
    return Path.home() / 'Library' / 'Logs' / 'siri-attention-guard.log'


def running_pid(binary):
    try:
        pid = int(lock_path().read_text().strip())
        if pid <= 1:
            return None
        buffer = ctypes.create_string_buffer(4096)
        libproc = ctypes.CDLL('/usr/lib/libproc.dylib')
        libproc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
        libproc.proc_pidpath.restype = ctypes.c_int
        if libproc.proc_pidpath(pid, buffer, len(buffer)) <= 0:
            return None
        path = Path(os.fsdecode(buffer.value)).resolve()
        # The guard and the menu bar UI are the same executable. Only the lock
        # owner (the guard) counts; the UI keeps its own lock.
        if path != binary:
            return None
        return pid
    except (OSError, ValueError):
        return None


def run_binary(binary, mode):
    """Run the app binary in a CLI mode, or None when it cannot be executed."""
    try:
        return subprocess.run([str(binary), mode], capture_output=True, text=True)
    except OSError:
        return None


def parse_status(result, prefix):
    if result is None or result.returncode != 0:
        return None
    text = result.stdout.strip()
    if text.startswith(f'{prefix}='):
        text = text.split('=', 1)[1].strip()
    return text or None


def agent_status(binary):
    """Modern SMAppService agent status, or None when unavailable."""
    return parse_status(run_binary(binary, '--agent-status'), 'agent')


def menu_bar_status(binary):
    """SMAppService main-app login item status, or None when unavailable."""
    return parse_status(run_binary(binary, '--login-item-status'), 'login-item')


def legacy_loaded():
    """True when an older per-user LaunchAgent is installed and loaded."""
    if not agent_path().exists():
        return False
    return subprocess.run(['launchctl', 'print', service_target()],
                          stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL).returncode == 0


def login_status(binary):
    """'enabled', 'requires approval', 'not registered', ... for display."""
    status = agent_status(binary)
    if status is not None:
        return status
    return 'enabled' if legacy_loaded() else 'not registered'


def recent_log():
    try:
        return '\n'.join(log_path().read_text(errors='replace').splitlines()[-8:])
    except OSError:
        return ''


def agent_plist(binary):
    """Legacy LaunchAgent plist from the binary, or None when it fails."""
    result = run_binary(binary, '--print-agent-plist')
    return result.stdout.encode() if result is not None and result.returncode == 0 else None


def status_lines(pid, login):
    return [
        f'Guard: running (PID {pid})' if pid else 'Guard: stopped',
        f'Start at login: {login}',
    ]


def do_status(binary):
    for line in status_lines(running_pid(binary), login_status(binary)):
        print(line, flush=True)
    return subprocess.call([str(binary), '--status'])


def remove_legacy_agent():
    """Boot out and delete an old LaunchAgent so BTM has one entry only."""
    if legacy_loaded():
        subprocess.run(['launchctl', 'bootout', service_target()],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    agent_path().unlink(missing_ok=True)


def stop_process(binary):
    pid = running_pid(binary)
    if pid:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    for _ in range(60):
        if running_pid(binary) is None:
            return True
        time.sleep(0.05)
    return False


def do_stop(binary):
    status = agent_status(binary)
    if status is not None:
        if status in ('enabled', 'requires approval'):
            result = run_binary(binary, '--agent-unregister')
            if result is None:
                print('Could not run the guard binary.', file=sys.stderr)
                return 1
            if result.returncode:
                print((result.stderr or result.stdout).strip()
                      or 'Could not stop login service.', file=sys.stderr)
                return result.returncode
        remove_legacy_agent()
    else:
        if legacy_loaded():
            result = subprocess.run(['launchctl', 'bootout', service_target()],
                                    capture_output=True, text=True)
            if result.returncode:
                print(result.stderr.strip() or 'Could not stop login service.', file=sys.stderr)
                return result.returncode
        agent_path().unlink(missing_ok=True)

    if not stop_process(binary):
        print('Guard has not exited; no force-kill was sent.', file=sys.stderr)
        return 1
    print('Guard stopped; start at login disabled.')
    return 0


def wait_for_guard(binary, timeout=5):
    deadline = time.monotonic() + timeout
    while running_pid(binary) is None and time.monotonic() < deadline:
        time.sleep(0.05)
    return running_pid(binary)


def do_start(binary):
    status = agent_status(binary)
    if status is None:
        return legacy_start(binary)

    if running_pid(binary) and status not in ('enabled', 'requires approval'):
        print('A foreground or older detached guard is running. Stop it before enabling the login service.',
              file=sys.stderr)
        return 1

    remove_legacy_agent()

    if status not in ('enabled', 'requires approval'):
        result = run_binary(binary, '--agent-register')
        if result is None:
            print('Could not run the guard binary.', file=sys.stderr)
            return 1
        if result.returncode:
            print((result.stderr or result.stdout).strip()
                  or 'Could not register the login item.', file=sys.stderr)
            return result.returncode
        status = agent_status(binary) or status

    if status == 'requires approval':
        print('Approve Siri Attention Guard in System Settings > General > Login Items.',
              file=sys.stderr)

    pid = wait_for_guard(binary)
    if pid is None:
        print('Guard did not start. Recent diagnostics:\n' + recent_log(), file=sys.stderr)
        return 1
    print(f'Guard running (PID {pid}); starts at login. Log: {log_path()}')
    return 0


def legacy_start(binary):
    if running_pid(binary) and not legacy_loaded():
        print('A foreground or older detached guard is running. Stop it before enabling the login service.',
              file=sys.stderr)
        return 1
    expected = agent_plist(binary)
    if expected is None:
        print('Could not read the launch agent plist from the guard binary.', file=sys.stderr)
        return 1
    log_path().parent.mkdir(parents=True, exist_ok=True)
    agent = agent_path()
    agent.parent.mkdir(parents=True, exist_ok=True)
    if agent.exists() and agent.read_bytes() != expected:
        if legacy_loaded():
            result = subprocess.run(['launchctl', 'bootout', service_target()],
                                    capture_output=True, text=True)
            if result.returncode:
                print(result.stderr.strip() or 'Could not replace login service.', file=sys.stderr)
                return result.returncode
        agent.unlink()
    if not agent.exists():
        fd = os.open(agent, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, 'wb') as stream:
            stream.write(expected)
    if not legacy_loaded():
        result = subprocess.run(['launchctl', 'bootstrap', f'gui/{os.getuid()}', str(agent)],
                                capture_output=True, text=True)
        if result.returncode:
            print(result.stderr.strip() or 'Could not start login service.', file=sys.stderr)
            agent.unlink(missing_ok=True)
            return result.returncode
    pid = wait_for_guard(binary)
    if pid is None:
        subprocess.run(['launchctl', 'bootout', service_target()],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        agent.unlink(missing_ok=True)
        print('Guard did not start. Recent diagnostics:\n' + recent_log(), file=sys.stderr)
        return 1
    print(f'Guard running (PID {pid}); starts at login. Log: {log_path()}')
    return 0


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ('start', 'stop', 'status'):
        print('Expected start, stop, or status.', file=sys.stderr)
        return 64
    action = sys.argv[1]
    binary = Path(sys.argv[2]).resolve()
    if action == 'status':
        return do_status(binary)
    if action == 'stop':
        return do_stop(binary)
    return do_start(binary)


if __name__ == '__main__':
    sys.exit(main())
