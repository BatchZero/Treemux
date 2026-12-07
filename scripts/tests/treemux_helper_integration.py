#!/usr/bin/env python3
"""Integration test for treemux-helper (macOS and Linux, e.g. via
scripts/build-linux-helper.sh --test): spawn, attach under a real pty, relay,
detach (SIGHUP), verify the process survives, re-attach and check replay,
OSC 7501 probe reply, resize, kill, idle exit, stop --if-idle.

Usage: python3 scripts/tests/treemux_helper_integration.py <path-to-treemux-helper>

Runs against a private state directory and its own daemon; exercises spawn,
attach under a real pty, OSC 7501 probe reply, resize, detach (process
survives), replay, exit-code propagation, kill and idle exit. Takes ~2 min
(the idle-exit wait dominates).
"""
import glob, json, os, pty, re, select, signal, subprocess, sys, time, shutil, tempfile

HELPER = sys.argv[1]
STATE = tempfile.mkdtemp(prefix="treemux-it-")
os.chmod(STATE, 0o700)
LOG = os.path.join(STATE, "server.log")

def run(args, timeout=10, check=True):
    p = subprocess.run([HELPER] + args, capture_output=True, text=True, timeout=timeout)
    if check and p.returncode != 0:
        print("FAIL:", args, p.returncode, p.stdout, p.stderr); sys.exit(1)
    return p

def server_args():
    return ["server", "--state-dir", STATE, "--idle-minutes", "1", "--log-mib", "4", "--app-version", "it"]

# 1. ping without server → exit 1
p = run(["ping", "--state-dir", STATE], check=False)
assert p.returncode == 1, p

