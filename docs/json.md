# JSON output of lpcflashemu

With `--json` a command of [lpcflashemu](cli.md) writes one JSON object on one line; `log --follow` writes one object
per line, each as soon as the event is read. Everything goes to the standard output, errors too.

- Check the [exit code](cli.md#3-commands) first. An error of any command is `{"error":"..."}` with the exit code 1,
  2 or 3. `log --follow` may write it after some events, when the connection breaks.
- New fields and new values of `kind` may be added later: ignore those you do not know. The texts in `error` and
  `message` are for people and may change.
- Numbers of bytes, times and counts are JSON numbers. Addresses, ports and data bytes are strings with hexadecimal
  digits in upper case, without a prefix and with a fixed length.
- The output is pure ASCII: other letters, for example in a path, are written as `\uXXXX`.

For example, in PowerShell:

```
$result = lpcflashemu wait CF --timeout 30 --json | ConvertFrom-Json
if ($LASTEXITCODE -eq 0) { "It took $($result.seconds) s" }
```

## load

```
{"loaded":262144,"address":"40000","verified":true,"answering":true}
```

| Field | Type | Meaning |
|---|---|---|
| `loaded` | integer | size of the file in bytes |
| `address` | string, 5 digits | where the file begins in the 512 KB of the chip; `00000` for a full image |
| `verified` | boolean | always `true`: the image has been read back and is right. If it is wrong, the command fails |
| `answering` | boolean | always `true`: the emulator answers the motherboard now |

## save

```
{"saved":524288,"file":"changed.bin"}
```

`saved` (integer) is the size in bytes, always the whole chip. `file` (string) is the name as given in the command.

## on, off

```
{"answering":true}
```

`answering` (boolean) is `true` after `on` and `false` after `off`.

## status

```
{"port":"COM7","image_loaded":true,"image_changed":false,"answering":true,"motherboard":"on","last_post":"CF","wait_states":5,"late_reads":0}
```

| Field | Type | Meaning |
|---|---|---|
| `port` | string | the serial port of the board |
| `image_loaded` | boolean | `lpcflashemu` has loaded an image since the board got power |
| `image_changed` | boolean | the motherboard has programmed or erased the flash since the last load |
| `answering` | boolean | the emulator answers the motherboard; `false` = it only listens |
| `motherboard` | string | `off` (LCLK is not running), `in reset` or `on` |
| `last_post` | string, 2 digits, or `null` | the last POST code in the log; `null` if there is none |
| `wait_states` | integer | the largest number of wait states in one read since the last reset |
| `late_reads` | integer | reads the emulator answered too late since the last reset, 255 = 255 or more. It must be 0 |

## log

```
{"complete":true,"earlier_resets":0,"events":[{"kind":"reset"},{"kind":"post","code":"CF"},{"kind":"flash","operation":"sector erase","address":"FFFF4000"}]}
```

| Field | Type | Meaning |
|---|---|---|
| `complete` | boolean | the log still has the reset this boot began with; `events` then starts with it. `false`: the beginning is lost, or there was no boot |
| `earlier_resets` | integer | resets in the log before this boot; their events are not shown |
| `events` | array of [events](#events) | of the kinds `reset`, `post` and `flash`, the oldest first |

## log --follow

```
{"time":"14:05:31.204","kind":"reset"}
{"time":"14:05:31.267","kind":"post","code":"CF"}
```

Each line is one [event](#events) with one more field, `time` (string, `HH:MM:SS.mmm`): the local time at which the PC
read it, not the exact time on the bus. Without `--all` the kinds are `reset`, `post`, `flash` and `lost`.

## wait

```
{"found":true,"seconds":0.2,"codes":["C1","CF"],"message":"POST CF after 0.2 s"}
{"found":false,"seconds":60,"codes":[],"message":"No POST code FF in 60 s. No codes came."}
```

| Field | Type | Meaning |
|---|---|---|
| `found` | boolean | the code came: exit code 0. `false`: time-out or Ctrl+C, exit code 1 |
| `seconds` | number | how long the command has waited, to 0.1 s |
| `codes` | array of strings, 2 digits | all the codes that came meanwhile, in order. If `found` is `true`, the last one is the one waited for |
| `message` | string | the same for people |

## Events

| `kind` | Other fields | Meaning |
|---|---|---|
| `reset` | | the end of a reset: a boot begins |
| `post` | `code` (string, 2 digits) | a write to port 80h |
| `flash` | `operation` (string), `address` (string, 8 digits) | `byte program`, `sector erase`, `block erase`, `chip erase`, `software ID entry` or `software ID exit`; the address of the last write of the command. Byte programs that follow each other make one event, with the address of the first |
| `lost` | `count` (integer) | only with `--follow`: entries that were overwritten before the PC could read them |

Only with `--follow --all`:

| `kind` | Other fields | Meaning |
|---|---|---|
| `read`, `write` | `address` (string, 8 digits), `answered` (boolean), `data` (string, 2 digits), `late` (boolean) | a memory cycle. `data` is there only if `answered` is `true`; `late` only if the emulator answered too late, then it is `true` and the motherboard got `FF` |
| `io_read` | `port` (string, 4 digits) | an I/O read. The data are not recorded |
| `io_write` | `port` (string, 4 digits), `data` (string, 2 digits) | an I/O write to another port than 80h |
| `aborted` | | a cycle the motherboard has aborted |
| `other` | `type` (integer) | a cycle of another type, for example DMA; its LPC type code, 0-15 |
