"""Stress test of the Tang Nano 9K USB-UART against the top_uart_echo design.

Usage: python tools/uart_test.py COM7 [--seconds 2] [--rates 921600 2000000 3000000]
Needs pyserial. Exit code 0 = every tested rate passed.
"""
import argparse
import random
import sys
import threading
import time

import serial

RATES = [115200, 460800, 921600, 1000000, 1500000, 2000000, 3000000]  # the index is the selection code


def select_rate(port: serial.Serial, rate: int) -> None:
    """Switch the FPGA, which is at 115200 after 1 s of silence, and then the port to the given rate."""
    port.baudrate = 115200
    time.sleep(1.3)
    port.reset_input_buffer()
    code = bytes([0xC0 + RATES.index(rate)])
    port.write(code)
    answer = port.read(1)
    if answer != code:
        raise RuntimeError(f"rate {rate} not accepted: expected {code.hex()}, got {answer.hex() or 'nothing'}")
    port.baudrate = rate
    time.sleep(0.05)


def echo(port: serial.Serial, data: bytes) -> tuple[bytes, float]:
    """Send the data at full speed while reading the echo; return the echo and the elapsed time."""
    start = time.perf_counter()
    writer = threading.Thread(target=port.write, args=(data,))
    writer.start()
    received = bytearray()
    last = start
    while len(received) < len(data):
        chunk = port.read(min(4096, len(data) - len(received)))
        if not chunk:
            break  # nothing for a whole timeout: bytes were lost
        received += chunk
        last = time.perf_counter()
    writer.join()
    return bytes(received), last - start


def main() -> int:
    parser = argparse.ArgumentParser(description="USB-UART echo test")
    parser.add_argument("port")
    parser.add_argument("--seconds", type=float, default=2, help="transfer time per rate")
    parser.add_argument("--rates", type=int, nargs="+", default=RATES, choices=RATES)
    args = parser.parse_args()

    failed = False
    with serial.Serial(args.port, 115200, timeout=0.5) as port:
        port.set_buffer_size(rx_size=1 << 20, tx_size=1 << 16)
        for rate in args.rates:
            data = random.Random(rate).randbytes(int(rate / 10 * args.seconds))  # 10 bits per byte
            try:
                select_rate(port, rate)
                received, seconds = echo(port, data)
            except (RuntimeError, serial.SerialException) as error:
                print(f"{rate:>8}: FAIL  {error}")
                failed = True
                continue
            if received == data:
                speed = len(data) / seconds / 1000
                print(f"{rate:>8}: OK    {len(data)} bytes, {speed:.1f} KB/s ({speed * 1e6 / rate:.0f}% of the line rate)")
            else:
                first = next((i for i, (a, b) in enumerate(zip(received, data)) if a != b), len(received))
                print(f"{rate:>8}: FAIL  {len(received)} of {len(data)} bytes came back, first error at {first}")
                failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
