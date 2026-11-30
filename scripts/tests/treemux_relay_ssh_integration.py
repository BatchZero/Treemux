#!/usr/bin/env python3
"""End-to-end test of the ssh relay (handoff §5 W1 M2) against a real Linux
host running Treemux Server: local daemon -> ssh -> `treemux-helper attach
--relay` -> remote daemon. Checks output flow, reconnect after the ssh process
is killed, and KILL through the relay.

Needs an ssh-reachable Linux host with Treemux Server installed and key auth:
    HELPER=<path-to-treemux-helper>
    PUB="$(cat ~/.ssh/id_rsa.pub)"
    docker run -d --name treemux-sshd -p 127.0.0.1:2222:22 ubuntu:24.04 sleep infinity
    docker exec treemux-sshd bash -c 'apt-get update -qq && apt-get install -y -qq openssh-server'
    docker exec -e PUBKEY="$PUB" treemux-sshd bash -c 'mkdir -p /run/sshd /etc/ssh && ssh-keygen -A &&
      useradd -m -s /bin/bash tester && mkdir -p /home/tester/.ssh && echo "$PUBKEY" > /home/tester/.ssh/authorized_keys &&
      chmod 700 /home/tester/.ssh && chmod 600 /home/tester/.ssh/authorized_keys && chown -R tester:tester /home/tester/.ssh &&
      (nohup /usr/sbin/sshd -D -e >/tmp/sshd.log 2>&1 &)'
    # build + install the server (scripts/build-linux-helper.sh --static --arch aarch64 --output dist/linux)
    $HELPER server install -p 2222 tester@127.0.0.1 --binaries-dir dist/linux --app-version 0.0.30
    python3 scripts/tests/treemux_relay_ssh_integration.py $HELPER
    $HELPER server uninstall -p 2222 tester@127.0.0.1; docker rm -f treemux-sshd

Override the target with TREEMUX_SSH_TEST_PORT / TREEMUX_SSH_TEST_USER / TREEMUX_SSH_TEST_HOST.
"""
import base64, json, os, pty, re, select, signal, subprocess, sys, tempfile, time, fcntl, termios, struct, shutil
HELPER = sys.argv[1]
PORT = os.environ.get("TREEMUX_SSH_TEST_PORT", "2222")
USER = os.environ.get("TREEMUX_SSH_TEST_USER", "tester")
HOST = os.environ.get("TREMUX_SSH_TEST_HOST", "127.0.0.1")
DEST = f"{USER}@{HOST}"
STATE = tempfile.mkdtemp(prefix="treemux-relay-ssh-"); os.chmod(STATE, 0o700)
def run(args, timeout=20, check=True):
    p = subprocess.run([HELPER] + args, capture_output=True, text=True, timeout=timeout)
    if check and p.returncode != 0: print("FAIL", args, p.returncode, p.stdout, p.stderr); sys.exit(1)
    return p
