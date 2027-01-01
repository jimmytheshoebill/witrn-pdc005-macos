# PDC005 for macOS

A native Mac app and command-line tool for **WITRN PDC005** programmable USB-PD trigger cables. Set the
voltage, edit the virtual e-marker, see what a charger offers and update the firmware, without Windows.

<img src="docs/voltage.png" width="440" alt="The app's Voltage pane: mode, voltage, current, EPR and e-marker">

> **This can damage hardware.** A cable set to the wrong voltage can destroy whatever you plug into it, and a failed
> firmware update can ruin the cable. Check the output with a meter before connecting a device. Use it at your own risk.
> This is an unofficial project, not connected with WITRN.

## What has been tested
- Two 170 W cables, both updated from firmware 1.1 to 1.3, with output checked at 5 V and 12 V. Built and run on an Apple silicon Mac with macOS 27; macOS 14 is the minimum it's built for.
- Batch mode and writing e-markers have only been tested against a simulated cable.
- The 140 W version hasn't been tried.

Before writing, the tool checks that the cable's bootloader is one that has been analysed. If yours has a different
one, writing is refused but reading still works.

## Build and install
Needs Xcode or the Swift 6 toolchain. There are no other dependencies.

```sh
scripts/build-app.sh                      # makes dist/PDC005.app and dist/pdc005
mkdir -p ~/Applications ~/.local/bin
cp -R dist/PDC005.app ~/Applications/
cp dist/pdc005 ~/.local/bin/
scripts/test.sh                           # runs every test; no cable needed
```

## Use
Connect the cable's USB-C end to the Mac and keep the other end empty. Connect one cable at a time.

```sh
pdc005 info                               # cable, setting, e-marker and the last charger's modes
pdc005 voltage set 12 --amps 5 --emark    # asks before writing; above 3 A needs the e-marker
pdc005 --help                             # all options
pdc005 backup                             # saves the whole flash
pdc005 firmware update PDC005_1.3.dc5     # backs up, writes and verifies
pdc005 reboot                             # restarts the cable and checks that its firmware starts
```

Backups are saved in `~/witrn-pdc005/backup`. Firmware and e-marker files aren't included here; they are in the
package on [WITRN's PDC005 page](https://www.witrn.com/?p=3346) (in Chinese).

**If a firmware update stops partway:** don't unplug the cable. Run the update again, and replug only if that fails too.

**If a voltage write fails:** the setting is unknown. Don't connect a device; replug the cable and write the setting again.

## Good to know
- **5 V comes first.** The cable gives 5 V when plugged in, and stays there if the charger has no match. A setting below 5 V is therefore not safe for a device that 5 V could damage.
- **The current setting isn't a safety limit.** It is the current the cable asks the charger for, and modes offering less are skipped. In firmware 1.3 the cable's own current reading is used only for the display and for calibration. On PPS the charger should hold the current near the setting by lowering the voltage; in other modes only the charger's own protection applies.
- **Ratings:** WITRN gives 5 A (7 A peak) for the 140 W version and 7 A (9 A peak) for the 170 W version.
- **E-markers are a promise.** Chargers trust the rating in them, so don't write one that claims more than the cable can carry.

The protocol, flash map and safety rules are in [docs/DESIGN.md](docs/DESIGN.md).

## Other PDC005 tools
Not tried or checked: [PDC005-Studio](https://github.com/kubbur/PDC005-Studio) (macOS),
[pdc005-linux](https://github.com/ErinaYip/pdc005-linux), [PDC005_Config](https://github.com/k96e/PDC005_Config) (Android).

## How it was made
Written with Claude Code, by studying WITRN's Windows app and the cable's own code. No WITRN files are included.

## License
[MIT](LICENSE)
