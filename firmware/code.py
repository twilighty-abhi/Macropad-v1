# ===================== CUTPAD v2 firmware =====================
# Seeed XIAO RP2040 · 6 keys · EC11 encoder · 128x64 SSD1306 · CircuitPython 10
#
# Profiles come from /profiles.json (schema and serial protocol: spec/SPEC.md).
# They are compiled at boot into compact tuples (key names -> Keycode ints)
# and the JSON dicts are dropped. If the file is missing or invalid, a small
# built-in "desktop" profile is used and an error toast is shown.
#
# KNOB  turn = profile knob.turn (fast spin -> fastLeft/fastRight)
#       tap  = knob.press      hold+turn = choose profile (release to confirm)
# KEYS  tap  = key.tap         hold+turn = key.hold scrub (if the key has one)
#       double tap = key.double / knob.doublePress (the single tap then waits
#       doubleTapMs after the release, see on_switch)
# IDLE  dim after screenDimSec, screensaver after screenSleepSec, panel off
#       after screenOffSec. Input while asleep only wakes the screen.
#
# Pins: keys B1..B6 = D10 D9 D8 D3 D6 D7 · encoder A/B = D0 D1 · knob btn = D2
#       OLED SDA/SCL = D4/D5
# ===============================================================

import gc
import sys
import time
import board
import busio
import displayio
import i2cdisplaybus
import terminalio
import keypad
import rotaryio
import neopixel
import microcontroller
import supervisor
import usb_cdc
import usb_hid
import adafruit_displayio_ssd1306
from micropython import const
from adafruit_display_text import label
from adafruit_hid.keyboard import Keyboard
from adafruit_hid.keycode import Keycode
from adafruit_hid.consumer_control import ConsumerControl
from adafruit_hid.consumer_control_code import ConsumerControlCode

FW_VERSION = "2.8.0"
DEBUG = False            # True enables the SIM test command
PROFILES_PATH = "/profiles.json"

TOAST_TIME = 0.7
ERROR_TOAST_TIME = 3.0
HOST_TIMEOUT = 6.0
CONFIRM_TIME = 1.0
SCRUB_SHOW_AFTER = 0.25
LOAD_RESERVE = 32768     # bytes held back while loading profiles (display + runtime)
CONTRAST = 1.0           # OLED contrast when awake (display.brightness)
CONTRAST_DIM = 0.05      # dimmed and while the screensaver runs
WAKE_GRACE = 0.15        # knob steps this soon after a wake are dropped (the wake turn itself); not extended
SAVERS = ("snake", "bounce", "stars", "life", "matrix", "pong", "lines", "fireworks",
          "about", "cycle", "off")
CYCLE = ("snake", "bounce", "stars", "life", "matrix", "pong", "lines", "fireworks")
CYCLE_SEC = 300          # "cycle": next saver every 5 min while asleep
CYCLE_PREVIEW_SEC = 4    # ... and every 4 s in a SAVER cycle preview

# Compiled action: None or a tuple whose first item is the type.
A_KEYS = const(0)      # (A_KEYS, bytes of keycodes)
A_MEDIA = const(1)     # (A_MEDIA, consumer code)
A_TEXT = const(2)      # (A_TEXT, str)
A_SHUTTLE = const(3)   # (A_SHUTTLE, step)
A_PROFILE = const(4)   # (A_PROFILE, "next" | "prev" | id)
A_MULTI = const(5)     # (A_MULTI, (actions...), delay seconds)
A_HOST = const(6)      # (A_HOST, compact json str)

# Compiled profile tuple indexes
P_ID = const(0)
P_NAME = const(1)
P_APPS = const(2)
P_COLOR = const(3)
P_ENTER = const(4)
P_KNOB = const(5)      # (label, left, right, fastLeft, fastRight, press, doublePress)
P_KEYS = const(6)      # 6 x (label, toast, tap, hold, confirm, double, doubleToast)
P_PICK = const(7)      # knob picker: PK_ALWAYS, PK_APP (only while its app is frontmost), PK_NEVER
PK_ALWAYS = const(0)
PK_APP = const(1)
# hold = (name, left, right, is_shuttle) or None

KEY_ALIAS = {"CMD": "GUI", "COMMAND": "GUI", "OPT": "ALT", "OPTION": "ALT",
             "CTRL": "CONTROL"}

# --------------------------------------------------------------------------
# SERIAL (data port). Never block: write only when connected, timeout 0.
# --------------------------------------------------------------------------
serial = usb_cdc.data  # None unless boot.py enabled it
if serial:
    serial.timeout = 0
    serial.write_timeout = 0


def send(line):
    if serial and serial.connected:
        try:
            serial.write((line + "\n").encode())
        except Exception as e:  # noqa: never let the host stall the pad
            print("serial write:", repr(e))


load_errors = []   # sent at boot (after the CUTPAD line) and after every HELLO


def load_error(text):
    text = "profiles.json: " + text
    print("ERR", text)
    if len(load_errors) < 12:
        load_errors.append(text)


# --------------------------------------------------------------------------
# PROFILES: compiled by profile_loader (lib/profile_loader.mpy), which is
# unloaded again once they are in RAM.
# --------------------------------------------------------------------------
def keycode(name):
    v = getattr(Keycode, KEY_ALIAS.get(name, name), None) if isinstance(name, str) else None
    if not isinstance(v, int) or not 0 < v < 256:
        raise ValueError("bad key %r" % (name,))
    return v


