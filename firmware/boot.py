# Runs once at power-up or reset (not on code reloads).
#
# 1. Adds a second USB serial port ("data") for the CutPad Mac app; the REPL console
#    stays on the first port.
# 2. Hides the CIRCUITPY drive, so macOS doesn't mount a disk (or warn when the pad is
#    unplugged), and lets the firmware write its own files: the app sends profiles.json
#    over the data port (padfs.py, spec/SPEC.md §3).
#
# To show the drive (firmware updates), for one boot:
#   - hold the knob down while plugging the pad in, or
#   - CutPad app → Settings → Device → Show CIRCUITPY Drive (sends DRIVE), or
#   - CircuitPython safe mode (press reset again while the LED blinks at start-up).
# Unplug or reset the pad afterwards to hide it again.
import board
import digitalio
import os
import storage
import usb_cdc

usb_cdc.enable(console=True, data=True)

show = False
try:
    knob = digitalio.DigitalInOut(board.D2)          # knob button, to GND
    knob.switch_to_input(pull=digitalio.Pull.UP)
    show = not knob.value
    knob.deinit()
except Exception as e:
    print("boot: knob", e)

try:
    os.stat("/drive_once")                            # written by the DRIVE command
    show = True
    storage.remount("/", readonly=False)
    os.remove("/drive_once")
    storage.remount("/", readonly=True)
except OSError:
    pass

if show:
    print("boot: CIRCUITPY drive shown")
else:
    storage.disable_usb_drive()
    storage.remount("/", readonly=False)
