#!/usr/bin/env python3
"""Target-PID precise LLDB passphrase capture helper for multi-client macOS WeChat.

Replaces AttachToProcessWithName("WeChat") + global `pkill -TERM -x WeChat` with
explicit PID binding so a second running WeChat instance is never terminated or
confused with the target account.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
from typing import Optional


def verify_pid_executable(pid: int, expected_executable: str, command_line: Optional[str] = None) -> None:
    """Ensure `pid` actually executes `expected_executable` before attaching."""
    if pid <= 0:
        raise ValueError("PID 必须为正整数。")
    expected = os.path.realpath(expected_executable)
    if command_line is None:
        proc = subprocess.run(
            ["/bin/ps", "-p", str(pid), "-o", "command="],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0 or not proc.stdout.strip():
            raise ValueError(f"未找到目标进程 PID={pid}。")
        command_line = proc.stdout.strip()
    actual_exe = command_line.split(" ", 1)[0]
    if os.path.realpath(actual_exe) != expected and not command_line.startswith(expected):
        raise ValueError(
            f"目标 PID={pid} 的可执行路径与预期不符，已拒绝附加（防止误抓其他微信客户端密钥）。"
        )


def _save_passphrase(path: str, passphrase: bytes, pid: int, bundle_id: str, executable: str) -> None:
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    fd = os.open(path, flags, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(
                {
                    "passphrase": passphrase.hex(),
                    "pid": pid,
                    "bundle_id": bundle_id,
                    "executable": os.path.realpath(executable),
                },
                fh,
            )
    except Exception:
        try:
            os.close(fd)
        except OSError:
            pass
        raise
    os.chmod(path, 0o600)


def capture_by_pid(pid: int, expected_executable: str, bundle_id: str, output: str, timeout: int) -> int:
    try:
        verify_pid_executable(pid, expected_executable)
    except ValueError as exc:
        print(str(exc), file=sys.stderr, flush=True)
        return 3

    import lldb  # type: ignore  # imported lazily so verification stays unit-testable

    debugger = lldb.SBDebugger.Create()
    debugger.SetAsync(False)
    target = debugger.CreateTarget("")
    listener = debugger.GetListener()
    error = lldb.SBError()
    process = target.AttachToProcessWithID(listener, pid, error)
    if not error.Success() or not process or not process.IsValid():
        print(f"无法附加到目标 PID={pid}：{error.GetCString() or 'unknown'}", file=sys.stderr, flush=True)
        return 2

    for setting in (
        "settings set target.preload-symbols false",
        "process handle SIGSTOP -s false -p true -n false",
        "process handle SIGPIPE -s false -p true -n false",
    ):
        result = lldb.SBCommandReturnObject()
        debugger.GetCommandInterpreter().HandleCommand(setting, result)

    breakpoint = target.BreakpointCreateByName("CCKeyDerivationPBKDF")
    if not breakpoint.IsValid():
        print("无法创建 CCKeyDerivationPBKDF 断点。", file=sys.stderr, flush=True)
        process.Detach()
        return 4

    deadline = time.time() + timeout
    skipped = {}
    while time.time() < deadline and process.IsValid():
        if process.Continue().Fail():
            time.sleep(0.05)
        state = process.GetState()
        if state in (lldb.eStateExited, lldb.eStateDetached, lldb.eStateCrashed):
            break

        stopped_thread = None
        bp_thread = None
        for idx in range(process.GetNumThreads()):
            thread = process.GetThreadAtIndex(idx)
            reason = thread.GetStopReason()
            if reason == lldb.eStopReasonBreakpoint:
                name = thread.GetFrameAtIndex(0).GetFunctionName() or ""
                if "CCKeyDerivationPBKDF" in name:
                    bp_thread = thread
                    break
            if stopped_thread is None and reason not in (lldb.eStopReasonNone, lldb.eStopReasonInvalid):
                stopped_thread = thread

        if bp_thread is not None:
            frame = bp_thread.GetFrameAtIndex(0)
            ptr = frame.FindRegister("x1").GetValueAsUnsigned()
            length = frame.FindRegister("x2").GetValueAsUnsigned()
            salt_len = frame.FindRegister("x4").GetValueAsUnsigned()
            rounds = frame.FindRegister("x6").GetValueAsUnsigned()
            if length == 32 and salt_len == 16 and rounds in (256000, 64000, 4000):
                mem_err = lldb.SBError()
                data = process.ReadMemory(ptr, 32, mem_err)
                if mem_err.Success() and len(data) == 32:
                    _save_passphrase(output, data, pid, bundle_id, expected_executable)
                    process.Detach()
                    print(f"已从目标 PID={pid} ({bundle_id}) 捕获密钥材料。", flush=True)
                    return 0
            continue

        if stopped_thread is not None:
            frame = stopped_thread.GetFrameAtIndex(0)
            pc = frame.GetPC()
            key = (pc, stopped_thread.GetStopReason())
            skipped[key] = skipped.get(key, 0) + 1
            mem_err = lldb.SBError()
            insn = process.ReadMemory(pc, 4, mem_err)
            traps = (b"\x00\x00 \xd4", b"\x20\x00 \xd4", b"\x00\x00@\xd4")
            if (mem_err.Success() and insn in traps) or skipped[key] >= 3:
                frame.SetPC(pc + 4)

    try:
        process.Detach()
    except Exception:
        pass
    print(f"等待目标 PID={pid} 打开数据库超时。", file=sys.stderr, flush=True)
    return 5


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pid", type=int, required=True)
    parser.add_argument("--executable", required=True)
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--timeout", type=int, default=180)
    args = parser.parse_args()
    return capture_by_pid(args.pid, args.executable, args.bundle_id, args.output, args.timeout)


if __name__ == "__main__":
    sys.exit(main())