def builtin_profiles():
    vol_dn = (A_MEDIA, ConsumerControlCode.VOLUME_DECREMENT)
    vol_up = (A_MEDIA, ConsumerControlCode.VOLUME_INCREMENT)
    play = (A_MEDIA, ConsumerControlCode.PLAY_PAUSE)

    def k(lbl, toast_txt, act):
        return (lbl, toast_txt, act, None, False, None, "")
    return [("desktop", "DESKTOP", (), 0x000000, None,
             ("VOLUME", vol_dn, vol_up, None, None, play, None),
             (k("PREV", "PREV", (A_MEDIA, ConsumerControlCode.SCAN_PREVIOUS_TRACK)),
              k("PLAY", "PLAY/PAUSE", play),
              k("NEXT", "NEXT", (A_MEDIA, ConsumerControlCode.SCAN_NEXT_TRACK)),
              k("MUTE", "MUTE", (A_MEDIA, ConsumerControlCode.MUTE)),
              k("VOL-", "VOL -", vol_dn),
              k("VOL+", "VOL +", vol_up)), PK_ALWAYS)]


# Settings (overridden from profiles.json)
brightness = 0.15
fast_spin = 0.035
knob_tap_max = 0.45
double_tap = 0.3       # doubleTapMs
fallback_id = "desktop"
using_builtin = False
boot_anim = True       # bootAnimation
dim_sec = 30           # screenDimSec, 0 = never
sleep_sec = 120        # screenSleepSec, 0 = never
off_sec = 1800         # screenOffSec, 0 = never
saver_name = "snake"   # screenSaver, one of SAVERS
mac_saver = "about"    # macSleepScreen: shown when the Mac sleeps or locks (host SLEEP)
stats = [0, 0]         # key presses, knob clicks since boot (the about screen)
led_sleep = True       # ledSleep
picker_all = False     # pickerMode "all": the knob picker lists every profile


def int_setting(st, key, default, hi):
    v = st.get(key)
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        return int(max(0, min(hi, v)))
    return default


def apply_settings(st):
    global brightness, fast_spin, knob_tap_max, fallback_id, double_tap
    global boot_anim, dim_sec, sleep_sec, off_sec, saver_name, led_sleep, picker_all, mac_saver
    if not isinstance(st, dict):
        return
    v = st.get("brightness")
    if isinstance(v, (int, float)):
        brightness = max(0.0, min(1.0, v))
    v = st.get("fastSpinMs")
    if isinstance(v, (int, float)) and v >= 0:
        fast_spin = v / 1000
    v = st.get("knobTapMs")
    if isinstance(v, (int, float)) and v > 0:
        knob_tap_max = v / 1000
    v = st.get("doubleTapMs")
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        double_tap = max(150, min(800, v)) / 1000
    v = st.get("fallbackProfile")
    if isinstance(v, str) and v:
        fallback_id = v
    v = st.get("bootAnimation")
    if isinstance(v, bool):
        boot_anim = v
    v = st.get("ledSleep")
    if isinstance(v, bool):
        led_sleep = v
    v = st.get("pickerMode")
    if v in ("smart", "all"):
        picker_all = v == "all"
    v = st.get("screenSaver")
    if v in SAVERS:
        saver_name = v
    v = st.get("macSleepScreen")
    if v in SAVERS:
        mac_saver = v
    dim_sec = int_setting(st, "screenDimSec", dim_sec, 3600)
    sleep_sec = int_setting(st, "screenSleepSec", sleep_sec, 7200)
    off_sec = int_setting(st, "screenOffSec", off_sec, 86400)


def load_profiles():
    """Returns a list of compiled profiles (never empty)."""
    global using_builtin
    out = []
    try:
        import profile_loader
    except Exception as e:   # missing, wrong .mpy version (ValueError), no RAM
        load_error("lib/profile_loader.mpy: %r, using built-in profile" % e)
    else:
        out = profile_loader.load(PROFILES_PATH, apply_settings, load_error)
        profile_loader = None
        sys.modules.pop("profile_loader", None)   # its code is not needed again
    gc.collect()
    if not out:
        using_builtin = True
        out = builtin_profiles()
    return out