server = subprocess.Popen([HELPER, "server", "--state-dir", STATE, "--idle-minutes", "1", "--log-mib", "4"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(50):
        if run(["ping", "--state-dir", STATE], check=False).returncode == 0: break
        time.sleep(0.1)
    sid = str(__import__("uuid").uuid4()).upper()
    remote = {"executable": "/bin/bash", "arguments": ["-l"], "environment": {"PS1": "relay$ ", "TERM": "xterm-256color"}, "workingDirectory": "/tmp", "displayName": "tester"}
    b64 = base64.b64encode(json.dumps(remote).encode()).decode()
    cmd = ["/usr/bin/ssh", "-T", "-o", "StrictHostKeyChecking=no", "-o", "ServerAliveInterval=30", "-p", PORT, DEST,
           "~/.treemux/server/current/treemux-helper", "attach", sid, "--relay", "--spawn", b64]
    backend = {"executable": "/usr/bin/ssh", "arguments": [], "environment": {}, "workingDirectory": None, "displayName": "tester",
               "transport": "ssh-relay", "relayCommand": cmd,
               "relayKillCommand": ["/usr/bin/ssh", "-T", "-o", "StrictHostKeyChecking=no", "-p", PORT, DEST, "~/.treemux/server/current/treemux-helper", "kill", sid]}
    p = run(["spawn", "--state-dir", STATE, "--backend-json", json.dumps(backend), "--session", sid])
    print("spawned", p.stdout.strip())
    m, s = pty.openpty(); fcntl.ioctl(s, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
    proc = subprocess.Popen([HELPER, "attach", sid, "--state-dir", STATE], stdin=s, stdout=s, stderr=s, close_fds=True); os.close(s)
    def read_until(pattern, timeout=15):
        buf = b""; end = time.time() + timeout
        while time.time() < end:
            r, _, _ = select.select([m], [], [], 0.2)
            if r:
                try: chunk = os.read(m, 65536)
                except OSError: break
                if not chunk: break
                buf += chunk
                if re.search(pattern, buf): return buf
        return buf
    out = read_until(rb":/tmp\$ ")
    assert b":/tmp$ " in out, out[-500:]
    os.write(m, b"echo OVER_SSH_$((7*6))\n")
    out = read_until(rb"OVER_SSH_42"); assert b"OVER_SSH_42" in out, out[-500:]
    print("ssh relay: remote shell reachable, output flows")
    lst = json.loads(run(["list", "--state-dir", STATE]).stdout)
    me = [x for x in lst["sessions"] if x["sessionID"].upper() == sid][0]
    print("local list:", "alive" if me["alive"] else "dead", "attached=%d" % me["attachedClients"], "title=%r" % me.get("title"))
    # kill the local ssh process → daemon reconnects
    pl = subprocess.run(["pgrep", "-f", f"{DEST} ~/.treemux/server/current/treemux-helper attach"], capture_output=True, text=True)
    pids = [int(x) for x in pl.stdout.split()]
    assert pids, "ssh relay process not found"
    for rp in pids: os.kill(rp, signal.SIGKILL)
    time.sleep(4)
    pl = subprocess.run(["pgrep", "-f", f"{DEST} ~/.treemux/server/current/treemux-helper attach"], capture_output=True, text=True)
    assert pl.stdout.split(), "daemon must restart the ssh relay"
    os.write(m, b"echo AFTER_$((1+1))\n")
    out = read_until(rb"AFTER_2"); assert b"AFTER_2" in out, out[-500:]
    print("ssh relay: reconnected after SIGKILL, output flows again")
    run(["kill", sid, "--state-dir", STATE])
    for _ in range(100):
        lst = json.loads(run(["list", "--state-dir", STATE]).stdout)
        me = [x for x in lst["sessions"] if x["sessionID"].upper() == sid][0]
        if not me["alive"]: break
        time.sleep(0.1)
    assert not me["alive"], me
    remote_alive = subprocess.run(["/usr/bin/ssh", "-o", "BatchMode=yes", "-p", PORT, DEST, "~/.treemux/server/current/treemux-helper list"], capture_output=True, text=True)
    rs = [x for x in json.loads(remote_alive.stdout)["sessions"] if x["sessionID"].upper() == sid][0]
    assert rs["alive"] is False, rs
    print("ssh relay: KILL through relay terminated the remote session (remote exit code %s)" % rs.get("exitCode"))
    proc.wait(timeout=10)
    print("ALL PASSED")
finally:
    server.terminate()
    try: proc.kill()
    except Exception: pass
    log = os.path.join(STATE, "server", "server.log")
    if os.path.exists(log): print("".join(open(log).readlines()[-8:]))
    for f in __import__("glob").glob(os.path.join(STATE, "server", "relay-*.log")): print("relay log:", open(f).read()[-500:])
    shutil.rmtree(STATE, ignore_errors=True)
