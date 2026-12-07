#!/usr/bin/env python3
"""End-to-end integration tests for P2-1, P2-2, and P2-4 server features:
- P2-1: Headless VT capture, offline terminal query replies (DA1/CPR/DECRQM/OSC10),
        disk screen snapshots (snapshot.db + .snap), and `--restore` across restarts.
- P2-2: Server-authoritative LayoutStore (`layout get` / `layoutMutate`) persistence
        across daemon restarts and multi-client state consistency.
- P2-4: Cross-host `cp` atomic chunked upload/download with SHA-256 verification &
        permission preservation, `forward` TCP forwarding over DaemonProtocol, and
        `open` request broadcast.

Usage: python3 scripts/tests/treemux_helper_p2_integration.py <path-to-treemux-helper>
"""
import hashlib, json, os, shutil, socket, struct, subprocess, sys, tempfile, threading, time, uuid

HELPER = sys.argv[1]
STATE = tempfile.mkdtemp(prefix="treemux-p2-it-")
os.chmod(STATE, 0o700)


def run(args, timeout=15, check=True):
    p = subprocess.run([HELPER] + args, capture_output=True, text=True, timeout=timeout)
    if check and p.returncode != 0:
        print("FAIL:", args, p.returncode, p.stdout, p.stderr)
        sys.exit(1)
    return p


def start_server(state_dir):
    log_path = os.path.join(state_dir, "server.log")
    lg = open(log_path, "a")
    proc = subprocess.Popen(
        [HELPER, "server", "--state-dir", state_dir, "--restore", "--idle-minutes", "5", "--app-version", "p2-it"],
        stdout=lg, stderr=lg,
    )
    for _ in range(50):
        if run(["ping", "--state-dir", state_dir], check=False).returncode == 0:
            return proc, lg
        time.sleep(0.1)
    raise AssertionError("server failed to start:\n" + open(log_path).read())


def stop_server(proc, lg, state_dir):
    run(["stop", "--state-dir", state_dir], check=False)
    try:
        proc.wait(timeout=8)
    except subprocess.TimeoutExpired:
        proc.kill()
    lg.close()


def send_frame(sock, frame_type, payload_bytes):
    sock.sendall(struct.pack(">IB", len(payload_bytes), frame_type) + payload_bytes)


def recv_frame(sock):
    hdr = b""
    while len(hdr) < 5:
        chunk = sock.recv(5 - len(hdr))
        if not chunk:
            raise EOFError("socket closed")
        hdr += chunk
    length, ftype = struct.unpack(">IB", hdr)
    body = b""
    while len(body) < length:
        chunk = sock.recv(length - len(body))
        if not chunk:
            raise EOFError("socket closed in body")
        body += chunk
    return ftype, body


