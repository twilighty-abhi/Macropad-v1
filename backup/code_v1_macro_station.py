# ================= OLED MACRO STATION — macOS EDITION =================
# Modes: MEDIA · SYS · DEV · TIMER · MEET · BROWSE
# B6 global: short=Play/Pause, long=ChatGPT (Control+Option+Shift+G via Shortcuts)
# Encoder click: no action
# Encoder long-press: cycle modes
# Pin order: D10,D9,D8,D3,D6,D7
# =======================================================================

import board
import digitalio
import time
import usb_hid
import busio
import adafruit_ssd1306
import rotaryio
import neopixel
import math

from adafruit_hid.keyboard import Keyboard
from adafruit_hid.keycode import Keycode
from adafruit_hid.consumer_control import ConsumerControl
from adafruit_hid.consumer_control_code import ConsumerControlCode

# ---------------- macOS SHORTCUTS ----------------
# GUI is Command; ALT is Option. Keep macOS modifier keys at their defaults.
# Register these four bindings in the Mac Shortcuts app; see README.md.
OPEN_MUSIC = (Keycode.CONTROL, Keycode.ALT, Keycode.SHIFT, Keycode.M)
OPEN_FINDER = (Keycode.CONTROL, Keycode.ALT, Keycode.SHIFT, Keycode.F)
OPEN_CHATGPT = (Keycode.CONTROL, Keycode.ALT, Keycode.SHIFT, Keycode.G)
VOLUME_30 = (Keycode.CONTROL, Keycode.ALT, Keycode.SHIFT, Keycode.THREE)

# ---------------- HID ----------------
kbd = Keyboard(usb_hid.devices)
cc  = ConsumerControl(usb_hid.devices)

# ---------------- OLED ----------------
i2c     = busio.I2C(scl=board.D5, sda=board.D4)
display = adafruit_ssd1306.SSD1306_I2C(128, 64, i2c)

# ---------------- NEOPIXEL ----------------
pixel = neopixel.NeoPixel(board.NEOPIXEL, 1, brightness=0.25, auto_write=True)

# ---------------- ENCODER ----------------
encoder       = rotaryio.IncrementalEncoder(board.D0, board.D1)
last_position = encoder.position

enc_btn           = digitalio.DigitalInOut(board.D2)
enc_btn.direction = digitalio.Direction.INPUT
enc_btn.pull      = digitalio.Pull.UP

# ---------------- SWITCHES ----------------
# B1=D10  B2=D9  B3=D8  B4=D3  B5=D6  B6=D7(global)
pins = [board.D10, board.D9, board.D8, board.D3, board.D6, board.D7]
switches = []
for p in pins:
    sw           = digitalio.DigitalInOut(p)
    sw.direction = digitalio.Direction.INPUT
    sw.pull      = digitalio.Pull.UP
    switches.append(sw)

last_switch_states = [True] * 6
last_switch_time   = [0]    * 6

# ---------------- DEBOUNCE ----------------
SW_DEBOUNCE      = 0.05
ENC_DEBOUNCE     = 0.18
ENC_LONG_PRESS   = 0.8    # encoder button long press = mode cycle

# ---------------- ENCODER BUTTON STATE ----------------
enc_last          = True
enc_pressed_time  = 0
enc_long_sent     = False

# ---------------- BUTTON 6 — global long-press ----------------
BTN6_LONG_PRESS   = 1.5
btn6_pressed_time = 0
btn6_long_sent    = False

# ---------------- MODES ----------------
MODE_MEDIA  = 0
MODE_SYS    = 1
MODE_DEV    = 2
MODE_TIMER  = 3
MODE_MEET   = 4
MODE_BROWSE = 5
NUM_MODES   = 6

mode       = 0
mode_names = ["MEDIA", "SYS", "DEV", "TIMER", "MEET", "BROWSE"]

# ---------------- MEDIA STATE ----------------
vol_level = 50   # local estimate only; HID cannot read macOS volume

# ---------------- SYS STATE ----------------
desk_num = 1     # local Space estimate; HID cannot read the active Space
DESK_MAX = 9

# ---------------- TIMER STATE ----------------
TIMER_IDLE    = 0
TIMER_RUNNING = 1
TIMER_PAUSED  = 2

timer_state     = TIMER_IDLE
timer_val       = 25
timer_remaining = 0
last_tick       = time.monotonic()

# ---------------- MEET STATE ----------------
# Local estimates only: start with the Meet microphone muted and camera off.
# HID cannot read meeting state or changes made with the mouse.
meet_mic_muted = True
meet_cam_off   = True

