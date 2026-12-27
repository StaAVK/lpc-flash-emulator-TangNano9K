## 1. What you need

- A Tang Nano 9K and a USB cable that carries data. The programming adapter is already on the board.
- `top_lpc.fs`, the design, from the [latest release](../../../releases/latest).
- The Gowin Programmer for Windows, free, from the [download page of
  Gowin](https://www.gowinsemi.com/en/support/download_eda/). It is a separate ZIP file of about 120 MB: you do not need
  the whole Gowin EDA. Unpack it into any folder, there is nothing to install.

Connect only this board. The programmer uses the first FTDI adapter it finds, which may be another one.

**Driver.** At the first connection Windows downloads the FTDI driver by itself: wait until *USB Serial Port (COMx)*
appears in the Device Manager, under *Ports*. If it does not, for example without Internet access, run
`Programmer\driver\GowinUSBCableDriverV4_for_win7+.exe`. The programmer and `lpcflashemu` use the same driver.

## 2. Write the design

Switch the motherboard off and close other programs that use the board, such as `lpcflashemu log --follow`.

1. Start `Programmer\bin\programmer.exe`. In the *Cable Setting* window *Cable* must be **`USB Debugger A`**: the
   programmer normally selects it by itself. The board shows up twice, for example `USB Debugger A/0/4657/null` and
   `USB Debugger A/1/4658/null`. Choose the one with **`/0/`**: it programs the FPGA, the other one is the COM port.
   The last number depends on the USB socket. Press *Save*.
2. Press *Scan Device*, the button with the magnifier. If you have to choose the device, take **GW1NR-9C**.
3. Double-click the *Operation* column of the device and set:

   | Field | Value |
   |---|---|
   | Access Mode | `Embedded Flash Mode` |
   | Operation | `embFlash Erase,Program`. Not the one with *Verify*: [Gowin does not support it on this board](https://www.gowinsemi.com/en/support/devkits_detail/43/) |
   | File name | `top_lpc.fs` |

   Press *Save*.
4. Press *Program/Configure*, the button with the green arrow, and wait for the end, about 15 seconds. Do not disconnect
   the board or close the programmer meanwhile.

This replaces the design that was in the board, for example the demo it came with. A BIOS image in the emulator is lost.

## 3. Check it

Disconnect the USB cable and connect it again. LED1 must blink ([the LEDs](../README.md#leds-on-the-board)), and
`lpcflashemu status` must find the emulator:

```
Port:            COM7
Image:           none, use lpcflashemu load <file>
Emulator:        only listens
```

`lpcflashemu` finds the COM port by itself. Windows assigns its number, so yours may be different.