# 2. start server
log = open(LOG, "w")
server = subprocess.Popen([HELPER] + server_args(), stdout=log, stderr=log)
try:
    for _ in range(50):
        p = run(["ping", "--state-dir", STATE], check=False)
        if p.returncode == 0: break
        time.sleep(0.1)
    assert p.returncode == 0, "server did not come up: " + open(LOG).read()
    print("ping:", p.stdout.strip())

    # 3. second server instance must exit 3
    p = subprocess.run([HELPER] + server_args(), capture_output=True, text=True, timeout=10)
    assert p.returncode == 3, ("second server should be locked out", p.returncode, p.stderr)

    # 4. spawn a login shell (zsh on macOS, bash in the Linux container); bash
    #    gets an OSC title through PROMPT_COMMAND so step 8 sees one.
    shell = shutil.which("zsh") or shutil.which("bash") or "/bin/sh"
    spawn_args = ["spawn", "--state-dir", STATE, "--exec", shell, "--arg", "--login", "--cwd", "/tmp", "--rows", "24", "--cols", "80"]
    if shell.endswith("bash"):
        spawn_args += ["--env", "PROMPT_COMMAND=printf '\\033]0;treemux-it\\007'", "--env", "PS1=$ "]
    p = run(spawn_args)
    spawned = json.loads(p.stdout)
    sid = spawned["sessionID"]; pid = spawned["pid"]
    print("spawned:", sid, pid)
    time.sleep(0.8)

    def attach():
        master, slave = pty.openpty()
        import fcntl, termios, struct
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
        proc = subprocess.Popen([HELPER, "attach", sid, "--state-dir", STATE], stdin=slave, stdout=slave, stderr=slave, close_fds=True)
        os.close(slave)
        return master, proc

    def attach_id(session_id):
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
        proc = subprocess.Popen([HELPER, "attach", session_id, "--state-dir", STATE], stdin=slave, stdout=slave, stderr=slave, close_fds=True)
        os.close(slave)
        return master, proc

    def read_until(master, pattern, timeout=5):
        buf = b""
        end = time.time() + timeout
        while time.time() < end:
            r, _, _ = select.select([master], [], [], 0.2)
            if r:
                try:
                    chunk = os.read(master, 65536)
                except OSError:
                    break
                if not chunk: break
                buf += chunk
                if re.search(pattern, buf): return buf
        return buf

    # 5. attach, run a command, observe output
    master, proc = attach()
    time.sleep(0.6)
    os.write(master, b"echo INTEGRATION_$((40+2))\n")
    out = read_until(master, rb"INTEGRATION_42")
    assert b"INTEGRATION_42" in out, out[-500:]
    print("attach #1 ok, output seen")

    # 6. OSC 7501 probe: a program that sets raw mode, emits the probe on stdout
    #    and reads stdin must receive the daemon's reply (before any DA1 answer,
    #    which only libghostty could provide later in the real app).
    probe_program = (
        "/usr/bin/python3 -c 'import sys,tty,os,select,time\n"
        "tty.setraw(0)\n"
        'sys.stdout.buffer.write(b"\\x1b]7501;?\\x1b\\\\\\x1b[c"); sys.stdout.buffer.flush()\n'
        'out=b""\n'
        "end=time.time()+3\n"
        "while time.time()<end:\n"
        " r,_,_=select.select([0],[],[],0.2)\n"
        " if r: out+=os.read(0,4096)\n"
        'sys.stdout.buffer.write(b"\\r\\nGOT:"+repr(out).encode()+b"\\r\\n")\'\n'
    )
    os.write(master, b"\x15")  # clear ZLE line
    time.sleep(0.3)
    os.write(master, probe_program.encode())
    out = read_until(master, rb"GOT:b'.*states=idle,working,done,blocked,error:kinds=permission,question,auth", timeout=12)
    assert b"states=idle,working,done,blocked,error" in out, out[-600:]
    print("7501 probe reply ok")

    # 7. resize propagates (SIGWINCH to zsh: `stty size` reflects new size)
    import fcntl, termios, struct
    # window size of the attach client's tty is what libghostty would set; emulate by
    # re-attaching later with a different size instead (see step 10).
    os.write(master, b"stty size\n")
    out = read_until(master, rb"24 80")
    assert b"24 80" in out, out[-500:]
    print("stty size ok (24 80)")

    # 8. detach: SIGHUP the attach client (what libghostty does when the surface dies)
    proc.send_signal(signal.SIGHUP)
    proc.wait(timeout=5)
    os.close(master)
    time.sleep(0.5)
    os.kill(pid, 0)  # raises if dead
    print("detach ok, zsh still alive:", pid)
    lst = json.loads(run(["list", "--state-dir", STATE]).stdout)
    mine = [s for s in lst["sessions"] if s["sessionID"] == sid][0]
    assert mine["alive"] is True and mine["attachedClients"] == 0, mine
    assert mine["title"], mine  # OSC 0/2 title parsed by the daemon

    # 9. output while detached is queued / logged: can't type into it, but the ring
    #    log must replay the previous screen on re-attach.
    master, proc = attach()
    out = read_until(master, rb"INTEGRATION_42", timeout=5)
    assert b"INTEGRATION_42" in out, ("replay missing previous output", out[-800:])
    print("attach #2 ok, previous output replayed")

    # 10. re-attach with a different size: `stty size` must report the new size
    proc.send_signal(signal.SIGHUP); proc.wait(timeout=5); os.close(master)
    time.sleep(0.3)
    m2, s2 = pty.openpty()
    fcntl.ioctl(s2, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
    proc = subprocess.Popen([HELPER, "attach", sid, "--state-dir", STATE], stdin=s2, stdout=s2, stderr=s2, close_fds=True)
    os.close(s2)
    time.sleep(0.8)
    os.write(m2, b"stty size\n")
    out = read_until(m2, rb"30 100")
    assert b"30 100" in out, ("resize not propagated", out[-500:])
    print("resize ok (30 100)")

    # 10b. live SIGWINCH to a narrow/short pane (<24 rows and <80 cols) must
    #      propagate verbatim without clamping up to 24x80.
    fcntl.ioctl(m2, termios.TIOCSWINSZ, struct.pack("HHHH", 18, 43, 0, 0))
    os.kill(proc.pid, signal.SIGWINCH)
    time.sleep(0.4)
    os.write(m2, b"stty size\n")
    out = read_until(m2, rb"18 43")
    assert b"18 43" in out, ("narrow resize clamped or lost", out[-500:])
    print("narrow live resize ok (18 43)")

    # 11. exit the shell through the attach client: attach exits with the shell's code
    os.write(m2, b"exit 7\n")
    rc = proc.wait(timeout=10)
    assert rc == 7, ("attach should exit with session exit code", rc)
    os.close(m2)
    time.sleep(0.5)
    lst = json.loads(run(["list", "--state-dir", STATE]).stdout)
    mine = [s for s in lst["sessions"] if s["sessionID"] == sid][0]
    assert mine["alive"] is False and mine["exitCode"] == 7, mine
    print("exit code propagation ok")

    # 12. spawn + kill
    p = run(["spawn", "--state-dir", STATE, "--exec", "/bin/sleep", "--arg", "1000"])
    sid2 = json.loads(p.stdout)["sessionID"]; pid2 = json.loads(p.stdout)["pid"]
    time.sleep(0.3)
    run(["kill", sid2, "--state-dir", STATE])
    for _ in range(50):
        try: os.kill(pid2, 0); time.sleep(0.1)
        except ProcessLookupError: break
    else:
        raise AssertionError("killed session still alive")
    print("kill ok")

    # 13. attach to unknown session → error exit
    p = subprocess.run([HELPER, "attach", "00000000-0000-0000-0000-000000000000", "--state-dir", STATE], capture_output=True, text=True, timeout=10)
    assert p.returncode != 0, p
    print("unknown session rejected:", p.stderr.strip())

    # 14. relay transport (W1 M2) without ssh: daemon A (STATE) runs the helper
    #     itself as the relay process; it speaks frames with daemon B (STATE2),
    #     which --relay starts on demand and spawns the session into.
    import base64, json as _json
    STATE2 = tempfile.mkdtemp(prefix="treemux-it-relay-"); os.chmod(STATE2, 0o700)
    SOCKET2 = os.path.join(STATE2, "server", "treemux.sock")
    sid_r = str(__import__("uuid").uuid4()).upper()
    remote_backend = {"executable": shell, "arguments": ["-l"], "environment": {}, "workingDirectory": "/tmp", "displayName": "relay"}
    if shell.endswith("bash"):
        remote_backend["environment"]["PROMPT_COMMAND"] = "printf '\\033]0;relay-it\\007'"
    spawn_b64 = base64.b64encode(_json.dumps(remote_backend).encode()).decode()
    relay_cmd = [HELPER, "attach", sid_r, "--relay", "--state-dir", STATE2, "--spawn", spawn_b64]
    backend = {"executable": "/usr/bin/ssh", "arguments": [], "environment": {}, "workingDirectory": None,
               "displayName": "relay", "transport": "ssh-relay", "relayCommand": relay_cmd}
    p = run(["spawn", "--state-dir", STATE, "--backend-json", _json.dumps(backend), "--session", sid_r])
    spawned = _json.loads(p.stdout)
    assert spawned["sessionID"].upper() == sid_r, spawned
    print("relay: spawned through relay:", _json.dumps(spawned))
    time.sleep(1.0)
    lst_b = _json.loads(run(["list", "--state-dir", STATE2]).stdout)
    mine_b = [s for s in lst_b["sessions"] if s["sessionID"].upper() == sid_r][0]
    assert mine_b["alive"] is True and mine_b["attachedClients"] == 1, ("remote server must list the relay as attached", mine_b)
    lst_a = _json.loads(run(["list", "--state-dir", STATE]).stdout)
    mine_a = [s for s in lst_a["sessions"] if s["sessionID"].upper() == sid_r][0]
    assert mine_a["alive"] is True, mine_a
    m3, proc3 = attach_id(sid_r)
    out = read_until(m3, rb"[$] $", timeout=8)          # prompt replayed from the remote
    os.write(m3, b"echo RELAY_$((10+1))\n")
    out = read_until(m3, rb"RELAY_11")
    assert b"RELAY_11" in out, out[-500:]
    print("relay: output flows A -> GUI")
    # Even with an empty --spawn environment, RelayClient must inherit host env
    # (HOME/PATH) and ensure TERM/COLORTERM are populated.
    os.write(m3, b'echo "ENV_CHECK:$TERM:$COLORTERM:${HOME:+OK}"\n')
    out = read_until(m3, rb"ENV_CHECK:[^:\r\n]+:[^:\r\n]+:OK")
    assert re.search(rb"ENV_CHECK:[^:\r\n]+:[^:\r\n]+:OK", out), ("remote env / TERM missing", out[-500:])
    print("relay: remote env + TERM ok")
    fcntl.ioctl(m3, termios.TIOCSWINSZ, struct.pack("HHHH", 18, 43, 0, 0))
    os.kill(proc3.pid, signal.SIGWINCH)
    time.sleep(0.4)
    os.write(m3, b"stty size\n")
    out = read_until(m3, rb"18 43")
    assert b"18 43" in out, ("narrow RESIZE through the relay", out[-400:])
    print("relay: narrow resize through the relay ok (18 43)")
    # relay link killed (as if ssh died): A reconnects with backoff, B replays
    relay_pid = mine_a["attachedClients"] and None
    pl = subprocess.run(["pgrep", "-f", HELPER + " attach " + sid_r + " --relay"], capture_output=True, text=True)
    relay_pids = [int(x) for x in pl.stdout.split()]
    assert relay_pids, "relay process not found"
    for rp in relay_pids: os.kill(rp, signal.SIGKILL)
    time.sleep(3.5)
    pl = subprocess.run(["pgrep", "-f", HELPER + " attach " + sid_r + " --relay"], capture_output=True, text=True)
    assert pl.stdout.split(), "daemon A must restart the relay process"
    lst_b = _json.loads(run(["list", "--state-dir", STATE2]).stdout)
    mine_b = [s for s in lst_b["sessions"] if s["sessionID"].upper() == sid_r][0]
    assert mine_b["attachedClients"] == 1, ("remote sees the reconnected relay", mine_b)
    os.write(m3, b"stty size\n")
    out = read_until(m3, rb"18 43", timeout=8)
    assert b"18 43" in out, ("narrow size must be re-synced after relay reconnect", out[-500:])
    os.write(m3, b"echo AFTER_RECONNECT\n")
    out = read_until(m3, rb"AFTER_RECONNECT", timeout=8)
    assert b"AFTER_RECONNECT" in out, ("output after relay reconnect", out[-500:])
    print("relay: reconnect + resize sync + replay ok")
    # KILL on A travels through the relay: the remote session exits, A follows
    run(["kill", sid_r, "--state-dir", STATE])
    for _ in range(100):
        lst_b = _json.loads(run(["list", "--state-dir", STATE2]).stdout)
        mine_b = [s for s in lst_b["sessions"] if s["sessionID"].upper() == sid_r][0]
        if not mine_b["alive"]: break
        time.sleep(0.1)
    assert mine_b["alive"] is False, ("remote session must be terminated", mine_b)
    try:
        proc3.wait(timeout=10)
    except subprocess.TimeoutExpired:
        pass
    os.close(m3)
    lst_a = _json.loads(run(["list", "--state-dir", STATE]).stdout)
    mine_a = [s for s in lst_a["sessions"] if s["sessionID"].upper() == sid_r][0]
    for _ in range(50):
        if not mine_a["alive"]: break
        time.sleep(0.1)
        lst_a = _json.loads(run(["list", "--state-dir", STATE]).stdout)
        mine_a = [s for s in lst_a["sessions"] if s["sessionID"].upper() == sid_r][0]
    assert mine_a["alive"] is False, ("A must report the relayed session dead", mine_a)
    print("relay: kill through the relay ok")
    # stop daemon B (started on demand) so the test leaves nothing behind:
    # it only exits on idle, so SIGTERM the exact process by its state dir.
    subprocess.run([HELPER, "kill", sid_r, "--state-dir", STATE2], capture_output=True)
    pl = subprocess.run(["pgrep", "-f", "server --state-dir " + STATE2], capture_output=True, text=True)
    for pid in pl.stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
    time.sleep(0.5)
    shutil.rmtree(STATE2, ignore_errors=True)

    # 15. idle exit: no sessions, no clients → exits within ~90 s (timer ticks every 30 s)
    t0 = time.time()
    while server.poll() is None and time.time() - t0 < 100:
        time.sleep(1)
    assert server.poll() == 0, ("server should exit 0 on idle", server.returncode)
    print("idle exit ok after %.0fs" % (time.time() - t0))

    # 16. stop --if-idle (the GUI's quit path, D5): refused while a session is
    #     alive (exit 1, server stays), granted once nothing is left (exit 0,
    #     server exits at once instead of waiting for the idle timer). The
    #     second request arrives right after KILL, so it also covers the grace
    #     period the server gives sessions that are still exiting.
    log2 = open(LOG, "a")
    server2 = subprocess.Popen([HELPER] + server_args(), stdout=log2, stderr=log2)
    try:
        for _ in range(50):
            p = run(["ping", "--state-dir", STATE], check=False)
            if p.returncode == 0: break
            time.sleep(0.1)
        assert p.returncode == 0, "second server did not come up: " + open(LOG).read()
        p = run(["spawn", "--state-dir", STATE, "--exec", shell, "--arg", "--login", "--cwd", "/tmp"])
        sid2 = json.loads(p.stdout)["sessionID"]
        p = run(["stop", "--if-idle", "--state-dir", STATE], check=False)
        assert p.returncode == 1 and "in_use" in p.stderr, ("idle stop must be refused with a live session", p.returncode, p.stderr)
        time.sleep(0.3)
        assert server2.poll() is None, "server must keep running after a refused idle stop"
        lst = json.loads(run(["list", "--state-dir", STATE]).stdout)
        assert [s for s in lst["sessions"] if s["sessionID"] == sid2][0]["alive"], "a refused stop must not end the session"
        run(["kill", sid2, "--state-dir", STATE])
        t0 = time.time()
        p = run(["stop", "--if-idle", "--state-dir", STATE], check=False)
        assert p.returncode == 0, ("idle stop must be granted once the last session is gone", p.returncode, p.stderr)
        server2.wait(timeout=10)
        assert server2.returncode == 0, ("server should exit 0 on stop", server2.returncode)
        print("stop --if-idle ok (refused while alive, granted after kill) in %.1fs" % (time.time() - t0))
    finally:
        if server2.poll() is None:
            server2.kill()
        log2.close()

    # 17. Ghost 7-day retention across restarts without overwrite + consume/kill cleanup
    import hashlib as _hashlib, stat as _stat
    STATE_G = tempfile.mkdtemp(prefix="treemux-it-ghost-"); os.chmod(STATE_G, 0o700)
    def start_daemon(state_dir):
        lg = open(os.path.join(state_dir, "it.log"), "a")
        proc = subprocess.Popen(
            [HELPER, "server", "--state-dir", state_dir, "--idle-minutes", "5", "--log-mib", "4", "--app-version", "it"],
            stdout=lg, stderr=lg,
        )
        for _ in range(50):
            if run(["ping", "--state-dir", state_dir], check=False).returncode == 0:
                return proc, lg
            time.sleep(0.1)
        raise AssertionError("daemon failed to start in " + state_dir)

    def stop_daemon(proc, lg, state_dir):
        run(["stop", "--state-dir", state_dir], check=False)
        try:
            proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            proc.kill()
        lg.close()

    osc7577_emitter = (
        "import os, sys, time, base64, hashlib\n"
        "tok = os.environ['OSC7577_TOKEN']\n"
        "argv = ','.join(base64.b64encode(a.encode()).decode() for a in sys.argv[1:])\n"
        "body = f'pid={os.getpid()}:time={int(time.time())}:argv={argv}'\n"
        "mac = hashlib.sha256((body + ':' + tok).encode()).hexdigest()\n"
        "sys.stdout.write(f'\\x1b]7577;{body}:mac={mac}\\x1b\\\\')\n"
        "sys.stdout.flush()\n"
        "time.sleep(60)\n"
    )
    try:
        g1, lg1 = start_daemon(STATE_G)
        p = run(["spawn", "--state-dir", STATE_G, "--exec", sys.executable, "--arg", "-c", "--arg", osc7577_emitter, "--arg", "pi", "--arg", "--session", "--arg", "ghost-keep-1", "--cwd", "/tmp"])
        sid_g1 = json.loads(p.stdout)["sessionID"]
        # Wait until the OSC 7577 resume record is registered.
        for _ in range(40):
            lst = json.loads(run(["list", "--state-dir", STATE_G]).stdout)["sessions"]
            me = [s for s in lst if s["sessionID"] == sid_g1][0]
            if me.get("resume"):
                break
            time.sleep(0.1)
        assert me.get("resume") and me["resume"]["app"] == "pi" and me["resume"].get("source") == "osc7577", me
        stop_daemon(g1, lg1, STATE_G)

        # Restart into G2: sid_g1 is a ghost; spawn an unrelated session (triggers persistNow) and restart again!
        g2, lg2 = start_daemon(STATE_G)
        lst = json.loads(run(["list", "--state-dir", STATE_G]).stdout)["sessions"]
        g_me = [s for s in lst if s["sessionID"] == sid_g1][0]
        assert g_me["alive"] is False and g_me["resume"]["argv"] == ["pi", "--session", "ghost-keep-1"], g_me
        p2 = run(["spawn", "--state-dir", STATE_G, "--exec", "/bin/sleep", "--arg", "30"])
        sid_g2 = json.loads(p2.stdout)["sessionID"]
        time.sleep(1.5)  # allow debounced persistNow() to rewrite sessions.json
        stop_daemon(g2, lg2, STATE_G)

        # Restart into G3: sid_g1's ghost + resume MUST survive the rewrite!
        g3, lg3 = start_daemon(STATE_G)
        lst = json.loads(run(["list", "--state-dir", STATE_G]).stdout)["sessions"]
        g_me3 = [s for s in lst if s["sessionID"] == sid_g1]
        assert g_me3 and g_me3[0]["alive"] is False and g_me3[0]["resume"]["argv"] == ["pi", "--session", "ghost-keep-1"], lst

        # Consuming sid_g1 via --replaces discards the ghost immediately.
        p3 = run(["spawn", "--state-dir", STATE_G, "--exec", "/bin/sleep", "--arg", "30", "--replaces", sid_g1])
        sid_g3 = json.loads(p3.stdout)["sessionID"]
        lst = json.loads(run(["list", "--state-dir", STATE_G]).stdout)["sessions"]
        assert not any(s["sessionID"] == sid_g1 for s in lst), ("replaced ghost should be removed", lst)

        # Also test discarding a ghost via `kill`.
        run(["kill", sid_g3, "--state-dir", STATE_G])
        stop_daemon(g3, lg3, STATE_G)
        g4, lg4 = start_daemon(STATE_G)
        run(["kill", sid_g2, "--state-dir", STATE_G], check=False)
        stop_daemon(g4, lg4, STATE_G)
        print("ghost 7-day persistence, non-overwrite & consume cleanup ok")
    finally:
        shutil.rmtree(STATE_G, ignore_errors=True)

    # 18. Custom resume-rules.json + opt-in process detect rule
    STATE_D = tempfile.mkdtemp(prefix="treemux-it-detect-"); os.chmod(STATE_D, 0o700)
    try:
        rules = {
            "version": 1,
            "useBuiltInRules": True,
            "disabledPrograms": [],
            "trustRules": [],
            "detectRules": [{
                "program": "sleep",
                "enabled": True,
                "mode": {"type": "customCommand", "command": ["/bin/sleep", "123"]},
                "dropFlags": [],
                "refuseFlags": [],
            }],
        }
        with open(os.path.join(STATE_D, "resume-rules.json"), "w") as f:
            json.dump(rules, f)
        d1, ld1 = start_daemon(STATE_D)
        p = run(["spawn", "--state-dir", STATE_D, "--exec", shell, "--arg", "-i", "--cwd", "/tmp"])
        sid_d = json.loads(p.stdout)["sessionID"]
        md, sd = pty.openpty()
        fcntl.ioctl(sd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
        pd = subprocess.Popen([HELPER, "attach", sid_d, "--state-dir", STATE_D], stdin=sd, stdout=sd, stderr=sd, close_fds=True)
        os.close(sd)
        os.write(md, b"echo DETECT_READY\n")
        assert b"DETECT_READY" in read_until(md, rb"DETECT_READY", timeout=10)
        os.write(md, b"/bin/sleep 60\n")
        # Wait until /bin/sleep is in the foreground (detected or process started).
        for _ in range(40):
            lst = json.loads(run(["list", "--state-dir", STATE_D]).stdout)["sessions"]
            me_d = [s for s in lst if s["sessionID"] == sid_d][0]
            if me_d.get("resume") and me_d["resume"].get("source") == "detect":
                break
            time.sleep(0.15)
        stop_daemon(d1, ld1, STATE_D)
        try: pd.wait(timeout=5)
        except subprocess.TimeoutExpired: pd.kill()
        os.close(md)

        d2, ld2 = start_daemon(STATE_D)
        lst = json.loads(run(["list", "--state-dir", STATE_D]).stdout)["sessions"]
        d_me = [s for s in lst if s["sessionID"] == sid_d][0]
        assert d_me["alive"] is False, d_me
        assert d_me.get("resume") and d_me["resume"]["argv"] == ["/bin/sleep", "123"] and d_me["resume"].get("source") == "detect", d_me
        stop_daemon(d2, ld2, STATE_D)
        print("process detect rule + shutdown capture ok")
    finally:
        shutil.rmtree(STATE_D, ignore_errors=True)

    # 19. Relay local-restart reconnect + remote-restart auto-resume
    STATE_L = tempfile.mkdtemp(prefix="treemux-it-relay-local-"); os.chmod(STATE_L, 0o700)
    STATE_R = tempfile.mkdtemp(prefix="treemux-it-relay-remote-"); os.chmod(STATE_R, 0o700)
    probe_script = os.path.join(STATE_R, "fake-agent")
    try:
        with open(probe_script, "w") as f:
            f.write(
                "#!/bin/sh\n"
                "if [ \"$1\" = \"--resume\" ]; then\n"
                "  echo REMOTE_RESUMED_OK_$2\n"
                "  exec /bin/sleep 60\n"
                "fi\n"
                "exec /bin/sleep 60\n"
            )
        os.chmod(probe_script, 0o755)
        with open(os.path.join(STATE_R, "resume-rules.json"), "w") as f:
            json.dump({
                "version": 1,
                "useBuiltInRules": True,
                "disabledPrograms": [],
                "trustRules": [{
                    "program": "fake-agent",
                    "allowedSubcommands": ["--resume"],
                    "dropFlags": [],
                    "refuseFlags": [],
                }],
                "detectRules": [],
            }, f)

        l1, ll1 = start_daemon(STATE_L)
        r1, lr1 = start_daemon(STATE_R)
        sid_rr = str(__import__("uuid").uuid4()).upper()
        remote_spec = {"executable": shell, "arguments": ["-l"], "environment": dict(os.environ), "workingDirectory": "/tmp", "displayName": "remote"}
        spawn_b64_rr = base64.b64encode(json.dumps(remote_spec).encode()).decode()
        relay_cmd_rr = [HELPER, "attach", "{session}", "--relay", "--state-dir", STATE_R, "--spawn", spawn_b64_rr]
        relay_backend_rr = {
            "executable": "/usr/bin/ssh", "arguments": [], "environment": {}, "workingDirectory": None,
            "displayName": "remote", "transport": "ssh-relay", "relayCommand": relay_cmd_rr,
        }
        run(["spawn", "--state-dir", STATE_L, "--backend-json", json.dumps(relay_backend_rr), "--session", sid_rr])
        time.sleep(0.8)

        mr, sr = pty.openpty()
        fcntl.ioctl(sr, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
        pr = subprocess.Popen([HELPER, "attach", sid_rr, "--state-dir", STATE_L], stdin=sr, stdout=sr, stderr=sr, close_fds=True)
        os.close(sr)
        time.sleep(0.6)
        os.write(mr, b"echo BEFORE_LOCAL_REBOOT\n")
        out = read_until(mr, rb"BEFORE_LOCAL_REBOOT", timeout=8)
        assert b"BEFORE_LOCAL_REBOOT" in out, out[-400:]

        # Restart ONLY the local daemon (simulating local laptop reboot while remote stays up).
        stop_daemon(l1, ll1, STATE_L)
        try: pr.wait(timeout=5)
        except subprocess.TimeoutExpired: pr.kill()
        os.close(mr)

        # Stopping the local daemon must DETACH, never kill the remote session!
        lst_r_after_local_stop = json.loads(run(["list", "--state-dir", STATE_R]).stdout)["sessions"]
        rm_alive = [s for s in lst_r_after_local_stop if s["sessionID"].upper() == sid_rr][0]
        assert rm_alive["alive"] is True, ("local shutdown must leave remote session alive", rm_alive)

        l2, ll2 = start_daemon(STATE_L)
        # Re-spawn local relay reusing the SAME sid_rr -> must attach to the surviving remote session!
        run(["spawn", "--state-dir", STATE_L, "--backend-json", json.dumps(relay_backend_rr), "--session", sid_rr, "--replaces", sid_rr])
        time.sleep(0.8)
        mr2, sr2 = pty.openpty()
        fcntl.ioctl(sr2, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
        pr2 = subprocess.Popen([HELPER, "attach", sid_rr, "--state-dir", STATE_L], stdin=sr2, stdout=sr2, stderr=sr2, close_fds=True)
        os.close(sr2)
        out = read_until(mr2, rb"BEFORE_LOCAL_REBOOT", timeout=8)
        assert b"BEFORE_LOCAL_REBOOT" in out, ("reconnected relay must replay live remote output", out[-500:])
        print("relay: local-restart reconnect to live remote session ok")

        # Now emit an OSC 7577 resume report inside the remote session, then restart BOTH remote & local!
        emitter_path = os.path.join(STATE_R, "emit_7577.py")
        with open(emitter_path, "w") as ef:
            ef.write(
                "import os, time, base64, hashlib, sys\n"
                "tok = os.environ['OSC7577_TOKEN']\n"
                f"argv = ','.join(base64.b64encode(a.encode()).decode() for a in [{probe_script!r}, '--resume', 'tok42'])\n"
                "body = f'pid={os.getpid()}:time={int(time.time())}:argv={argv}'\n"
                "mac = hashlib.sha256((body + ':' + tok).encode()).hexdigest()\n"
                "sys.stdout.write('\\x1b]7577;' + body + ':mac=' + mac + '\\x1b\\\\')\n"
                "sys.stdout.flush()\n"
                "print('EMIT_DONE')\n"
            )
        os.write(mr2, f"{sys.executable} {emitter_path}\n".encode())
        assert b"EMIT_DONE" in read_until(mr2, rb"EMIT_DONE", timeout=10)
        for _ in range(40):
            lst_r = json.loads(run(["list", "--state-dir", STATE_R]).stdout)["sessions"]
            rm = [s for s in lst_r if s["sessionID"].upper() == sid_rr][0]
            if rm.get("resume"):
                break
            time.sleep(0.15)
        assert rm.get("resume") and rm["resume"]["app"] == "fake-agent", rm

        stop_daemon(l2, ll2, STATE_L)
        stop_daemon(r1, lr1, STATE_R)
        try: pr2.wait(timeout=5)
        except subprocess.TimeoutExpired: pr2.kill()
        os.close(mr2)

        l3, ll3 = start_daemon(STATE_L)
        r2, lr2 = start_daemon(STATE_R)
        run(["spawn", "--state-dir", STATE_L, "--backend-json", json.dumps(relay_backend_rr), "--session", sid_rr, "--replaces", sid_rr])
        time.sleep(0.8)
        mr3, sr3 = pty.openpty()
        fcntl.ioctl(sr3, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
        pr3 = subprocess.Popen([HELPER, "attach", sid_rr, "--state-dir", STATE_L], stdin=sr3, stdout=sr3, stderr=sr3, close_fds=True)
        os.close(sr3)
        out = read_until(mr3, rb"REMOTE_RESUMED_OK_tok42", timeout=10)
        assert b"REMOTE_RESUMED_OK_tok42" in out, ("remote relay must auto-resume via remote ghost resume", out[-500:])
        print("relay: remote-restart auto-resume ok")

        stop_daemon(l3, ll3, STATE_L)
        stop_daemon(r2, lr2, STATE_R)
        try: pr3.wait(timeout=5)
        except subprocess.TimeoutExpired: pr3.kill()
        os.close(mr3)
    finally:
        shutil.rmtree(STATE_L, ignore_errors=True)
        shutil.rmtree(STATE_R, ignore_errors=True)

    print("ALL PASSED")
finally:
    if server.poll() is None:
        server.kill()
    log.close()
    print("--- server log tail ---")
    print("".join(open(LOG).readlines()[-15:]))
    if os.environ.get("TREEMUX_IT_VERBOSE"):
        print("--- attach.log tail ---")
        print("".join(open(os.path.join(STATE, "server", "attach.log")).readlines()[-8:]))
        for f in glob.glob(os.path.join(STATE, "server", "relay-*.log")):
            print("--- relay log", f, "---"); print(open(f).read()[-1500:])
    shutil.rmtree(STATE, ignore_errors=True)
