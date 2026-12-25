#!/usr/bin/env python3
"""Every recursive path of the Roc binding on a small stack (spec §7,
limits.depth.stack-documented and limits.depth.small-stack-tested).

Roc has no threads and `roc test` can't set a stack size, so this builds
roc/stack-test (optimised, as applications are) and runs each of its paths in
a process whose main thread has the stack that roc/README.md ("Limits")
documents for a depth: 2 MiB for the default depth, 8 MiB for the deepest one
the binding supports.

    python3 roc/scripts/small_stack.py
"""
import resource
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MIB = 1024 * 1024
# (depth, stack in bytes): the default depth, and Value.max_supported_depth.
SIZES = [(256, 2 * MIB), (1024, 8 * MIB)]


def with_stack(program: Path, size: int) -> tuple[Path, int | None]:
    """`program` with a main thread of `size` bytes of stack, and the limit to
    start it with: Linux takes the limit of the process. Roc's linker writes
    64 MiB into a macOS program, which overrides the limit, so there it is a
    copy with another size in its LC_MAIN command, signed again."""
    if sys.platform != "darwin":
        return program, size
    data = bytearray(program.read_bytes())
    commands, at = struct.unpack_from("<I", data, 16)[0], 32
    for _ in range(commands):
        command, length = struct.unpack_from("<II", data, at)
        if command == 0x80000028:  # LC_MAIN: entryoff, stacksize
            struct.pack_into("<Q", data, at + 16, size)
        at += length
    copy = program.with_name(f"{program.name}-{size}")
    copy.write_bytes(data)
    shutil.copymode(program, copy)
    subprocess.run(["codesign", "--sign", "-", "--force", str(copy)], check=True, capture_output=True)
    return copy, None


def run(program: Path, limit: int | None, *args: str) -> str:
    """What the program prints, or how it died."""

    def set_limit() -> None:
        if limit is not None:
            resource.setrlimit(resource.RLIMIT_STACK, (limit, resource.getrlimit(resource.RLIMIT_STACK)[1]))

    done = subprocess.run([str(program), *args], preexec_fn=set_limit, capture_output=True, encoding="utf-8")
    return done.stdout.strip() or f"no output, exit status {done.returncode}: a stack overflow?"


with tempfile.TemporaryDirectory() as folder:
    program = Path(folder) / "stack-test"
    subprocess.run(["roc", "build", "--opt=speed", f"--output={program}", "main.roc"], cwd=ROOT / "roc" / "stack-test", check=True, stdout=subprocess.DEVNULL)
    paths = run(program, None).split()
    if not paths:
        sys.exit("the program names no paths")
    # The size has to take effect, or everything below passes on any stack.
    small, limit = with_stack(program, 256 * 1024)
    if run(small, limit, paths[0], "1024").startswith("ok"):
        sys.exit(f"{paths[0]} takes 1024 levels in 256 KiB: the stack size doesn't apply here, or lower the documented ones")
    failed = 0
    for depth, size in SIZES:
        sized, limit = with_stack(program, size)
        for path in paths:
            output = run(sized, limit, path, str(depth))
            if output != f"ok {path} {depth}":
                failed += 1
                print(f"{path} at depth {depth} with {size // MIB} MiB: {output}")
        print(f"{len(paths)} paths at depth {depth} with a stack of {size // MIB} MiB")
    sys.exit(1 if failed else 0)
