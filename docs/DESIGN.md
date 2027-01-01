# WITRN PDC005 on macOS: design

## Why
WITRN's own tool is Windows-only. This one covers the same features as its V1.1 natively on
macOS, and never contacts the network.

## Approach
One Swift core shared by a command-line tool and a SwiftUI app. IOKit HID only, no dependencies.

## Protocol (from the vendor app, the cable's bootloader and live reads)
HID 0716:5105, 64-byte reports, no report ID. Little-endian.

| Byte | Meaning |
|---|---|
| 0-1 | `FF 55` |
| 2-3, 5-7 | timer noise |
| 4 | bit 7 = reply requested |
| 8 | command |
| 9 | payload length (max 52) |
| 10-61 | payload |
| 62 | sum of bytes 8-61 |
| 63 | sum of bytes 0-7 and 8-61 |

Commands used: 3 connect, 4 lock, 5 unlock, 8 erase 1 KB (addr), 9 write (addr, len, data<=40),
10 read small, 11 read block (40-byte replies), 23 reboot. Replies: 2 = ACK, 1 = NAK.
**Never sent: 6** (enables chip read protection).

## Flash map (64 KB at 0x08000000)
| Address | Content | We write? |
|---|---|---|
| 0000-27FF | bootloader + factory info | never |
| 2800-E7FF | firmware (`PDC5` tag at 3010, valid word at 3400) | update only |
| E800 | last charger's PDOs | never |
| EC00 | voltage setting, 12 bytes | voltage only |
| F000 | virtual e-marker, 66 bytes | e-marker only |
| F400 | boot flag: A5 in the top byte with bit 0 clear means stay in the bootloader once. The firmware clears bit 0 when it hands over to the bootloader; the bootloader sets it after 1 s on USB. Restarting sooner skips the firmware, so `pdc005 reboot` waits for it | never |
| F800, F900 | meter calibration + copy | never |
| FC00 | lock marker | never |

The bootloader's erase command has **no lower bound**, so the address limits are ours to enforce.

## Safety rules
1. Every erase/write goes through one writer bound to one scope (firmware, voltage, e-marker); an address outside it throws before a packet is built.
2. Before any write: exactly one cable, the bootloader (not the app) is answering, and its code hash is one we have analysed.
3. Every write and erase is acknowledged; any timeout, NAK or odd packet ends the session. No blind retries.
4. Erase is verified blank; every write is read back and compared.
5. Firmware: full 64 KB backup saved to disk first. The old `PDC5` tag is zeroed before the first erase, because a page that loses power mid-erase can still look startable (found in review). The whole flash is compared with what it should hold, then the valid word is written last, then everything is compared again. Files WITRN didn't publish need explicit permission.
6. Voltage: 3.3-28 V in 20 mV steps; above 20 V needs EPR; EPR or above 3 A needs the e-marker; fixed modes only 5/9/12/15/20/28 V. Anything but 5 V needs explicit confirmation: higher voltages can damage a device, and lower ones still give 5 V at first and whenever the charger has no match.
7. The cable uses its built-in 5 V default if the record's checksum, mode (<= 3) or voltage (<= 28000 mV) is wrong. The mode byte is written last, so an interrupted write leaves 5 V or the new setting. An old record is retired checksum first, then erased. Losing power during that erase pulse can still, very rarely, leave a wrong record (calculated at about 0.04% at most for a wrong voltage above 5 V), so after any failure the tool says the setting is unknown.

## Features matched (Windows app V1.1)
Cable status, serial and version; four voltage modes with V/mV and A/mA entry; EPR and e-marker
switches with the same forcing rules; read/write setting; charger mode list; firmware file check,
update, progress and log; e-marker editor with every field, import, save, read, write, erase and
reset; batch mode. English only.

## How the risky parts were checked
- Simulated-cable tests cut the power at every packet of an update and of a voltage write, including half-finished erases and writes.
- The firmware's own charger-mode selection was run in an emulator for over 120,000 combinations of settings and charger offers. Apart from the 5 V fallback, it never asked a standards-compliant charger for more than the set voltage.
- A separate AI agent reviewed the voltage, flash and batch code before it touched a cable. No human has reviewed it.