# ---------------- LED STATE ----------------
led_last            = 0
led_state           = False
led_done_until      = 0
encoder_flash_until = 0

# ---------------- MODE SWITCH FLASH ----------------
mode_flash_until = 0

# ---------------- FONT — 5×7 bitmap ----------------
FONT = {
    "A": [0x7E,0x11,0x11,0x11,0x7E],
    "B": [0x7F,0x49,0x49,0x49,0x36],
    "C": [0x3E,0x41,0x41,0x41,0x22],
    "D": [0x7F,0x41,0x41,0x22,0x1C],
    "E": [0x7F,0x49,0x49,0x49,0x41],
    "F": [0x7F,0x09,0x09,0x09,0x01],
    "G": [0x3E,0x41,0x49,0x49,0x7A],
    "H": [0x7F,0x08,0x08,0x08,0x7F],
    "I": [0x00,0x41,0x7F,0x41,0x00],
    "J": [0x20,0x40,0x41,0x3F,0x01],
    "K": [0x7F,0x08,0x14,0x22,0x41],
    "L": [0x7F,0x40,0x40,0x40,0x40],
    "M": [0x7F,0x02,0x0C,0x02,0x7F],
    "N": [0x7F,0x02,0x04,0x08,0x7F],
    "O": [0x3E,0x41,0x41,0x41,0x3E],
    "P": [0x7F,0x09,0x09,0x09,0x06],
    "R": [0x7F,0x09,0x19,0x29,0x46],
    "S": [0x46,0x49,0x49,0x49,0x31],
    "T": [0x01,0x01,0x7F,0x01,0x01],
    "U": [0x3F,0x40,0x40,0x40,0x3F],
    "V": [0x1F,0x20,0x40,0x20,0x1F],
    "W": [0x7F,0x20,0x18,0x20,0x7F],
    "X": [0x63,0x14,0x08,0x14,0x63],
    "Y": [0x03,0x04,0x78,0x04,0x03],
    "Z": [0x61,0x51,0x49,0x45,0x43],
    "0": [0x3E,0x51,0x49,0x45,0x3E],
    "1": [0x00,0x42,0x7F,0x40,0x00],
    "2": [0x42,0x61,0x51,0x49,0x46],
    "3": [0x21,0x41,0x45,0x4B,0x31],
    "4": [0x18,0x14,0x12,0x7F,0x10],
    "5": [0x27,0x45,0x45,0x45,0x39],
    "6": [0x3C,0x4A,0x49,0x49,0x30],
    "7": [0x01,0x71,0x09,0x05,0x03],
    "8": [0x36,0x49,0x49,0x49,0x36],
    "9": [0x06,0x49,0x49,0x29,0x1E],
    ":": [0x00,0x36,0x36,0x00,0x00],
    "-": [0x08,0x08,0x08,0x08,0x08],
    "+": [0x08,0x08,0x3E,0x08,0x08],
    ">": [0x41,0x22,0x14,0x08,0x00],
    "/": [0x60,0x10,0x08,0x04,0x03],
    ".": [0x00,0x60,0x60,0x00,0x00],
    "%": [0x23,0x13,0x08,0x64,0x62],
}

# ---------------- DRAW HELPERS ----------------
def draw_char(x, y, ch):
    if ch not in FONT:
        return
    for col, bits in enumerate(FONT[ch]):
        for row in range(7):
            if bits & (1 << row):
                display.pixel(x + col, y + row, 1)

def draw_text(x, y, text):
    for i, ch in enumerate(text):
        draw_char(x + i * 6, y, ch)

def center_text(text, y):
    x = (128 - len(text) * 6) // 2
    draw_text(x, y, text)

def draw_hint_row(labels, y):
    # 5 labels across 128px — fixed positions for 3-char labels
    positions = [0, 26, 52, 78, 104]
    for i, txt in enumerate(labels):
        draw_text(positions[i], y, txt)

def hline(y):
    for x in range(128):
        display.pixel(x, y, 1)

# 2× scale character for large timer display (10px wide, 14px tall)
def draw_char_2x(x, y, ch):
    if ch not in FONT:
        return
    for col, bits in enumerate(FONT[ch]):
        for row in range(7):
            if bits & (1 << row):
                # draw 2×2 block per pixel
                px = x + col * 2
                py = y + row * 2
                display.pixel(px,     py,     1)
                display.pixel(px + 1, py,     1)
                display.pixel(px,     py + 1, 1)
                display.pixel(px + 1, py + 1, 1)

