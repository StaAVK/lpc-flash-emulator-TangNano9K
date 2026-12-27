"""Tests the whole emulator on the board without a motherboard, with the top_lpc_selftest design.

Usage: python tools/lpc_selftest.py COM7 [--rounds 3]     Needs pyserial.

In every round a random image is loaded and read back over the UART. Then the motherboard inside the FPGA reads it
over LPC (in order and at random) and does flash operations, first alone and then while the PC reads and rewrites the
image. The sums of what it has read must match the image. Exit code 0 = no errors.
"""
import argparse
import random
import sys
import time

import serial

BAUD = 3_000_000
IMAGE_SIZE = 512 * 1024
REPLY, IO_ONLY, SELF_TEST = 0x01, 0x04, 0x80  # bits of the mode register
SECTOR = 0x20000
MASK = 0xFFFFFFFF


class Emulator:
    """Sends commands to the emulator and checks the answers. Any problem is an exception: the test ends."""

    BLOCK = 0x8000

    def __init__(self, port: str):
        self.serial = serial.Serial(port, BAUD, timeout=1)
        if hasattr(self.serial, "set_buffer_size"):
            self.serial.set_buffer_size(rx_size=1 << 20, tx_size=1 << 20)
        time.sleep(0.1)  # the FPGA drops a command that another program has left unfinished
        self.serial.reset_input_buffer()
        if self.ask(b"P", 1) != b"\xA5":
            raise OSError("wrong answer to PING")

    def ask(self, command: bytes, size: int) -> bytes:
        self.serial.write(command)
        answer = self.serial.read(size)
        if len(answer) != size:
            raise OSError(f"command {command[:6].hex()}: {len(answer)} answer bytes instead of {size}")
        return answer

    def write(self, address: int, data: bytes) -> None:
        for start in range(0, len(data), self.BLOCK):
            part = data[start:start + self.BLOCK]
            head = b"W" + (address + start).to_bytes(3, "big") + len(part).to_bytes(2, "big")
            if self.ask(head + part, 1) != b"\x06":
                raise OSError(f"write at {address + start:05X} was refused")

    def read(self, address: int, size: int) -> bytes:
        data = bytearray()
        while len(data) < size:
            part = min(self.BLOCK, size - len(data))
            data += self.ask(b"R" + (address + len(data)).to_bytes(3, "big") + part.to_bytes(2, "big"), part)
        return bytes(data)

    def set_mode(self, mode: int) -> None:
        if self.ask(bytes((ord("M"), mode)), 1) != b"\x06":
            raise OSError("the mode was refused")

    def log_count(self) -> int:
        return int.from_bytes(self.ask(b"G", 6)[1:3], "big")

    def late_reads(self) -> int:
        return self.ask(b"G", 6)[5]

    def flash_operations(self) -> int:
        return int.from_bytes(self.ask(b"F", 4)[1:3], "big")

    def log_data(self, first: int, count: int) -> bytes:
        request = b"".join(b"L" + ((first + k) % 512).to_bytes(2, "big") for k in range(count))
        return self.ask(request, 8 * count)[4::8]


def random_order() -> list[int]:
    order, value = [], 1
    for _ in range(IMAGE_SIZE):
        order.append(value)
        bit = (value >> 18 ^ value >> 17 ^ value >> 16 ^ value >> 13) & 1
        value = (value << 1 | bit) & (IMAGE_SIZE - 1)
    return order


def sums(data) -> tuple[int, int]:
    a = b = 0
    for byte in data:
        a += byte
        b += a
    return a & MASK, b & MASK


def after_flash(image: bytes) -> bytes:
    sector = bytes((7 * i + 3) & 0xFF for i in range(256)) + b"\xFF" * (4096 - 256)
    return image[:SECTOR] + sector + image[SECTOR + 4096:]


def run(emulator: Emulator, image: bytes, order: list[int], traffic: bool) -> list[str]:
    problems = []
    emulator.set_mode(REPLY | IO_ONLY)
    before = emulator.log_count()
    operations = emulator.flash_operations()
    emulator.set_mode(REPLY | IO_ONLY | SELF_TEST)
    wanted = 1 + 1 + 19  # log entries: the erase, the run of byte programs and the report
    start = time.perf_counter()
    moved = 0
    while (emulator.log_count() - before) % 65536 < wanted:
        if time.perf_counter() - start > 20:
            return ["the self-test did not finish"]
        if traffic:  # rewrite the same bytes, but not in the sector that is being erased
            address = random.choice([a for a in range(0, IMAGE_SIZE, 8192) if a != SECTOR]) + random.randrange(64)
            size = random.randrange(1, 4000)
            emulator.write(address, image[address:address + size])
            if emulator.read(address, size) != image[address:address + size]:
                problems.append(f"the PC read wrong data at {address:05X}")
            moved += 2 * size
        else:
            time.sleep(0.05)
    seconds = time.perf_counter() - start
    report = emulator.log_data(before + wanted - 19, 19)
    numbers = [int.from_bytes(report[k:k + 4], "big") for k in range(3, 19, 4)]
    if report[0]:
        problems.append(f"{report[0]} bad LPC cycles")
    if report[2]:
        problems.append("bus conflict on LAD")
    if tuple(numbers[:2]) != sums(image):
        problems.append("ascending read: wrong data")
    if tuple(numbers[2:]) != sums(image[a] for a in order):
        problems.append("random read: wrong data")
    late = emulator.late_reads()
    if late:
        problems.append(f"{late} late reads")
    if (emulator.flash_operations() - operations) % 65536 != 257:
        problems.append("wrong number of flash operations")
    if emulator.read(0, IMAGE_SIZE) != after_flash(image):
        problems.append("the image after the flash operations is wrong")
    print(f"  {'with PC traffic' if traffic else 'alone          '}: "
          f"{'; '.join(problems) if problems else 'OK'}. SYNC at most {report[1]} of 8 clocks, "
          f"{seconds:.1f} s" + (f", the PC moved {moved // 1024} KB" if traffic else ""))
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(description="Emulator self-test")
    parser.add_argument("port")
    parser.add_argument("--rounds", type=int, default=3)
    args = parser.parse_args()
    emulator = Emulator(args.port)
    order = random_order()
    failed = False
    for number in range(1, args.rounds + 1):
        image = random.randbytes(IMAGE_SIZE)
        start = time.perf_counter()
        emulator.write(0, image)
        middle = time.perf_counter()
        same = emulator.read(0, IMAGE_SIZE) == image
        print(f"Round {number}: image written in {middle - start:.2f} s, read in {time.perf_counter() - middle:.2f} s"
              f"{'' if same else ' - READ BACK WRONG'}")
        failed |= not same
        failed |= bool(run(emulator, image, order, traffic=False))
        emulator.write(SECTOR, image[SECTOR:SECTOR + 4096])
        failed |= bool(run(emulator, image, order, traffic=True))
    emulator.set_mode(0)
    print("FAIL" if failed else "PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
