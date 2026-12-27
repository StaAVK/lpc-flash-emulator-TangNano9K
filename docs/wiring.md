# Wiring

The emulator needs **8 wires**: the 6 signals of an LPC cycle, reset and ground. No level shifters, no soldering on the
Tang Nano 9K. The motherboard end is a PLCC32 plug adapter in the BIOS socket, in place of the chip.

> **Resistors:** the emulator also works without them, but 22-33 Ohm are recommended in series with LCLK and with each of
> the four LAD wires, see [section 2](#2-resistors).

## Before you connect

**Check which chip the motherboard has.** Different BIOS chips use the same PLCC32 socket, and one kind can destroy the
Tang Nano 9K. Read the marking on the original chip:

| Kind of chip | Examples | Safe to connect? | Can the emulator replace it? |
|---|---|---|---|
| LPC, 3.3 V | SST49LF020, SST49LF040, W39V040A | yes | yes; which chips have been tested: [section 4](#4-what-has-been-tested) |
| LPC and FWH in one chip, 3.3 V | SST49LF004B, Pm49FL004 | yes | only if the motherboard uses LPC; not tested |
| FWH (firmware hub), 3.3 V, common with Intel chipsets | SST49LF002A, SST49LF004A, W39V040FA, 82802AB, M50FW040 | yes | no: same pins, another protocol. The motherboard does not start |
| Parallel, 5 V, older motherboards | SST39SF020, W49F002U | **no, never connect:** the FPGA pins take 3.75 V at most | no |

If your chip is not in the table, find its datasheet: it must say "LPC" and 3.3 V (3.0-3.6 V).

The BIOS image must not be larger than 512 KB. Keep the original chip: with it back in the socket the motherboard works
as before.

## 1. Connections

| LPC signal | PLCC32 pin (SST49LF040) | Tang Nano 9K pin | Position on header J5 |
|---|---|---|---|
| LCLK | 31 | 29 | 9 |
| LRESET# (RST#) | 2 | 30 | 10 |
| LAD0 | 13 | 33 | 11 |
| LAD1 | 14 | 34 | 12 |
| LAD2 | 15 | 40 | 13 |
| LAD3 | 17 | 35 | 14 |
| LFRAME# | 23 | 41 | 15 |
| GND | 16 | GND | J6, position 23 |

<img src="images/plcc32-wiring.svg" width="690" alt="The PLCC32 socket seen from above, with the Tang Nano 9K pin for each wire">

- The picture shows the socket on the motherboard from above. The bevelled corner tells how it is turned: it is between
  pins 4 and 5. Do not turn the plug the wrong way round: the GND wire would be on +3.3 V.
- **Do not connect VDD** (PLCC32 pins 25 and 32). The Tang Nano 9K is powered over USB; the grounds must be common, the
  supplies must not.
- Keep the wires as short as you can.

## 2. Resistors

**Recommended: 22-33 Ohm in series with LCLK and with each LAD wire** (5 resistors), at the PLCC32 end. The emulator
works without them too, but the resistors make the signals on the wires cleaner. Do not use much more: with 100 Ohm the
motherboard may not start.

## 3. Electrical limits

| | Limit |
|---|---|
| Voltage on the signal wires | 3.3 V signals; never more than 3.75 V |
| LCLK | 33 MHz at most, as in the LPC specification. With a faster clock the emulator loses clock pulses |
| Supply | the motherboard and the Tang Nano 9K each have their own; only GND is common |

One property of the emulator may also matter to the chipset: a read gets up to 5 wait states. The LPC specification
allows them, but a real flash chip does not use them. If the chipset does not accept them, the motherboard does not
start.

## 4. What has been tested

A chip that is safe to connect is not yet a chip the emulator has been tested in place of. The emulator always looks
like an SST49LF040 to the motherboard (manufacturer `BF`, device `51`), whatever chip it replaces.

| Motherboard | Chipset | Original chip |
|---|---|---|
| ASUS A7V8X-X | VIA KT400 | SST49LF020 |
| ASUS A7N8X-E Deluxe | NVIDIA nForce2 | SST49LF040 |