def draw_text_2x(x, y, text):
    for i, ch in enumerate(text):
        draw_char_2x(x + i * 11, y, ch)  # 10px char + 1px gap

def center_text_2x(text, y):
    x = (128 - len(text) * 11) // 2
    draw_text_2x(x, y, text)

# Volume bar: draws a filled progress bar
def draw_vol_bar(vol, y):
    bar_w = int((vol / 100) * 116)
    # outline
    for x in range(118):
        display.pixel(x + 5, y,     1)
        display.pixel(x + 5, y + 5, 1)
    display.pixel(5,   y + 1, 1); display.pixel(5,   y + 2, 1)
    display.pixel(5,   y + 3, 1); display.pixel(5,   y + 4, 1)
    display.pixel(122, y + 1, 1); display.pixel(122, y + 2, 1)
    display.pixel(122, y + 3, 1); display.pixel(122, y + 4, 1)
    # fill
    for x in range(bar_w):
        for row in range(1, 5):
            display.pixel(6 + x, y + row, 1)

# ---------------- LED ENGINE ----------------
def update_led(now):
    global led_last, led_state

    if now < encoder_flash_until:
        pixel[0] = (255, 255, 255)
        return

    if now < led_done_until:
        if now - led_last > 0.15:
            led_state = not led_state
            pixel[0] = (255, 0, 0) if led_state else (0, 0, 0)
            led_last = now
        return

    if mode == MODE_TIMER:
        if timer_state == TIMER_RUNNING:
            total = timer_val * 60
            if total > 0:
                progress = 1.0 - (timer_remaining / total)
                r = int(255 * progress)
                g = int(255 * (1.0 - progress))
                pixel[0] = (r, g, 0)
        elif timer_state == TIMER_PAUSED:
            if now - led_last > 0.6:
                led_state = not led_state
                pixel[0] = (255, 180, 0) if led_state else (0, 0, 0)
                led_last = now
        else:
            pixel[0] = (0, 0, 0)
        return

    if mode == MODE_MEET:
        # Red = mic muted, Green = mic live
        pixel[0] = (255, 0, 0) if meet_mic_muted else (0, 255, 0)
        return

    if mode == MODE_DEV:
        val = int((1 + math.sin(now * 2)) * 60)
        pixel[0] = (val, val, val)
        return

    pixel[0] = (0, 0, 0)

# ---------------- OLED DRAW PER MODE ----------------
def draw_screen(now):
    display.fill(0)

    # Mode switch flash — show ">>" + mode name briefly
    if now < mode_flash_until:
        center_text(">>" + mode_names[mode], 28)
        display.show()
        return

    # --- Header ---
    center_text(mode_names[mode], 0)
    hline(9)

    # --- Body + hints ---
    if mode == MODE_MEDIA:
        # Volume number large-ish + bar
        vol_str = str(vol_level)
        center_text("VOL  " + vol_str + "%", 13)
        draw_vol_bar(vol_level, 23)
        hline(31)
        #        B1     B2     B3     B4     B5
        draw_hint_row(["1PR","2NX","3MT","4AM","5V30"], 54)

    elif mode == MODE_SYS:
        # Virtual desktop tracker
        center_text("DESK", 13)
        desk_str = str(desk_num)
        center_text_2x(desk_str, 23)
        hline(40)
        draw_hint_row(["1DK","2SN","3LK","4MC","5FI"], 54)

    elif mode == MODE_DEV:
        center_text("DEV", 13)
        center_text("READY", 24)
        hline(34)
        draw_hint_row(["1CP","2TM","3DL","4CM","5FM"], 54)

    elif mode == MODE_TIMER:
        if timer_state == TIMER_IDLE:
            # Show set time large
            t_str = str(timer_val) + "M"
            center_text_2x(t_str, 13)
            center_text("SET  ENC+-1M", 34)
        else:
            m = timer_remaining // 60
            s = timer_remaining % 60
            s_str = ("0" + str(s)) if s < 10 else str(s)
            time_str = str(m) + ":" + s_str
            center_text_2x(time_str, 11)
            states = ["SET", "RUN", "PAU"]
            center_text(states[timer_state], 34)
        hline(43)
        draw_hint_row(["1GO","2PA","3RS","4+5","5-5"], 54)

    elif mode == MODE_MEET:
        # Two-column state display
        mic_str = "ON"  if not meet_mic_muted else "OFF"
        cam_str = "ON"  if not meet_cam_off   else "OFF"
        draw_text(4,  13, "MIC")
        draw_text(70, 13, "CAM")
        draw_text_2x(4,  23, mic_str)
        draw_text_2x(70, 23, cam_str)
        hline(40)
        draw_hint_row(["1MC","2CM","3HN","4CT","5LV"], 54)

    elif mode == MODE_BROWSE:
        center_text("BROWSE", 13)
        center_text("READY", 24)
        hline(34)
        draw_hint_row(["1NT","2CL","3RT","4UR","5TS"], 54)

    display.show()

