import board
import busio
import terminalio
import displayio
import adafruit_displayio_ssd1306
from adafruit_display_text import label
import rotaryio
import digitalio

# --- SETUP HARDWARE ---
displayio.release_displays()

# 1. Screen (I2C on D4/D5)
try:
    i2c = busio.I2C(scl=board.D5, sda=board.D4)
    display_bus = displayio.I2CDisplay(i2c, device_address=0x3)
    display = adafruit_displayio_ssd1306.SSD1306(display_bus, width=128, height=64)
except ValueError:
    print("Screen Error! Check wiring.")

# 2. Knob (Encoder on D0/D1)
encoder = rotaryio.IncrementalEncoder(board.D0, board.D1)
last_position = 0

# 3. Button (Click on D2)
button = digitalio.DigitalInOut(board.D2)
button.direction = digitalio.Direction.INPUT
button.pull = digitalio.Pull.UP

# --- DRAW INTERFACE ---
splash = displayio.Group()
display.show(splash)

# Title Text
title = label.Label(terminalio.FONT, text="SYSTEM READY", color=0xFFFFFF, x=28, y=10)
splash.append(title)

# Volume Text
vol_text = label.Label(terminalio.FONT, text="VOL: 0", color=0xFFFFFF, x=40, y=35, scale=2)
splash.append(vol_text)

print("Code Running...")

# --- MAIN LOOP ---
while True:
    # Check Knob
    position = encoder.position
    if position != last_position:
        vol_text.text = f"VOL: {position}"
        last_position = position

    # Check Button
    if not button.value:
        vol_text.text = "CLICK!"