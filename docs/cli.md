# lpcflashemu, the PC program

`lpcflashemu` is the command-line program for working with the hardware: the emulator in the FPGA of the Tang Nano 9K.

## 1. Running it

- Download `lpcflashemu.exe` from the [latest release](../../../releases/latest). It is a single file for 64-bit Windows
  that needs no installation and no .NET, so you can copy it anywhere. To build it yourself, see [section 4](#4-building).
- It finds the board by itself: it asks every serial port with the USB ID `0403:6010` whether an emulator answers. Other
  devices with this chip get the question too; `--port` avoids that.

## 2. Typical use

The first start, wiring included, is in the [Quick start](../README.md#quick-start). After that a session looks like
this:

```
> lpcflashemu load bios.bin
Loaded 524288 bytes, checked. The emulator answers the motherboard.

> lpcflashemu log
reset
POST CF CF

> lpcflashemu save changed.bin
Saved 524288 bytes to changed.bin.
```

## 3. Commands

| Command | What it does |
|---|---|
| `load <file>` | puts a BIOS image into the emulator, reads it back to check it, and starts answering the motherboard. The emulated chip has 512 KB; a smaller file goes to the end of it, where the processor starts, and the rest is filled with `FF` |
| `save <file>` | copies the image from the emulator into a file, for example after the motherboard has changed it. `--force` replaces an existing file |
| `off`, `on` | stop answering the motherboard and only listen; answer again |
| `status` | is an image loaded, has the motherboard changed it, is the motherboard on, the last POST code |
| `log` | the last boot: POST codes, resets, flash operations |
| `log --follow` | new events as they come, until Ctrl+C or `--timeout`. With `--all` every bus cycle; the bus is faster than the log, so most of them are lost and the number of lost ones is shown |
| `wait [code]` | waits for a new POST code, the given one (hexadecimal) or any. Codes that came before the command do not count |

| Option | Meaning |
|---|---|
| `--timeout <s>` | how long `wait` (60 s if not given) or `log --follow` (no limit if not given) may take |
| `--port <name>` | the serial port, for example `COM7`. Needed only when several emulators are connected |
| `--json` | output for programs, see [json.md](json.md) |
| `--help`, `--version` | instead of a command |

| Exit code | Meaning |
|---|---|
| 0 | done |
| 1 | the answer is no: time-out, bad file, no image in the emulator |
| 2 | wrong command line |
| 3 | no connection to the board |

The log keeps the last 512 events. Many boards send fewer than that in one boot, so `log` can be called after the boot.

## 4. Building

Needs the .NET SDK 10 or later. The first build downloads packages from nuget.org.

```
cli\publish.cmd
```

The result is `cli\publish\lpcflashemu.exe` for 64-bit Windows.