# ---------------- MAIN LOOP ----------------
last_draw = 0

while True:
    now = time.monotonic()

    update_led(now)

    # ---- Encoder rotation ----
    pos   = encoder.position
    delta = pos - last_position

    if delta != 0:
        encoder_flash_until = now + 0.06
        step = 1 if delta > 0 else -1

        if mode == MODE_MEDIA:
            # Track volume locally
            vol_level = max(0, min(100, vol_level + step * 2))
            cc.send(ConsumerControlCode.VOLUME_INCREMENT if step > 0
                    else ConsumerControlCode.VOLUME_DECREMENT)

        elif mode == MODE_SYS:
            # Track desktop and send shortcut
            desk_num = max(1, min(DESK_MAX, desk_num + step))
            kbd.press(Keycode.CONTROL,
                      Keycode.RIGHT_ARROW if step > 0 else Keycode.LEFT_ARROW)
            kbd.release_all()

        elif mode == MODE_DEV:
            # Ctrl+Tab / Ctrl+Shift+Tab (tab switching)
            if step > 0:
                kbd.press(Keycode.CONTROL, Keycode.TAB)
            else:
                kbd.press(Keycode.CONTROL, Keycode.SHIFT, Keycode.TAB)
            kbd.release_all()

        elif mode == MODE_TIMER and timer_state == TIMER_IDLE:
            timer_val = max(1, min(99, timer_val + step))

        elif mode == MODE_MEET:
            # Chrome page zoom in/out
            kbd.press(Keycode.GUI,
                      Keycode.EQUALS if step > 0 else Keycode.MINUS)
            kbd.release_all()

        elif mode == MODE_BROWSE:
            # Ctrl+Tab / Ctrl+Shift+Tab
            if step > 0:
                kbd.press(Keycode.CONTROL, Keycode.TAB)
            else:
                kbd.press(Keycode.CONTROL, Keycode.SHIFT, Keycode.TAB)
            kbd.release_all()

        last_position = pos

    # ---- Encoder button — long press = cycle modes ----
    enc_val = enc_btn.value

    if not enc_val:
        if enc_last:
            # Falling edge
            enc_pressed_time = now
            enc_long_sent    = False
        elif not enc_long_sent and (now - enc_pressed_time >= ENC_LONG_PRESS):
            mode             = (mode + 1) % NUM_MODES
            mode_flash_until = now + 0.35
            enc_long_sent    = True
    enc_last = enc_val

    # ---- Button 6 (index 5) — global, long-press ----
    btn6_val = switches[5].value

    if not btn6_val:
        if last_switch_states[5]:
            btn6_pressed_time = now
            btn6_long_sent    = False
        elif not btn6_long_sent and (now - btn6_pressed_time >= BTN6_LONG_PRESS):
            # Long press → open ChatGPT via macOS Shortcuts
            kbd.press(*OPEN_CHATGPT)
            kbd.release_all()
            btn6_long_sent = True
    else:
        if not last_switch_states[5] and not btn6_long_sent:
            # Short press → Play/Pause
            cc.send(ConsumerControlCode.PLAY_PAUSE)

    last_switch_states[5] = btn6_val

    # ---- Buttons 1–5 (indices 0–4) — mode-dependent ----
    for i in range(5):
        val = switches[i].value

        if last_switch_states[i] and not val:
            last_switch_time[i] = now  # record press time

        if not last_switch_states[i] and val:
            # Rising edge — fire if debounce passed
            if now - last_switch_time[i] >= SW_DEBOUNCE:

                if mode == MODE_MEDIA:
                    if i == 0:
                        cc.send(ConsumerControlCode.SCAN_PREVIOUS_TRACK)
                    elif i == 1:
                        cc.send(ConsumerControlCode.SCAN_NEXT_TRACK)
                    elif i == 2:
                        cc.send(ConsumerControlCode.MUTE)
                    elif i == 3:
                        # Open Music via macOS Shortcuts
                        kbd.press(*OPEN_MUSIC)
                        kbd.release_all()
                    elif i == 4:
                        # Set volume to 30% via macOS Shortcuts
                        kbd.press(*VOLUME_30)
                        kbd.release_all()
                        vol_level = 30  # assumes the Mac shortcut ran successfully

                elif mode == MODE_SYS:
                    if i == 0:
                        kbd.press(Keycode.F11)  # Show Desktop (enable F11 in macOS settings)
                    elif i == 1:
                        kbd.press(Keycode.GUI, Keycode.SHIFT, Keycode.FOUR)  # Screenshot selection
                    elif i == 2:
                        kbd.press(Keycode.CONTROL, Keycode.GUI, Keycode.Q)  # Lock screen
                    elif i == 3:
                        kbd.press(Keycode.CONTROL, Keycode.UP_ARROW)  # Mission Control
                    elif i == 4:
                        kbd.press(*OPEN_FINDER)  # Open Finder via macOS Shortcuts
                    kbd.release_all()

                elif mode == MODE_DEV:
                    if i == 0:
                        kbd.press(Keycode.GUI, Keycode.SHIFT, Keycode.P)  # Command palette
                    elif i == 1:
                        kbd.press(Keycode.CONTROL, Keycode.GRAVE)             # Toggle terminal
                    elif i == 2:
                        kbd.press(Keycode.GUI, Keycode.SHIFT, Keycode.K)  # Delete line
                    elif i == 3:
                        kbd.press(Keycode.GUI, Keycode.FORWARD_SLASH)     # Toggle comment
                    elif i == 4:
                        kbd.press(Keycode.ALT, Keycode.SHIFT, Keycode.F)      # Format document
                    kbd.release_all()

                elif mode == MODE_TIMER:
                    if i == 0:
                        if timer_state == TIMER_IDLE:
                            timer_remaining = timer_val * 60
                        timer_state = TIMER_RUNNING
                        last_tick   = now
                    elif i == 1:
                        if timer_state == TIMER_RUNNING:
                            timer_state = TIMER_PAUSED
                    elif i == 2:
                        timer_state     = TIMER_IDLE
                        timer_remaining = 0
                    elif i == 3 and timer_state == TIMER_IDLE:
                        timer_val = min(99, timer_val + 5)
                    elif i == 4 and timer_state == TIMER_IDLE:
                        timer_val = max(1, timer_val - 5)

                elif mode == MODE_MEET:
                    if i == 0:
                        meet_mic_muted = not meet_mic_muted
                        kbd.press(Keycode.GUI, Keycode.D)
                        kbd.release_all()
                    elif i == 1:
                        meet_cam_off = not meet_cam_off
                        kbd.press(Keycode.GUI, Keycode.E)
                        kbd.release_all()
                    elif i == 2:
                        kbd.press(Keycode.CONTROL, Keycode.GUI, Keycode.H)  # Raise hand
                        kbd.release_all()
                    elif i == 3:
                        kbd.press(Keycode.CONTROL, Keycode.GUI, Keycode.C)  # Open chat
                        kbd.release_all()
                    elif i == 4:
                        kbd.press(Keycode.GUI, Keycode.W)  # Leave by closing the active Meet tab
                        kbd.release_all()

                elif mode == MODE_BROWSE:
                    if i == 0:
                        kbd.press(Keycode.GUI, Keycode.T)               # New tab
                    elif i == 1:
                        kbd.press(Keycode.GUI, Keycode.W)               # Close tab
                    elif i == 2:
                        kbd.press(Keycode.GUI, Keycode.SHIFT, Keycode.T)  # Reopen tab
                    elif i == 3:
                        kbd.press(Keycode.GUI, Keycode.L)               # Focus address bar
                    elif i == 4:
                        kbd.press(Keycode.GUI, Keycode.SHIFT, Keycode.A)  # Tab search
                    kbd.release_all()

        last_switch_states[i] = val

    # ---- Timer countdown ----
    if timer_state == TIMER_RUNNING:
        if now - last_tick >= 1:
            timer_remaining -= 1
            last_tick = now
            if timer_remaining <= 0:
                timer_state     = TIMER_IDLE
                timer_remaining = 0
                led_done_until  = now + 4  # red blink for 4s on finish

    # ---- OLED refresh @ ~10fps ----
    if now - last_draw > 0.1:
        draw_screen(now)
        last_draw = now