"""Tests the PSRAM controller on the Tang Nano 9K with the top_psram_test design.

Usage: python tools/psram_test.py COM7 [--mhz 81] [--passes 3]

1. Sweeps the phase of the memory clock and the capture edge, to find the settings that work and their margin.
2. Tests the whole 4 MB die at the middle of the widest working range: random and sequential reads, byte masks, and
   data retention over a pause.
3. Reports the read latency.
Needs pyserial. Exit code 0 = no errors.
"""
import argparse
import random
import struct
import sys
import time
from dataclasses import dataclass

import serial

WRITE, WRITE_MASKED, CHECK, CHECK_MASKED = range(4)
SEQUENTIAL, HALF, CONFIGURE = 0x04, 0x08, 0x80
WHOLE_DIE = 21  # 2**21 words of 16 bits


@dataclass
class Result:
    errors: int
    slow: int
    timeouts: int
    clocks: int
    lat_min: int
    lat_max: int
    bad_addr: int
    bad_bits: int

    @property
    def ok(self) -> bool:
        return self.errors == 0 and self.timeouts == 0


class Board:
    def __init__(self, port: str):
        self.serial = serial.Serial(port, 115200, timeout=10)
        self.serial.reset_input_buffer()

    def _command(self, flags: int, phase: int = 0, size: int = 0, gap: int = 0, seed: int = 0) -> Result:
        self.serial.write(struct.pack(">BBBBBHB", 0xA5, flags, phase, size, gap, seed, 0x5A))
        reply = self.serial.read(24)
        if len(reply) != 24 or reply[0] != 0x5A:
            raise RuntimeError(f"bad reply from the board: {reply.hex() or 'nothing'}")
        errors, slow, timeouts, clocks, lat_min, lat_max = struct.unpack(">IIIIBB", reply[1:19])
        return Result(errors, slow, timeouts, clocks, lat_min, lat_max,
                      int.from_bytes(reply[19:22], "big"), int.from_bytes(reply[22:24], "big"))

    def configure(self, phase: int, half: int) -> None:
        self._command(CONFIGURE | (HALF if half else 0), phase=phase)

    def run(self, op: int, size: int, seed: int, sequential: bool = False, gap: int = 0) -> Result:
        return self._command(op | (SEQUENTIAL if sequential else 0), size=size, gap=gap, seed=seed)


def widest_range(good: list[bool]) -> tuple[int, int]:
    """Start and length of the longest run of working phases; the phase is circular."""
    if all(good):
        return 0, len(good)
    best = (0, 0)
    for start in range(len(good)):
        length = 0
        while good[(start + length) % len(good)]:
            length += 1
        if length > best[1]:
            best = (start, length)
    return best


def sweep(board: Board, mhz: float) -> tuple[int, int] | None:
    step_ns = 1000 / mhz / 16
    print(f"Phase sweep, one step = 22.5 degrees = {step_ns:.2f} ns (. = works, digit = log10 of the error count)")
    print("              phase  0123456789012345")
    best = (0, 0, 0)
    for half in (0, 1):
        good, marks = [], ""
        for phase in range(16):
            board.configure(phase, half)
            errors = 0
            for seed in (0x0000, 0xA5C3):
                board.run(WRITE, 14, seed)
                errors += board.run(CHECK, 14, seed).errors
            good.append(errors == 0)
            marks += "." if errors == 0 else str(len(str(errors)) - 1)
        start, length = widest_range(good)
        print(f"  capture edge {half}:     {marks}   widest range: {length} steps from {start}")
        if length > best[0]:
            best = (length, (start + (length - 1) // 2) % 16, half)
    if best[0] == 0:
        return None
    print(f"Chosen: phase {best[1]}, capture edge {best[2]}, margin about +-{(best[0] - 1) / 2 * step_ns:.1f} ns")
    return best[1], best[2]


def main() -> int:
    parser = argparse.ArgumentParser(description="PSRAM test")
    parser.add_argument("port")
    parser.add_argument("--mhz", type=float, default=81.0, help="memory clock of the design")
    parser.add_argument("--passes", type=int, default=3, help="full-die passes")
    args = parser.parse_args()
    board = Board(args.port)

    choice = sweep(board, args.mhz)
    if choice is None:
        print("FAIL: no working phase")
        return 1
    board.configure(*choice)

    failed = False
    reads = slow = 0
    lat_min, lat_max = 255, 0

    def check(name: str, result: Result) -> None:
        nonlocal failed, reads, slow, lat_min, lat_max
        reads += 1 << WHOLE_DIE
        slow += result.slow
        lat_min, lat_max = min(lat_min, result.lat_min), max(lat_max, result.lat_max)
        if result.ok:
            print(f"  {name}: OK")
        else:
            failed = True
            print(f"  {name}: FAIL, {result.errors} errors, {result.timeouts} timeouts, "
                  f"first at word {result.bad_addr:06x}, wrong bits {result.bad_bits:04x}")

    print("Whole die, 4 MB:")
    for number in range(args.passes):
        seed = random.randrange(1 << 16)
        board.run(WRITE, WHOLE_DIE, seed)
        check(f"pass {number + 1}, random reads    ", board.run(CHECK, WHOLE_DIE, seed))
        check(f"pass {number + 1}, sequential reads", board.run(CHECK, WHOLE_DIE, seed, sequential=True))
        board.run(WRITE_MASKED, WHOLE_DIE, seed)
        check(f"pass {number + 1}, byte masks      ", board.run(CHECK_MASKED, WHOLE_DIE, seed, gap=20))
    time.sleep(5)
    check("retention after 5 s      ", board.run(CHECK_MASKED, WHOLE_DIE, seed))

    ns = 1000 / args.mhz
    print(f"Read latency: {lat_min}..{lat_max} clocks = {lat_min * ns:.0f}..{lat_max * ns:.0f} ns; "
          f"{slow} of {reads} reads ({100 * slow / reads:.3f}%) collided with a refresh")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
