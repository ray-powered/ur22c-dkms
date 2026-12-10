# ur22c-dkms

Out-of-tree DKMS patches for `snd-usb-audio` to enable the **Steinberg UR22C** 6-out / 8-in vendor multi-bus mode (USB Configuration 2) on Linux.

By default, the UR22C enumerates in USB Configuration 1 (class-compliant 2 playback / 4 capture). Configuration 2 exposes 6 playback and 8 capture channels (`DAW`, `Music`, `Voice`, and `Streaming`), but its audio interfaces use vendor class `0xFF`, so unpatched kernels only register MIDI ports.

Both patches (`0001-ur22c.patch` for `sound/usb/quirks-table.h` and `0002-ur22c-format.patch` for `sound/usb/format.c`) have been accepted upstream. Use this DKMS package until your distribution kernel ships them — once running a kernel that already includes the fixes, `install.sh` skips the already-applied patches and prints a notice to remove DKMS.

## Install

### Arch Linux (AUR)

```sh
paru -S ur22c-dkms   # or yay -S ur22c-dkms; requires matching kernel headers (e.g. linux-headers / linux-zen-headers)
```

After installing, replug the UR22C (or reload `snd_usb_audio` / reboot) so the patched module loads.

### Other Distros / Manual

Requires `dkms`, matching kernel headers (`linux-headers` / `kernel-devel`), `git`, `patch`, and `psmisc` (`fuser`):

```sh
git clone https://github.com/ray-powered/ur22c-dkms.git
cd ur22c-dkms
sudo ./install.sh
```

Other options:

```sh
sudo ./install.sh --running    # running kernel only (default builds all installed kernels with headers)
sudo ./install.sh -k <kver>    # specific kernel version
sudo ./install.sh --no-reload  # install without reloading snd_usb_audio / PipeWire
sudo ./install.sh --remove     # uninstall DKMS module and restore stock driver
```

## Notes

- Because distro `-headers` packages omit `sound/usb/*.c`, `install.sh` (`PRE_BUILD="install.sh --prepare ${kernelver}"`) fetches only `sound/usb/` via shallow sparse `git clone` (with per-file cgit `curl` fallback) and caches sources under `/var/cache/ur22c-snd-usb-audio`, pruning unreferenced caches automatically.
- Builds `./Makefile` from upstream `sound/usb/Makefile` (falling back to `Makefile.oot` for older caches).
- Before reloading `snd_usb_audio` on the running kernel, `install.sh` checks `/dev/snd/*C<N>*` and `/dev/snd/seq` for non-PipeWire holders, displays their PID/command, and prompts `[y/N]` before stopping them, then restarts active PipeWire/WirePlumber sessions cleanly.
- For the udev Configuration 2 rule, mixer TUI, and FX editor, see [`ur22c-control`](https://github.com/ray-powered/ur22c-control); for native ALSA UCM2 multi-bus profiles, see [`ur22c-ucm`](https://github.com/ray-powered/ur22c-ucm).

## Disclaimer

This is an unofficial out-of-tree kernel module package not affiliated with or endorsed by Steinberg or Yamaha. Use at your own risk: the author is not responsible for any damage, instability, or malfunction caused to your hardware or system.

## License

`GPL-2.0-only` (see [`LICENSE`](LICENSE)), matching Linux `sound/usb/`.