gc.collect()
_mem0 = gc.mem_alloc()
_t0 = time.monotonic()
# Hold back RAM for the display, HID and runtime while profiles load, so a
# huge profiles.json runs out of memory here (handled) and not later.
_reserve = []
try:
    for _ in range(LOAD_RESERVE // 8192):   # chunks: needs no contiguous block
        _reserve.append(bytearray(8192))
except MemoryError:
    pass
PROFILES = load_profiles()
_reserve = None
gc.collect()
print("profiles: %d loaded in %d ms, %d bytes, free %d" % (
    len(PROFILES), (time.monotonic() - _t0) * 1000, gc.mem_alloc() - _mem0, gc.mem_free()))

# Savers + boot animation (lib/screensaver.mpy). Imported after the profile
# loader is gone, so its code lands in the space the loader left.
try:
    import screensaver as ss
except Exception as e:   # missing, wrong .mpy version (ValueError), no RAM
    ss = None
    print("lib/screensaver.mpy: %r: no savers, no boot animation" % e)
else:
    ss.ctx = (FW_VERSION, len(PROFILES), stats)
gc.collect()
# Profile transfer over the data port (lib/padfs.mpy), also after the loader is gone.
import padfs
gc.collect()


def profile_index(pid):
    for n in range(len(PROFILES)):
        if PROFILES[n][P_ID] == pid:
            return n
    return None


FALLBACK_I = profile_index(fallback_id)
if FALLBACK_I is None:
    if not using_builtin:
        load_error("fallbackProfile %s not found" % fallback_id)
    FALLBACK_I = 0

# --------------------------------------------------------------------------
# HARDWARE
# --------------------------------------------------------------------------
kbd = Keyboard(usb_hid.devices)
cc = ConsumerControl(usb_hid.devices)
if DEBUG:   # dry run: log HID reports to the console instead of sending them
    kbd.send = lambda *k: print("HID send", k)
    kbd.press = lambda *k: print("HID press", k)
    kbd.release_all = lambda: None
    cc.send = lambda c: print("HID media", c)
layout = None  # KeyboardLayoutUS, imported on first text action

displayio.release_displays()
i2c = busio.I2C(scl=board.D5, sda=board.D4, frequency=400_000)
bus = i2cdisplaybus.I2CDisplayBus(i2c, device_address=0x3C)
display = adafruit_displayio_ssd1306.SSD1306(bus, width=128, height=64)
display.auto_refresh = False
try:
    display.brightness = CONTRAST
except (AttributeError, ValueError, RuntimeError, NotImplementedError):
    pass

pixel = neopixel.NeoPixel(board.NEOPIXEL, 1, brightness=brightness, auto_write=True)
encoder = rotaryio.IncrementalEncoder(board.D0, board.D1)
KNOB = 6
switches = keypad.Keys(
    (board.D10, board.D9, board.D8, board.D3, board.D6, board.D7, board.D2),
    value_when_pressed=False, pull=True, interval=0.01,
)

# --------------------------------------------------------------------------
# SCREEN
# --------------------------------------------------------------------------
FONT = terminalio.FONT
root = displayio.Group()
display.root_group = root

white = displayio.Palette(1)
white[0] = 0xFFFFFF
black = displayio.Palette(1)
black[0] = 0x000000
bar = None        # VALUE bar: Group(outline, inside, fill), created once
bar_fill = None
BAR_X, BAR_Y, BAR_W, BAR_H = 14, 36, 100, 5
BAR_IN = BAR_W - 2   # fill width at 100%
try:
    import vectorio
except ImportError:
    vectorio = None
if vectorio is not None:
    root.append(vectorio.Rectangle(pixel_shader=white, width=128, height=11, x=0, y=0))
    bar = displayio.Group()
    bar.append(vectorio.Rectangle(pixel_shader=white, width=BAR_W, height=BAR_H,
                                  x=BAR_X, y=BAR_Y))
    bar.append(vectorio.Rectangle(pixel_shader=black, width=BAR_IN, height=BAR_H - 2,
                                  x=BAR_X + 1, y=BAR_Y + 1))
    bar_fill = vectorio.Rectangle(pixel_shader=white, width=1, height=BAR_H - 2,
                                  x=BAR_X + 1, y=BAR_Y + 1)
    bar_fill.hidden = True
    bar.append(bar_fill)
    bar.hidden = True

title = label.Label(FONT, text="", color=0x000000, x=2, y=5)
status = label.Label(FONT, text="", color=0x000000, anchor_point=(1.0, 0.5),
                     anchored_position=(126, 5))
big = label.Label(FONT, text="", color=0xFFFFFF, scale=2,
                  anchor_point=(0.5, 0.5), anchored_position=(64, 25))
small = label.Label(FONT, text="", color=0xFFFFFF,
                    anchor_point=(0.5, 0.5), anchored_position=(64, 38))
grid = []
for row in range(2):
    for col in range(3):
        grid.append(label.Label(FONT, text="", color=0xFFFFFF,
                                padding_left=1, padding_right=1,
                                padding_top=0, padding_bottom=0,
                                anchor_point=(0.5, 0.5),
                                anchored_position=(21 + col * 43, 48 + row * 11)))
for item in [title, status, big, small] + grid:
    root.append(item)
if bar is not None:
    root.append(bar)
grid_inv = [False] * 6


def set_text(lbl, text):
    if lbl.text != text:
        lbl.text = text


# --------------------------------------------------------------------------
# STATE
# --------------------------------------------------------------------------
v = microcontroller.nvm[0]
cur = v if v < len(PROFILES) else FALLBACK_I
pinned = None             # profile index pinned by the host, or None
preview_i = None          # profile being chosen with knob hold+turn
pick = None               # ... from these profile indexes (built when the turn starts)
pick_at = 0               # position of preview_i in pick
held = {}                 # key index -> press time
used_scrub = set()        # keys turned while held (no tap on release)
knob_down_at = None
knob_turned = False
toast_text = ""
toast_until = 0.0
flash_until = 0.0
confirm_key = None
confirm_until = 0.0
pending = None            # (slot, key or knob tuple): single tap waiting for a double
pending_until = 0.0
shuttle_speed = 0
last_pos = encoder.position
last_step_at = 0.0
host_seen = 0.0
host_app = None
app_last = {}             # bundle id -> profile index last picked by hand
overrides = [None] * 7    # LABEL overrides: slots 0-5, 6 = knob
inverted = [False] * 6    # STATE
value_n = None            # VALUE bar percent 0-100, or None (text only)
value_text = None         # VALUE text, or None when no VALUE is set
quiet_turn = False        # True while a knob turn runs: no toasts if a VALUE is shown
rx = b""


def toast(text, duration=TOAST_TIME):
    global toast_text, toast_until, flash_until
    if quiet_turn and value_text is not None:
        return   # keep the live VALUE on screen during knob turns
    toast_text = text
    toast_until = time.monotonic() + duration
    flash_until = time.monotonic() + 0.15


def host_connected(now):
    return host_seen and now - host_seen < HOST_TIMEOUT


def matches(p, app):
    if app:
        for prefix in p[P_APPS]:
            if app.startswith(prefix):
                return True
    return False


def picker_list(now):
    """Profiles for knob hold+turn, in pad order: all of them with pickerMode
    "all" or no host app known; else "always" ones, "app" ones whose app is
    frontmost, and the current profile."""
    if picker_all or not host_app or not host_connected(now):
        return list(range(len(PROFILES)))
    return [n for n in range(len(PROFILES)) if n == cur or PROFILES[n][P_PICK] == PK_ALWAYS
            or (PROFILES[n][P_PICK] == PK_APP and matches(PROFILES[n], host_app))]


def profile_for_app(app):
    j = app_last.get(app)
    if j is not None and matches(PROFILES[j], app):
        return j
    for n in range(len(PROFILES)):
        if matches(PROFILES[n], app):
            return n
    return FALLBACK_I


def remember(i):
    if host_app:
        if host_app not in app_last and len(app_last) >= 24:
            app_last.clear()
        app_last[host_app] = i


def set_profile(i, manual=False):
    """Make profile i current. manual = picked by hand (runs onEnter)."""
    global cur, value_n, value_text
    if manual:
        remember(i)
    if i == cur:
        if manual:
            toast(">" + PROFILES[i][P_NAME])
        return
    shuttle_stop()
    cur = i
    if microcontroller.nvm[0] != i:
        microcontroller.nvm[0] = i
    for n in range(7):
        overrides[n] = None
    for n in range(6):
        inverted[n] = False
    value_n = None
    value_text = None
    p = PROFILES[i]
    send("PROFILE %s %s" % (p[P_ID], p[P_NAME]))
    toast(">" + p[P_NAME])
    if manual and p[P_ENTER] and host_connected(time.monotonic()) and matches(p, host_app):
        run(p[P_ENTER])


# ---- actions ----
def shuttle_apply():
    kbd.send(Keycode.K)
    for _ in range(abs(shuttle_speed)):
        kbd.send(Keycode.L if shuttle_speed > 0 else Keycode.J)


def shuttle_stop():
    global shuttle_speed
    if shuttle_speed:
        shuttle_speed = 0
        try:
            kbd.send(Keycode.K)
        except OSError as e:
            print("HID:", e)


def type_text(s):
    global layout
    if layout is None:
        try:
            from adafruit_hid.keyboard_layout_us import KeyboardLayoutUS
            layout = KeyboardLayoutUS(kbd)
        except (ImportError, MemoryError) as e:
            print("text layout:", repr(e))
            toast("NO MEMORY")
            return
    try:
        layout.write(s)
    except ValueError as e:     # non-ASCII character
        print("text:", e)


def run(a):
    global shuttle_speed
    if a is None:
        return
    t = a[0]
    try:
        if t == A_KEYS:
            kbd.send(*a[1])
        elif t == A_MEDIA:
            cc.send(a[1])
        elif t == A_TEXT:
            type_text(a[1])
        elif t == A_SHUTTLE:
            if a[1] == 0:
                shuttle_speed = 0
            else:
                shuttle_speed = max(-4, min(4, shuttle_speed + a[1]))
            shuttle_apply()
        elif t == A_PROFILE:
            to = a[1]
            if to == "next":
                i = (cur + 1) % len(PROFILES)
            elif to == "prev":
                i = (cur - 1) % len(PROFILES)
            else:
                i = profile_index(to)
            if i is None:
                toast("NO PROFILE")
            else:
                set_profile(i, manual=True)
        elif t == A_MULTI:
            first = True
            for step in a[1]:
                if not first and a[2]:
                    time.sleep(a[2])
                first = False
                run(step)
        elif t == A_HOST:
            if host_connected(time.monotonic()):
                send("RUN " + a[1])
            else:
                toast("NO APP")
    except OSError as e:
        print("HID:", e)     # host asleep or USB busy: drop it


def fire_key(k, now):
    global confirm_key
    spec = PROFILES[cur][P_KEYS][k]
    if spec[4]:     # confirm: needs a second tap within 1 s
        if confirm_key == k and now < confirm_until:
            confirm_key = None
        else:
            arm_confirm(k, now)
            return
    do_tap(k, spec)


def do_tap(k, spec):
    """Tap of key k (spec = its tuple) or of the knob (k == KNOB, spec = knob tuple)."""
    global flash_until
    if k == KNOB:
        flash_until = time.monotonic() + 0.15
        run(spec[5])
    else:
        toast(overrides[k] if (overrides[k] and spec[1] == spec[0]) else spec[1])
        run(spec[2])


def flush_tap():
    """Fire the single tap that was waiting for a double tap."""
    global pending
    if pending:
        k, spec = pending
        pending = None
        do_tap(k, spec)


def arm_confirm(k, now):
    global confirm_key, confirm_until
    confirm_key = k
    confirm_until = now + CONFIRM_TIME
    toast("AGAIN?", CONFIRM_TIME)


# --------------------------------------------------------------------------
# HOST PROTOCOL
# --------------------------------------------------------------------------
def send_hello():
    # FS: profiles can be sent over this port (the drive is hidden, see boot.py / padfs.py)
    send("CUTPAD 2 %s %d%s" % (FW_VERSION, len(PROFILES), " FS" if padfs.writable() else ""))


def slot_index(s):
    if s == "knob":
        return 6
    if len(s) == 1 and "0" <= s <= "5":
        return int(s)
    return None


def parse_value(arg):
    """VALUE argument -> (n or None, text), or None if invalid."""
    bits = arg.split(" ", 1)
    text = bits[1].strip()[:10] if len(bits) > 1 else ""
    if not text:
        return None
    n = bits[0]
    if n == "-":
        return (None, text)
    if not n.isdigit() or len(n) > 3 or int(n) > 100:
        return None
    return (int(n), text)


def on_host_line(line, now):
    global host_seen, host_app, pinned, value_n, value_text
    if not line:
        return
    parts = line.split(" ", 1)
    cmd = parts[0]
    arg = parts[1] if len(parts) > 1 else ""
    if DEBUG and cmd == "SIM":   # test aid (not a heartbeat): SIM <0-5|knob> DOWN|UP, SIM TURN <n>
        bits = arg.split(" ")
        if bits[0] == "TURN":
            on_turn(int(bits[1]), now)
        else:
            on_switch(KNOB if bits[0] == "knob" else int(bits[0]), bits[1] == "DOWN", now)
        return
    host_seen = now
    if cmd == "APP":
        if arg and arg != host_app:
            host_app = arg
            if pinned is None:
                i = profile_for_app(arg)
                if i != cur:
                    poke(now, False)   # visible change: resets idle, does not wake
                set_profile(i)
    elif cmd == "HELLO":
        send_hello()
        p = PROFILES[cur]
        send("PROFILE %s %s" % (p[P_ID], p[P_NAME]))
        for e in load_errors:
            send("ERR " + e)
        if slept:
            send("SLEEP 1")
    elif cmd == "PROFILE" or cmd == "PIN":
        i = profile_index(arg.strip())
        if i is None:
            send("ERR unknown profile " + arg)
        elif cmd == "PIN":
            if pinned != i or cur != i:
                poke(now)         # PIN is re-sent; only a real change wakes
            pinned = i
            set_profile(i)
        else:
            poke(now)
            set_profile(i)
            remember(i)
    elif cmd == "UNPIN":
        if pinned is not None:
            pinned = None
            if host_app:
                i = profile_for_app(host_app)
                if i != cur:
                    poke(now)
                set_profile(i)
    elif cmd == "SLEEP":          # the Mac slept or locked: its own screen (macSleepScreen)
        if scr < S_SAVER or preview_end or (scr == S_SAVER and saver_now != mac_saver):
            go_sleep(now, mac_saver)
    elif cmd == "WAKE":
        wake(now)
    elif cmd == "SAVER":
        bits = arg.split()
        sec = bits[1] if len(bits) > 1 else "10"
        if not bits or bits[0] not in SAVERS or not sec.isdigit() or not 0 < int(sec) <= 600:
            send("ERR bad SAVER " + arg[:40])
        else:
            go_sleep(now, bits[0], int(sec))
    elif cmd == "BOOTANIM":
        wake(now)
        boot_animation()
        poke(time.monotonic())
    elif cmd == "LABEL":
        bits = arg.split(" ", 1)
        n = slot_index(bits[0])
        if n is None:
            send("ERR bad slot " + bits[0])
        else:
            text = bits[1] if len(bits) > 1 else ""
            overrides[n] = text[:7] or None
    elif cmd == "STATE":
        bits = arg.split(" ")
        n = slot_index(bits[0])
        if n is None or n > 5 or len(bits) < 2:
            send("ERR bad STATE " + arg)
        else:
            inverted[n] = bits[1] == "1"
    elif cmd == "VALUE":
        if not arg:
            v = (None, None)
        else:
            v = parse_value(arg)
            if v is None:
                send("ERR bad VALUE " + arg[:40])
        if v is not None:
            if v[0] != value_n or v[1] != value_text:
                poke(now, False)   # a changed VALUE resets idle, does not wake
            value_n, value_text = v
    elif cmd == "KEYS":
        # Host asks the pad to type a chord, e.g. "KEYS CMD D" (meeting fallback, §8).
        try:
            codes = tuple(keycode(n) for n in arg.split())
        except ValueError:
            codes = ()
        if not codes or len(codes) > 6:
            send("ERR bad KEYS " + arg[:40])
        else:
            run((A_KEYS, codes))
    elif cmd == "TOAST":
        poke(now)
        toast(arg[:10])
    elif cmd == "RELOAD":
        supervisor.reload()
    elif cmd in padfs.COMMANDS:   # profile transfer, drive (padfs.py)
        r = padfs.host(cmd, arg, now, serial, send)
        if r:
            toast(padfs.TOASTS[r], 10 if r == 1 else ERROR_TOAST_TIME)
        if r > 2:                 # written / drive marked: show it, then restart
            draw(now)
            display.refresh(minimum_frames_per_second=0)
            time.sleep(0.3)
            if r == 3:
                supervisor.reload()
            microcontroller.reset()
    elif cmd == "MEM":   # debug aid: prints to the console only
        padfs.print_mem()


def poll_host(now):
    global rx
    if padfs._f is not None:
        padfs.check_timeout(now, send)
    if not serial or not serial.in_waiting:
        return
    rx += serial.read(serial.in_waiting)
    while b"\n" in rx:
        line, rx = rx.split(b"\n", 1)
        try:
            on_host_line(line.decode().strip(), now)
        except Exception as e:   # bad line must not kill the pad; log it
            print("host line error:", repr(e))
    if len(rx) > 1024:
        rx = b""


# --------------------------------------------------------------------------
# DRAW
# --------------------------------------------------------------------------
def knob_label(p):
    if p is PROFILES[cur] and overrides[6]:
        return overrides[6]
    return p[P_KNOB][0]


dbg_mid = None   # DEBUG: last (middle text, bar width) printed


def draw(now):
    global dbg_mid
    p = PROFILES[cur]
    shown = PROFILES[preview_i] if preview_i is not None else p
    set_text(title, shown[P_NAME])
    right = "PIN" if (pinned is not None and preview_i is None) else knob_label(shown)
    set_text(status, ("*" if host_connected(now) else "") + right)

    hint_key = None
    for k, t in held.items():
        if k < 6 and now - t >= SCRUB_SHOW_AFTER and p[P_KEYS][k][3]:
            hint_key = k

    bar_w = -1      # -1 = bar hidden, else fill width in px
    if preview_i is not None:
        set_text(big, "< %s >" % shown[P_NAME])
        set_text(small, "only profile here" if len(pick) < 2 else
                 "%d/%d release to pick" % (pick_at + 1, len(pick)))
    elif knob_down_at is not None and now - knob_down_at >= knob_tap_max:
        set_text(big, "LAYER?")
        set_text(small, "turn to choose")
    elif now < toast_until:
        set_text(big, toast_text[:10])
        set_text(small, "")
    elif hint_key is not None:
        set_text(big, p[P_KEYS][hint_key][3][0])
        set_text(small, "turn knob")
    elif shuttle_speed:
        set_text(big, (">" if shuttle_speed > 0 else "<") * abs(shuttle_speed))
        set_text(small, "shuttle")
    elif value_text is not None:
        set_text(big, value_text)
        set_text(small, "")
        if value_n is not None:
            bar_w = (BAR_IN * value_n + 50) // 100
    else:
        set_text(big, knob_label(p))
        set_text(small, "built-in profile" if using_builtin else "")

    if bar is not None:
        if bar_w < 0:
            if not bar.hidden:
                bar.hidden = True
        else:
            if bar.hidden:
                bar.hidden = False
            if bar_w == 0:
                if not bar_fill.hidden:
                    bar_fill.hidden = True
            else:
                if bar_fill.width != bar_w:
                    bar_fill.width = bar_w
                if bar_fill.hidden:
                    bar_fill.hidden = False
    if DEBUG and (big.text, bar_w) != dbg_mid:
        dbg_mid = (big.text, bar_w)
        print("MID %r bar %d" % dbg_mid)

    for n in range(6):
        lbl = grid[n]
        if shown is p:
            set_text(lbl, overrides[n] or p[P_KEYS][n][0])
            inv = inverted[n]
        else:
            set_text(lbl, shown[P_KEYS][n][0])
            inv = False
        if inv != grid_inv[n]:
            grid_inv[n] = inv
            lbl.background_color = 0xFFFFFF if inv else None
            lbl.color = 0x000000 if inv else 0xFFFFFF
    display.refresh(minimum_frames_per_second=0)


led_color = None


def update_led(now):
    global led_color
    if scr >= S_SAVER and led_sleep and not preview_end:
        c = 0                     # asleep: LED off (ledSleep)
    elif preview_i is not None:
        c = PROFILES[preview_i][P_COLOR]
    elif shuttle_speed:
        c = 0x00FF00 if shuttle_speed > 0 else 0xFF3C00
    elif now < flash_until:
        c = 0xFFFFFF
    else:
        c = PROFILES[cur][P_COLOR]
    if c != led_color:
        led_color = c
        pixel[0] = c


# --------------------------------------------------------------------------
# SCREEN SLEEP (screensavers and the boot animation are in lib/screensaver.mpy;
# without it the panel just turns off at screenSleepSec)
# --------------------------------------------------------------------------

S_AWAKE = const(0)
S_DIM = const(1)
S_SAVER = const(2)
S_OFF = const(3)
scr = S_AWAKE
saver = None              # running saver (from the screensaver module), or None
saver_next = 0.0
saver_now = ""            # the name go_sleep started ("cycle" included)
cycle_i = -1              # "cycle": index into CYCLE of the running saver
cycle_sec = 0             # > 0 while cycling: seconds per saver
cycle_at = 0.0            # when to switch to the next saver
preview_end = 0.0         # > 0 while a SAVER preview runs (not a real sleep)
slept = False             # real sleep reported to the host (SLEEP 1)
last_activity = 0.0
wake_grace = 0.0
swallow = 0               # bitmask of switches pressed while asleep (release ignored too)
blank = None              # empty root group, only if display.sleep() is missing


def set_contrast(v):
    try:
        display.brightness = v
    except (AttributeError, ValueError, RuntimeError, NotImplementedError):
        pass


def panel_off():
    global blank
    try:
        display.sleep()
        return
    except AttributeError:
        pass
    if blank is None:
        blank = displayio.Group()
    display.root_group = blank
    set_contrast(0)
    display.refresh(minimum_frames_per_second=0)


def panel_on():
    try:
        display.wake()
    except AttributeError:
        pass


def make_saver(name):
    """A new saver object, or None if there's not enough RAM."""
    if ss is None:
        return None
    gc.collect()
    try:
        return ss.make(name)
    except MemoryError:
        gc.collect()
        return None


def drop_saver():
    """Stop the saver / turn the panel back on, showing the normal UI group."""
    global saver, scr, cycle_sec
    cycle_sec = 0
    if saver is not None or scr == S_OFF:
        display.root_group = root
    if saver is not None:
        saver = None
        gc.collect()
    if scr == S_OFF:
        panel_on()
    scr = S_AWAKE


def go_sleep(now, name=None, preview=0):
    """Start the screensaver `name` (default: the configured one). preview =
    seconds for a SAVER preview (not reported as sleep, LED stays on)."""
    global saver, scr, saver_next, preview_end, slept, cycle_i, cycle_sec, cycle_at, saver_now
    drop_saver()
    if preview:
        preview_end = now + preview
        set_contrast(CONTRAST)
    else:
        preview_end = 0.0
        set_contrast(CONTRAST_DIM)
        if not slept:
            slept = True
            send("SLEEP 1")
    name = name or saver_name
    saver_now = name
    if name == "cycle":
        cycle_i = (cycle_i + 1) % len(CYCLE)
        name = CYCLE[cycle_i]
        cycle_sec = CYCLE_PREVIEW_SEC if preview else CYCLE_SEC
        cycle_at = now + cycle_sec
    if name != "off":
        saver = make_saver(name)
    if saver is None:
        scr = S_OFF
        panel_off()
    else:
        scr = S_SAVER
        display.root_group = saver.group
        saver_next = now


def next_saver(now):
    """"cycle": replace the running saver with the next one of CYCLE."""
    global saver, scr, saver_next, cycle_i, cycle_at
    display.root_group = root     # let go of the old saver's group (no refresh yet)
    saver = None
    cycle_i = (cycle_i + 1) % len(CYCLE)
    saver = make_saver(CYCLE[cycle_i])
    if saver is None:
        scr = S_OFF
        panel_off()
        return
    display.root_group = saver.group
    saver_next = now
    cycle_at = now + cycle_sec


def go_off():
    global scr, slept
    drop_saver()
    scr = S_OFF
    panel_off()
    if not slept:
        slept = True
        send("SLEEP 1")


def wake(now):
    """Back to the normal UI at full contrast; resets the idle timer."""
    global scr, preview_end, slept, last_activity, last_draw, led_color
    if scr != S_AWAKE or preview_end:
        set_contrast(CONTRAST)
    if scr >= S_SAVER:
        drop_saver()
        last_draw = 0.0           # redraw now
        led_color = None          # repaint the LED
    scr = S_AWAKE
    preview_end = 0.0
    last_activity = now
    if slept:
        slept = False
        send("SLEEP 0")


def poke(now, wake_up=True):
    """Visible activity: resets idle (undims). wake_up also ends sleep;
    otherwise activity while asleep is ignored."""
    global last_activity, scr
    if scr >= S_SAVER:
        if wake_up:
            wake(now)
        return
    last_activity = now
    if scr == S_DIM:
        scr = S_AWAKE
        set_contrast(CONTRAST)


def screen_tick(now):
    global scr, saver_next
    if preview_end:
        if now >= preview_end:
            wake(now)
            return
    else:
        idle = now - last_activity
        if off_sec and idle >= off_sec:
            if scr != S_OFF:
                go_off()
        elif scr < S_SAVER and sleep_sec and idle >= sleep_sec:
            go_sleep(now)
        elif scr == S_AWAKE and dim_sec and idle >= dim_sec:
            scr = S_DIM
            set_contrast(CONTRAST_DIM)
    if cycle_sec and saver is not None and now >= cycle_at:
        next_saver(now)
    if saver is not None and now >= saver_next:
        saver.step()
        saver_next = now + saver.period
        display.refresh(minimum_frames_per_second=0)


def boot_animation():
    """Boot animation from the screensaver module (~1.2 s, blocking)."""
    if ss is None:
        return
    set_contrast(CONTRAST)
    try:
        ss.boot_animation(display, FW_VERSION)
    except MemoryError:
        pass
    display.root_group = root
    gc.collect()



# --------------------------------------------------------------------------
# MAIN LOOP
# --------------------------------------------------------------------------
last_draw = 0.0
if boot_anim:
    boot_animation()
gc.collect()
print("CUTPAD %s ready: %d profiles, free %d, alloc %d" % (
    FW_VERSION, len(PROFILES), gc.mem_free(), gc.mem_alloc()))
send_hello()
for e in load_errors:
    send("ERR " + e)
if using_builtin or load_errors:
    toast("PROFILE ERR", ERROR_TOAST_TIME)
elif not boot_anim:
    toast(">" + PROFILES[cur][P_NAME])   # after the animation the header says it
last_activity = time.monotonic()

def on_switch(k, pressed, now):
    """Key (0-5) or knob button (KNOB) pressed/released.
    A key/knob with a double action does not tap at once: a short release
    sets `pending`, and the next press within doubleTapMs fires the double
    (its release is ignored); otherwise the tap fires when the window ends
    or when anything else is pressed or turned."""
    global knob_down_at, knob_turned, preview_i, pending, pending_until, flash_until, pick
    p = PROFILES[cur]
    if k == KNOB:
        send("EV KNOB DOWN" if pressed else "EV KNOB UP")
    else:
        send("EV KEY %d %s" % (k, "DOWN" if pressed else "UP"))
        stats[0] += pressed
    if pressed and pending:
        if pending[0] == k and now < pending_until:
            spec = pending[1]
            pending = None
            if k == KNOB:
                flash_until = now + 0.15
                run(spec[6])         # doublePress
            else:
                toast(spec[6])
                run(spec[5])         # double
            return                   # not marked held: the release is ignored
        flush_tap()
    if k == KNOB:
        if pressed:
            knob_down_at = now
            knob_turned = False
        elif knob_down_at is not None:
            kn = p[P_KNOB]
            if preview_i is not None:
                i = preview_i
                preview_i = None
                if len(pick) > 1:      # only the current profile here: nothing to do
                    set_profile(i, manual=True)
            elif not knob_turned and now - knob_down_at < knob_tap_max:
                if shuttle_speed:
                    shuttle_stop()
                elif kn[6]:
                    pending = (KNOB, kn)
                    pending_until = now + double_tap
                else:
                    do_tap(KNOB, kn)
            preview_i = None
            pick = None
            knob_down_at = None
        return
    spec = p[P_KEYS][k]
    if pressed:
        held[k] = now
        if not spec[3] and not spec[5]:   # plain key: tap fires on press
            fire_key(k, now)
    elif k in held:
        t = held.pop(k)
        if k in used_scrub:
            used_scrub.discard(k)
            if spec[3][3]:
                shuttle_stop()
        elif spec[5]:                     # double key: wait for a second tap
            if now - t < knob_tap_max:
                pending = (k, spec)
                pending_until = now + double_tap
        elif spec[3]:                     # hold key: tap fires on release if not turned
            fire_key(k, now)


def on_turn(steps, now):
    global knob_turned, preview_i, last_step_at, quiet_turn, pick, pick_at
    send("EV KNOB %s%d" % ("+" if steps > 0 else "", steps))
    stats[1] += abs(steps)
    flush_tap()                  # a waiting single tap goes first
    fast = (now - last_step_at) < fast_spin
    last_step_at = now
    p = PROFILES[cur]
    if knob_down_at is not None:
        # knob held + turn: choose a profile
        knob_turned = True
        if preview_i is None:
            pick = picker_list(now)
            pick_at = pick.index(cur)
        pick_at = (pick_at + (1 if steps > 0 else -1)) % len(pick)
        preview_i = pick[pick_at]
        return
    scrub_key = None
    for k in held:
        if p[P_KEYS][k][3]:
            scrub_key = k
    if scrub_key is not None:
        used_scrub.add(scrub_key)
        hold = p[P_KEYS][scrub_key][3]
        act = hold[2] if steps > 0 else hold[1]
    else:
        kn = p[P_KNOB]
        if steps > 0:
            act = kn[4] if (fast and kn[4]) else kn[2]
        else:
            act = kn[3] if (fast and kn[3]) else kn[1]
    quiet_turn = scrub_key is None   # plain knob turn: VALUE stays on screen
    try:
        for _ in range(abs(steps)):
            run(act)
    finally:
        quiet_turn = False


while True:
    now = time.monotonic()
    poll_host(now)
    event = switches.events.get()
    while event:
        k = event.key_number
        bit = 1 << k
        if event.pressed and scr >= S_SAVER:
            swallow |= bit        # asleep: this press (and its release) only wakes
            wake(now)
            wake_grace = now + WAKE_GRACE
        elif swallow & bit:
            if not event.pressed:
                swallow &= ~bit
        else:
            poke(now)
            on_switch(k, event.pressed, now)
        event = switches.events.get()
    pos = encoder.position
    if pos != last_pos:
        steps = pos - last_pos
        last_pos = pos
        if scr >= S_SAVER:
            wake(now)
            wake_grace = now + WAKE_GRACE
        elif now < wake_grace:
            pass                  # rest of the turn that woke the pad: dropped
        else:
            poke(now)
            on_turn(steps, now)
    if pending and now >= pending_until:
        flush_tap()
    screen_tick(now)
    update_led(now)
    if scr < S_SAVER and now - last_draw > 0.05:
        draw(now)
        last_draw = now
