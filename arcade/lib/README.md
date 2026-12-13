# arcade/lib: ZTEX files (not included)

The host programs need two files from ZTEX that are not part of this repository:

| File | What it is |
|---|---|
| `UCEcho.jar` | ZTEX's Java API and libusb wrapper (used by every host program here) |
| `ucecho.ihx` | ZTEX's `ucecho` FX2 firmware for the 1.15y. The hosts use it to fast-configure the FPGAs |

Both come from the 1.15y `ucecho` example in ZTEX's old examples archive
(<https://www.ztex.de/downloads/>, "old examples"):

```bash
cp /path/to/ztex-oldexamples/examples/usb-fpga-1.15y/ucecho/UCEcho.jar \
   /path/to/ztex-oldexamples/examples/usb-fpga-1.15y/ucecho/ucecho.ihx  arcade/lib/
```

The play scripts check for them and stop with a message if they are missing.
