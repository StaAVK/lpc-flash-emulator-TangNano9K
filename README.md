# LPC flash emulator for the Sipeed Tang Nano 9K

An emulator of LPC flash chips, the BIOS chips of many older motherboards. It is made to be as simple and cheap as
possible: a Tang Nano 9K, which is an inexpensive and widely available FPGA board, a PLCC32 plug and 8 wires. No level
shifters, no extra modules, no soldering on the board.

```
 PC (Windows) ── USB ── Tang Nano 9K ── 8 wires ── PLCC32 plug ── BIOS socket of the motherboard
```

## What it does

- **USB:** writes a BIOS image from the PC into the emulator and reads it back.
- **LPC:** the motherboard reads, erases and programs the image as in a real SST49LF040 (512 KB, 3.3 V).
- **POST codes:** shows the codes the motherboard sends to port 80h, and also resets and flash operations.
- **Scripts:** the PC program has [JSON output](docs/json.md) and exit codes.

## Limitations

- **3.3 V LPC chips only.** Parallel 5 V chips fit the same socket and **can destroy the Tang Nano 9K**. FWH chips,
  common with Intel chipsets, use another protocol: the motherboard does not start.
- The image and the log are kept in the emulator only while the Tang Nano 9K has power. Load the image again after each
  power-on.
- The emulator adds wait states to the reads. The LPC specification allows this, but a chipset that does not accept them
  will not start.
- POST codes are seen only if the chipset sends them to the LPC bus. Some send only the first ones, or none.
- It has been tested with two motherboards, ASUS A7V8X-X and ASUS A7N8X-E Deluxe: [what has been
  tested](docs/wiring.md#4-what-has-been-tested).

## What you need

- A Tang Nano 9K and a USB cable that carries data.
- A PLCC32 plug adapter for the BIOS socket and 8 short wires. Recommended: five resistors of 22-33 Ohm.
- A PC with 64-bit Windows.
- The [Gowin Programmer](https://www.gowinsemi.com/en/support/download_eda/), free, to write the emulator to the board.
  The whole Gowin EDA is not needed.
- A BIOS image for your motherboard, 512 KB or smaller. This project does not contain any.

## Quick start

1. **Check the BIOS chip of the motherboard** with the table in [Before you connect](docs/wiring.md#before-you-connect).
   Do not skip this: the wrong kind of chip means 5 V on the FPGA pins.

2. **Download the [latest release](../../releases/latest).** There is nothing to build:

   - `lpcflashemu.exe` is the PC program. It needs no installation.
   - `top_lpc.fs` is the design that turns the FPGA into the emulator.

3. **Write `top_lpc.fs` to the Tang Nano 9K** with the Gowin Programmer: [docs/flashing.md](docs/flashing.md). This is
   done once: the design stays in the board without power.

4. **Connect the wires** as shown in [docs/wiring.md](docs/wiring.md), with the motherboard unplugged from the mains and
   the Tang Nano 9K disconnected from USB. Keep the original chip: with it back in the socket the motherboard works as
   before.

5. **Load the BIOS.** Connect the Tang Nano 9K to the PC and run this in the folder with `lpcflashemu.exe`:

   ```
   > .\lpcflashemu load bios.bin
   Loaded 524288 bytes, checked. The emulator answers the motherboard.
   ```

6. **Switch the motherboard on.** `.\lpcflashemu status` shows its state, `.\lpcflashemu log` the POST codes.

To try another image, switch the motherboard off, run `load` again and switch it on. If something does not work, look at
the LEDs.

## LEDs on the board

The LEDs are in a row between the USB connector and the FPGA. LED1 is the one that blinks all the time; count from it.

| LED | Meaning | If it is not so |
|---|---|---|
| LED1 | blinks: the emulator is running | no power, or another design is in the FPGA: [docs/flashing.md](docs/flashing.md) |
| LED2 | lit: the emulator answers the motherboard | load an image: `lpcflashemu load` |
| LED3 | lit: LCLK is running, the motherboard is on | check the LCLK and GND wires |
| LED4 | lit or flashing: cycles on the LPC bus | with LED3 lit and the motherboard just switched on: check the LFRAME# wire |
| LED5 | lit: the motherboard programs or erases the flash | |
| LED6 | flashes: a command from the PC | |

## Documentation

| Document | Contents |
|---|---|
| [docs/wiring.md](docs/wiring.md) | Which chips are supported, the wires, electrical limits, tested hardware |
| [docs/flashing.md](docs/flashing.md) | Writing the FPGA design to the Tang Nano 9K |
| [docs/cli.md](docs/cli.md) | The PC program `lpcflashemu`: commands, options, exit codes |
| [docs/json.md](docs/json.md) | The JSON output of `lpcflashemu`, for scripts and programs |

## License

[MIT](LICENSE)
