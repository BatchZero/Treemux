#!/usr/bin/env python3
"""Integration test for treemux-helper: spawn, attach under a real pty,
detach (SIGHUP), verify the process survives, re-attach and check replay,
OSC 7501 probe reply, resize, kill, idle exit.

Usage: python3 scripts/tests/treemux_helper_integration.py <path-to-treemux-helper>

Runs against a private state directory and its own daemon; exercises spawn,
attach under a real pty, OSC 7501 probe reply, resize, detach (process
survives), replay, exit-code propagation, kill and idle exit. Takes ~2 min
(the idle-exit wait dominates).
"""
import json, os, pty, re, select, signal, subprocess, sys, time, shutil, tempfile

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

    # 4. spawn a login zsh
    p = run(["spawn", "--state-dir", STATE, "--exec", "/bin/zsh", "--arg", "--login", "--cwd", "/tmp", "--rows", "24", "--cols", "80"])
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

    # 14. idle exit: no sessions, no clients → exits within ~90 s (timer ticks every 30 s)
    t0 = time.time()
    while server.poll() is None and time.time() - t0 < 100:
        time.sleep(1)
    assert server.poll() == 0, ("server should exit 0 on idle", server.returncode)
    print("idle exit ok after %.0fs" % (time.time() - t0))
    print("ALL PASSED")
finally:
    if server.poll() is None:
        server.kill()
    log.close()
    print("--- server log tail ---")
    print("".join(open(LOG).readlines()[-15:]))
    shutil.rmtree(STATE, ignore_errors=True)