try:
    srv1, lg1 = start_server(STATE)
    sock_path = os.path.join(STATE, "server", "treemux.sock")

    # 1. P2-1: Offline terminal query replies (DA1 + CPR + DECRQM + OSC 10) with ZERO clients attached.
    offline_probe = (
        "import sys, tty, os, select, time\n"
        "tty.setraw(0)\n"
        "sys.stdout.buffer.write(b'\\x1b[?2004h\\x1b[3;7H\\x1b[c\\x1b[6n\\x1b[?2004$p\\x1b]10;?\\x1b\\\\')\n"
        "sys.stdout.buffer.flush()\n"
        "out = b''\n"
        "end = time.time() + 3\n"
        "while time.time() < end:\n"
        "    r, _, _ = select.select([0], [], [], 0.2)\n"
        "    if r: out += os.read(0, 4096)\n"
        "    if b'rgb:' in out: break\n"
        "sys.stdout.buffer.write(b'OFFLINE_REPLIES=' + repr(out).encode() + b'\\r\\n')\n"
        "sys.stdout.buffer.flush()\n"
        "time.sleep(30)\n"
    )
    p = run(["spawn", "--state-dir", STATE, "--exec", sys.executable, "--arg", "-c", "--arg", offline_probe, "--rows", "24", "--cols", "80"])
    sid1 = json.loads(p.stdout)["sessionID"]

    captured = ""
    for _ in range(40):
        cap = run(["capture", sid1, "--state-dir", STATE]).stdout
        if "OFFLINE_REPLIES=" in cap:
            captured = cap
            break
        time.sleep(0.15)
    assert "OFFLINE_REPLIES=" in captured, ("offline queries did not receive replies", captured)
    assert "?62;22;52c" in captured, ("missing DA1 reply", captured)
    assert "[3;7R" in captured, ("missing CPR cursor reply", captured)
    assert "?2004;1$y" in captured, ("missing DECRQM reply", captured)
    assert "rgb:" in captured, ("missing OSC 10 reply", captured)
    print("P2-1 offline VT query replies ok")

    # 2. P2-1: `send` + `capture` + disk snapshot persistence + `--restore` across daemon restart.
    p2 = run(["spawn", "--state-dir", STATE, "--exec", "/bin/sh", "--arg", "-i", "--rows", "10", "--cols", "60"])
    sid2 = json.loads(p2.stdout)["sessionID"]
    time.sleep(0.3)
    run(["send", sid2, "echo SNAPSHOT_MARKER_9911", "--enter", "--state-dir", STATE])
    for _ in range(30):
        c2 = run(["capture", sid2, "--scrollback", "--state-dir", STATE]).stdout
        if "SNAPSHOT_MARKER_9911" in c2:
            break
        time.sleep(0.1)
    assert "SNAPSHOT_MARKER_9911" in c2, c2

    stop_server(srv1, lg1, STATE)
    snap_file = os.path.join(STATE, "server", "snapshots", f"{sid2.lower()}.snap")
    assert os.path.exists(snap_file), f"missing .snap file at {snap_file}"
    print("P2-1 disk snapshot (.snap) written on shutdown ok")

    srv2, lg2 = start_server(STATE)
    # Ghost session snapshot can be captured directly after server restart!
    ghost_cap = run(["capture", sid2, "--scrollback", "--state-dir", STATE]).stdout
    assert "SNAPSHOT_MARKER_9911" in ghost_cap, ("ghost capture missing history", ghost_cap)
    # Spawning with --replaces seeds the new session's VT with restored history + divider!
    p3 = run(["spawn", "--state-dir", STATE, "--exec", "/bin/sh", "--arg", "-i", "--replaces", sid2, "--rows", "10", "--cols", "60"])
    sid3 = json.loads(p3.stdout)["sessionID"]
    restored_cap = run(["capture", sid3, "--scrollback", "--state-dir", STATE]).stdout
    assert "SNAPSHOT_MARKER_9911" in restored_cap and "Session restored" in restored_cap, restored_cap
    print("P2-1 --restore screen history seeding across restart ok")

    # 3. P2-2: Server Layout Single Source of Truth + broadcast + persistence across restart.
    ws_id = str(uuid.uuid4()).upper()
    tab_id = str(uuid.uuid4()).upper()
    pane_id = str(uuid.uuid4()).upper()
    gui1 = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    gui1.connect(sock_path)
    send_frame(gui1, 0x01, json.dumps({
        "protocolVersion": 1, "clientVersion": "p2-it", "pid": os.getpid(), "uid": os.getuid(), "client": "gui"
    }).encode())
    ft, _ = recv_frame(gui1)
    assert ft == 0x02

    gui2 = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    gui2.connect(sock_path)
    send_frame(gui2, 0x01, json.dumps({
        "protocolVersion": 1, "clientVersion": "p2-it", "pid": os.getpid(), "uid": os.getuid(), "client": "gui"
    }).encode())
    ft2, _ = recv_frame(gui2)
    assert ft2 == 0x02

    initial_snap = {
        "version": 1, "revision": 0, "updatedAt": 0, "updatedByClientID": "gui-1",
        "selectedWorkspaceID": ws_id,
        "workspaces": [{
            "id": ws_id, "kind": "localTerminal", "name": "Demo",
            "isPinned": False, "isArchived": False, "isBuiltInDefaultTerminal": False,
            "worktreeStates": [{
                "worktreePath": "/tmp", "selectedTabID": tab_id,
                "tabs": [{
                    "id": tab_id, "title": "Initial", "isManuallyNamed": False, "kind": "terminal",
                    "layout": {"pane": {"_0": pane_id}},
                    "panes": [{"id": pane_id, "sessionID": sid3, "workingDirectory": "/tmp"}],
                    "focusedPaneID": pane_id
                }]
            }]
        }]
    }
    send_frame(gui1, 0x62, json.dumps({
        "clientID": "gui-1",
        "mutation": {"replaceSnapshot": {"_0": initial_snap}}
    }).encode())
    ft_rep, body_rep = recv_frame(gui1)
    assert ft_rep == 0x61, ft_rep
    assert json.loads(body_rep)["revision"] == 1

    # gui2 must immediately receive the broadcast LAYOUT_STATE frame!
    gui2.settimeout(3.0)
    ft_bcast, body_bcast = recv_frame(gui2)
    assert ft_bcast == 0x61, ft_bcast
    assert json.loads(body_bcast)["revision"] == 1

    # Mutate via CLI (`layout rename-tab`) and verify gui1 receives revision 2 broadcast!
    run(["layout", "rename-tab", "RenamedByCLI", "--workspace", ws_id, "--worktree", "/tmp", "--tab", tab_id, "--state-dir", STATE])
    gui1.settimeout(3.0)
    ft_cli_bcast, body_cli_bcast = recv_frame(gui1)
    assert ft_cli_bcast == 0x61, ft_cli_bcast
    bcast_json = json.loads(body_cli_bcast)
    assert bcast_json["revision"] == 2
    assert bcast_json["workspaces"][0]["worktreeStates"][0]["tabs"][0]["title"] == "RenamedByCLI"
    print("P2-2 server layout SSOT + multi-client real-time broadcast ok")

    # 4. P2-4: `open` request broadcast from CLI to connected GUI client!
    run(["open", "https://example.com/treemux", "--state-dir", STATE])
    ft_open, body_open = recv_frame(gui1)
    assert ft_open == 0x74, ft_open
    open_json = json.loads(body_open)
    assert open_json["kind"] == "url" and open_json["target"] == "https://example.com/treemux"
    gui1.close()
    gui2.close()
    print("P2-4 open request broadcast ok")

    # 5. P2-4: `cp` atomic chunked upload + download + SHA-256 + permissions over DaemonProtocol!
    src_file = os.path.join(STATE, "upload-src.bin")
    dst_remote = os.path.join(STATE, "remote-dst.bin")
    dst_download = os.path.join(STATE, "download-dst.bin")
    payload = os.urandom(180 * 1024)  # multi-chunk (> 64 KiB)
    with open(src_file, "wb") as f:
        f.write(payload)
    os.chmod(src_file, 0o750)
    expected_sha = hashlib.sha256(payload).hexdigest()

    up_out = json.loads(run(["cp", src_file, dst_remote, "--socket", sock_path]).stdout)
    assert up_out["ok"] is True and up_out["sha256"] == expected_sha, up_out
    assert (os.stat(dst_remote).st_mode & 0o777) == 0o750

    dn_out = json.loads(run(["cp", f"dummy:{dst_remote}", dst_download, "--socket", sock_path]).stdout)
    assert dn_out["ok"] is True and dn_out["sha256"] == expected_sha, dn_out
    assert open(dst_download, "rb").read() == payload
    print("P2-4 atomic cp upload/download + SHA-256 + permissions ok")

    # 6. P2-4: `forward` TCP port forwarding over DaemonProtocol!
    echo_srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    echo_srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    echo_srv.bind(("127.0.0.1", 0))
    echo_port = echo_srv.getsockname()[1]
    echo_srv.listen(4)

    def echo_loop():
        conn, _ = echo_srv.accept()
        data = conn.recv(1024)
        conn.sendall(b"ECHO:" + data)
        conn.close()
        echo_srv.close()

    t = threading.Thread(target=echo_loop, daemon=True)
    t.start()

    # Find an unused local port for `forward`.
    probe_s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    probe_s.bind(("127.0.0.1", 0))
    fwd_port = probe_s.getsockname()[1]
    probe_s.close()

    fwd_proc = subprocess.Popen(
        [HELPER, "forward", f"{fwd_port}:127.0.0.1:{echo_port}", "--socket", sock_path],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    )
    try:
        time.sleep(0.4)
        cli = socket.create_connection(("127.0.0.1", fwd_port), timeout=5)
        cli.sendall(b"TREEMUX_FWD_OK")
        reply = cli.recv(1024)
        cli.close()
        assert reply == b"ECHO:TREEMUX_FWD_OK", reply
        print("P2-4 TCP port forward over DaemonProtocol ok")
    finally:
        fwd_proc.terminate()
        fwd_proc.wait(timeout=5)

    # Verify layout survived restart!
    stop_server(srv2, lg2, STATE)
    srv3, lg3 = start_server(STATE)
    persisted_layout = json.loads(run(["layout", "get", "--state-dir", STATE]).stdout)
    assert persisted_layout["revision"] == 2
    assert persisted_layout["workspaces"][0]["worktreeStates"][0]["tabs"][0]["title"] == "RenamedByCLI"
    stop_server(srv3, lg3, STATE)
    print("P2-2 server layout persisted across restart ok")

    print("ALL P2 INTEGRATION TESTS PASSED")
finally:
    shutil.rmtree(STATE, ignore_errors=True)
