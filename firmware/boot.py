# Adds a second USB serial port ("data") for the CutPad Mac app.
# The REPL console stays available on the first port.
import usb_cdc
usb_cdc.enable(console=True, data=True)
