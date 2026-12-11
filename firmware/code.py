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
# IDLE  dim after screenDimSec, screensaver after screenSleepSec, panel off
#       after screenOffSec. Input while asleep only wakes the screen.
#
# Pins: keys B1..B6 = D10 D9 D8 D3 D6 D7 · encoder A/B = D0 D1 · knob btn = D2
#       OLED SDA/SCL = D4/D5
# ===============================================================

import gc
import json
import time
import random
import array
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

FW_VERSION = "2.3.0"
DEBUG = False            # True enables the SIM test command
PROFILES_PATH = "/profiles.json"

TOAST_TIME = 0.7
ERROR_TOAST_TIME = 3.0
HOST_TIMEOUT = 6.0
CONFIRM_TIME = 1.0
SCRUB_SHOW_AFTER = 0.25
LOAD_RESERVE = 40960     # bytes held back while loading profiles (display + runtime)
CONTRAST = 1.0           # OLED contrast when awake (display.brightness)
CONTRAST_DIM = 0.05      # dimmed and while the screensaver runs
WAKE_GRACE = 0.4         # knob turns this soon after a wake (or a swallowed turn) are ignored
SAVERS = ("snake", "bounce", "stars", "off")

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
P_KNOB = const(5)      # (label, left, right, fastLeft, fastRight, press)
P_KEYS = const(6)      # 6 x (label, toast, tap, hold, confirm)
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
# PROFILE COMPILER
# --------------------------------------------------------------------------
def keycode(name):
    v = getattr(Keycode, KEY_ALIAS.get(name, name), None) if isinstance(name, str) else None
    if not isinstance(v, int) or not 0 < v < 256:
        raise ValueError("bad key %r" % (name,))
    return v


def compile_action(a, depth=0):
    if a is None:
        return None
    if not isinstance(a, dict):
        raise ValueError("action is not an object")
    t = a.get("type")
    if t == "none":
        return None
    if t == "keys":
        ks = a.get("keys")
        if not isinstance(ks, list) or not ks or len(ks) > 10:
            raise ValueError("keys must be a non-empty list")
        return (A_KEYS, bytes([keycode(k) for k in ks]))
    if t == "media":
        code = a.get("code")
        v = getattr(ConsumerControlCode, code, None) if isinstance(code, str) else None
        if not isinstance(v, int):
            raise ValueError("bad media code %r" % (code,))
        return (A_MEDIA, v)
    if t == "text":
        s = a.get("text")
        if not isinstance(s, str):
            raise ValueError("text must be a string")
        return (A_TEXT, s)
    if t == "shuttle":
        step = a.get("step")
        if not isinstance(step, int):
            raise ValueError("shuttle step must be an int")
        return (A_SHUTTLE, max(-1, min(1, step)))
    if t == "profile":
        to = a.get("to")
        if not isinstance(to, str) or not to:
            raise ValueError("profile.to must be a string")
        return (A_PROFILE, to)
    if t == "multi":
        steps = a.get("steps")
        if not isinstance(steps, list) or depth > 2:
            raise ValueError("multi.steps must be a list (max depth 3)")
        delay = a.get("delayMs", 40)
        if not isinstance(delay, (int, float)):
            delay = 40
        out = []
        for s in steps:
            c = compile_action(s, depth + 1)
            if c is not None:
                out.append(c)
        return (A_MULTI, tuple(out), max(0, min(2000, delay)) / 1000)
    if t == "host":
        if not isinstance(a.get("action"), str):
            raise ValueError("host.action must be a string")
        return (A_HOST, json.dumps(a, separators=(",", ":")))
    raise ValueError("unknown action type %r" % (t,))


ACTION_CACHE = {}   # load-time only: equal compiled actions are stored once
CACHE_MAX = 400     # keeps the dict small (big dicts need big contiguous blocks)


def intern(x):
    if len(ACTION_CACHE) < CACHE_MAX:
        return ACTION_CACHE.setdefault(x, x)
    return ACTION_CACHE.get(x, x)


def safe_action(a, where):
    try:
        c = compile_action(a)
        return intern(c) if c is not None else None
    except (ValueError, TypeError, KeyError, AttributeError) as e:
        load_error("%s: %s" % (where, e))
        return None


def parse_color(c):
    if isinstance(c, str) and len(c) == 7 and c[0] == "#":
        try:
            return int(c[1:], 16)
        except ValueError:
            pass
    return 0


def text_field(v, n):
    return intern(v[:n]) if isinstance(v, str) else ""


def compile_key(k, where):
    if not isinstance(k, dict):
        if k is not None:
            load_error(where + ": key is not an object")
        return ("", "", None, None, False)
    lbl = text_field(k.get("label"), 7)
    toast_txt = text_field(k.get("toast"), 10) or lbl
    tap = safe_action(k.get("tap"), where + ".tap")
    hold = k.get("hold")
    if hold is not None:
        if isinstance(hold, dict):
            left = safe_action(hold.get("left"), where + ".hold.left")
            right = safe_action(hold.get("right"), where + ".hold.right")
            is_shuttle = ((left is not None and left[0] == A_SHUTTLE)
                          or (right is not None and right[0] == A_SHUTTLE))
            hold = intern((text_field(hold.get("name"), 10), left, right, is_shuttle))
        else:
            load_error(where + ".hold: not an object")
            hold = None
    return intern((lbl, toast_txt, tap, hold, k.get("confirm") is True))


def compile_profile(p, n):
    if not isinstance(p, dict):
        raise ValueError("profile %d is not an object" % n)
    pid = p.get("id")
    if not isinstance(pid, str) or not pid:
        raise ValueError("profile %d has no id" % n)
    name = text_field(p.get("name"), 10) or pid[:10].upper()
    apps = p.get("apps") or []
    if not isinstance(apps, list):
        load_error(pid + ".apps: not a list")
        apps = []
    apps = intern(tuple(a for a in apps if isinstance(a, str) and a))
    on_enter = safe_action(p.get("onEnter"), pid + ".onEnter")
    knob = p.get("knob")
    if not isinstance(knob, dict):
        load_error(pid + ".knob: missing")
        knob = {}
    turn = knob.get("turn")
    if not isinstance(turn, dict):
        turn = {}
    knob_t = intern((
        text_field(knob.get("label"), 7),
        safe_action(turn.get("left"), pid + ".knob.left"),
        safe_action(turn.get("right"), pid + ".knob.right"),
        safe_action(turn.get("fastLeft"), pid + ".knob.fastLeft"),
        safe_action(turn.get("fastRight"), pid + ".knob.fastRight"),
        safe_action(knob.get("press"), pid + ".knob.press"),
    ))
    raw = p.get("keys")
    if not isinstance(raw, list):
        load_error(pid + ".keys: not a list")
        raw = []
    elif len(raw) != 6:
        load_error("%s.keys: %d keys, expected 6" % (pid, len(raw)))
    keys_t = tuple(compile_key(raw[i] if i < len(raw) else None, "%s.keys[%d]" % (pid, i))
                   for i in range(6))
    return (pid, name, apps, parse_color(p.get("color")), on_enter, knob_t, keys_t)


def builtin_profiles():
    vol_dn = (A_MEDIA, ConsumerControlCode.VOLUME_DECREMENT)
    vol_up = (A_MEDIA, ConsumerControlCode.VOLUME_INCREMENT)
    play = (A_MEDIA, ConsumerControlCode.PLAY_PAUSE)

    def k(lbl, toast_txt, act):
        return (lbl, toast_txt, act, None, False)
    return [("desktop", "DESKTOP", (), 0x000000, None,
             ("VOLUME", vol_dn, vol_up, None, None, play),
             (k("PREV", "PREV", (A_MEDIA, ConsumerControlCode.SCAN_PREVIOUS_TRACK)),
              k("PLAY", "PLAY/PAUSE", play),
              k("NEXT", "NEXT", (A_MEDIA, ConsumerControlCode.SCAN_NEXT_TRACK)),
              k("MUTE", "MUTE", (A_MEDIA, ConsumerControlCode.MUTE)),
              k("VOL-", "VOL -", vol_dn),
              k("VOL+", "VOL +", vol_up)))]


# Settings (overridden from profiles.json)
brightness = 0.15
fast_spin = 0.035
knob_tap_max = 0.45
fallback_id = "desktop"
using_builtin = False
boot_anim = True       # bootAnimation
dim_sec = 30           # screenDimSec, 0 = never
sleep_sec = 120        # screenSleepSec, 0 = never
off_sec = 1800         # screenOffSec, 0 = never
saver_name = "snake"   # screenSaver, one of SAVERS
led_sleep = True       # ledSleep


def int_setting(st, key, default, hi):
    v = st.get(key)
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        return int(max(0, min(hi, v)))
    return default


def apply_settings(st):
    global brightness, fast_spin, knob_tap_max, fallback_id
    global boot_anim, dim_sec, sleep_sec, off_sec, saver_name, led_sleep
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
    v = st.get("fallbackProfile")
    if isinstance(v, str) and v:
        fallback_id = v
    v = st.get("bootAnimation")
    if isinstance(v, bool):
        boot_anim = v
    v = st.get("ledSleep")
    if isinstance(v, bool):
        led_sleep = v
    v = st.get("screenSaver")
    if v in SAVERS:
        saver_name = v
    dim_sec = int_setting(st, "screenDimSec", dim_sec, 3600)
    sleep_sec = int_setting(st, "screenSleepSec", sleep_sec, 7200)
    off_sec = int_setting(st, "screenOffSec", off_sec, 86400)


def scan_json(f, on_member, on_profile):
    """Stream the top-level object of f (opened "rb") without building it whole.
    Each member value except "profiles" goes to on_member(key, text); each
    element of the "profiles" array goes to on_profile(text) as soon as it
    is complete, so only one profile's JSON is in RAM at a time.
    Works on bytes (int compares, no per-char allocation) for speed.
    Raises ValueError if the outer structure is not a complete object."""
    depth = 0
    in_str = False
    esc = False
    mode = 0      # 0 key, 1 value, 2 inside profiles array, 3 after it
    key = None
    buf = None    # pieces of the text being captured, or None
    started = False
    while True:
        chunk = f.read(512)
        if not chunk:
            break
        i0 = 0
        i = -1
        n = len(chunk)
        while True:
            i += 1
            if i >= n:
                break
            if in_str:
                # Jump over string contents with find().
                if esc:
                    esc = False
                    continue
                q = chunk.find(b'"', i)
                e = chunk.find(b"\\", i, n if q < 0 else q)
                if e >= 0:
                    i = e
                    esc = True
                elif q < 0:
                    i = n
                else:
                    i = q
                    in_str = False
                continue
            c = chunk[i]
            if depth == 0 and c != 123 and c not in (32, 9, 10, 13):
                raise ValueError("not a JSON object")
            if c == 34:                      # "
                in_str = True
            elif c == 123 or c == 91:        # { [
                depth += 1
                if depth == 1:
                    if c != 123 or started:
                        raise ValueError("top level is not an object")
                    started = True
                    buf = []
                    i0 = i + 1
                elif depth == 3 and mode == 2:
                    buf = []
                    i0 = i
            elif c == 125 or c == 93:        # } ]
                depth -= 1
                if depth == 2 and mode == 2 and buf is not None:
                    buf.append(chunk[i0:i + 1])
                    on_profile(b"".join(buf).decode())
                    buf = None
                elif depth == 1 and mode == 2:
                    mode = 3
                    buf = []
                    i0 = i + 1
                elif depth == 0:
                    if mode == 1:
                        buf.append(chunk[i0:i])
                        on_member(key, b"".join(buf).decode())
                    return
                elif depth < 0:
                    raise ValueError("unbalanced")
            elif depth == 1:
                if c == 58 and mode == 0:    # :
                    buf.append(chunk[i0:i])
                    key = json.loads(b"".join(buf).decode())
                    if key == "profiles":
                        mode = 2
                        buf = None
                    else:
                        mode = 1
                        buf = []
                        i0 = i + 1
                elif c == 44:                # ,
                    if mode == 1:
                        buf.append(chunk[i0:i])
                        on_member(key, b"".join(buf).decode())
                    mode = 0
                    buf = []
                    i0 = i + 1
            elif depth == 2 and mode == 2 and c not in (32, 9, 10, 13, 44):
                raise ValueError("profiles must be a list of objects")
        if buf is not None:
            buf.append(chunk[i0:])
    raise ValueError("unexpected end of file" if started else "empty file")


def load_profiles():
    """Returns a list of compiled profiles (never empty)."""
    global using_builtin
    out = []
    ids = []
    state = {"n": 0}   # profiles seen in the file

    def on_member(key, text):
        if key == "settings":
            apply_settings(json.loads(text))

    def on_profile(text):
        n = state["n"]
        state["n"] = n + 1
        p = json.loads(text)
        pid = p.get("id") if isinstance(p, dict) else None
        if pid in ids:
            load_error("skipped duplicate id %s" % pid)
            return
        try:
            c = compile_profile(p, n)
        except (ValueError, TypeError, KeyError, AttributeError) as e:
            load_error("skipped: %s" % e)
            return
        ids.append(c[P_ID])
        out.append(c)

    try:
        with open(PROFILES_PATH, "rb") as f:
            scan_json(f, on_member, on_profile)
        if not state["n"]:
            load_error("no profiles, using built-in profile")
        elif not out:
            load_error("no valid profiles, using built-in profile")
    except OSError:
        load_error("missing, using built-in profile")
        out = []
    except ValueError as e:
        load_error("invalid JSON (%s), using built-in profile" % e)
        out = []
    except MemoryError:
        # Keep the profiles that fit (the reserve below keeps RAM for the rest
        # of the firmware); the ERR tells the app how many made it.
        ACTION_CACHE.clear()
        gc.collect()
        if out:
            load_error("too large for RAM, loaded first %d profiles" % len(out))
        else:
            load_error("too large for RAM, using built-in profile")
    ACTION_CACHE.clear()
    gc.collect()
    if not out:
        using_builtin = True
        out = builtin_profiles()
    # Warn about profile actions that point at unknown ids.
    for p in out:
        acts = [p[P_ENTER]] + list(p[P_KNOB][1:])
        for k in p[P_KEYS]:
            acts.append(k[2])
            if k[3]:
                acts.append(k[3][1])
                acts.append(k[3][2])
        for a in acts:
            if a and a[0] == A_PROFILE and a[1] not in ("next", "prev") and a[1] not in ids:
                load_error("%s: profile action to unknown id %s" % (p[P_ID], a[1]))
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
held = {}                 # key index -> press time
used_scrub = set()        # keys turned while held (no tap on release)
knob_down_at = None
knob_turned = False
toast_text = ""
toast_until = 0.0
flash_until = 0.0
confirm_key = None
confirm_until = 0.0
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
    toast(overrides[k] if (overrides[k] and spec[1] == spec[0]) else spec[1])
    run(spec[2])


def arm_confirm(k, now):
    global confirm_key, confirm_until
    confirm_key = k
    confirm_until = now + CONFIRM_TIME
    toast("AGAIN?", CONFIRM_TIME)


# --------------------------------------------------------------------------
# HOST PROTOCOL
# --------------------------------------------------------------------------
def send_hello():
    send("CUTPAD 2 %s %d" % (FW_VERSION, len(PROFILES)))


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
    elif cmd == "SLEEP":
        if scr < S_SAVER or preview_end:
            go_sleep(now)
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
    elif cmd == "MEM":   # debug aid: prints to the console only
        print_mem()


def print_mem():
    gc.collect()
    free, alloc = gc.mem_free(), gc.mem_alloc()
    # The CircuitPython heap grows on demand, so also probe what can be allocated.
    blocks = []
    total = 0
    size = 65536
    while size >= 256:
        try:
            blocks.append(bytearray(size))
            total += size
        except MemoryError:
            size //= 2
    largest = len(blocks[0]) if blocks else 0
    blocks = None
    gc.collect()
    print("MEM free %d alloc %d allocatable %d largest %d" % (free, alloc, total, largest))


def poll_host(now):
    global rx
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
        set_text(small, "release to select")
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
# SCREEN SLEEP, SCREENSAVERS, BOOT ANIMATION
# A saver is created when the screen goes to sleep and dropped on wake, so
# it only uses RAM while it runs (snake ~1.5 KB, stars ~1.3 KB). step()
# changes only what moved and never allocates; it runs from the main loop
# every `period` seconds.
# --------------------------------------------------------------------------
def palette2():
    pal = displayio.Palette(2)
    pal[0] = 0x000000
    pal[1] = 0xFFFFFF
    return pal


SN_W = const(32)        # snake grid: 32 x 16 cells of 4 x 4 px
SN_H = const(16)
SN_N = const(512)
SN_MAX = const(96)      # restart when the snake gets this long
SN_RING = const(128)    # body ring buffer size (> SN_MAX)
SN_STALL = const(600)   # restart after this many steps without food (loops)


class Snake:
    """Self-playing snake. Greedy towards the food, but only into cells that
    leave enough room (flood fill); otherwise the move with the most room."""
    period = 0.09

    def __init__(self, tg=None):
        self.occ = bytearray(SN_N)       # 1 = body
        self.seen = bytearray(SN_N)      # flood-fill marks (stamp per fill)
        self.stamp = 0
        self.q = array.array("H", range(SN_RING))    # flood queue
        self.body = array.array("H", range(SN_RING)) # ring: tail .. head
        self.group = None
        self.tg = tg
        if tg is None:
            # tiles: 0 blank, 1 body (3x3 block), 2 food (3x3 ring)
            tiles = displayio.Bitmap(12, 4, 2)
            for y in range(3):
                for x in range(3):
                    tiles[4 + x, y] = 1
                    if x != 1 or y != 1:
                        tiles[8 + x, y] = 1
            self.tg = displayio.TileGrid(tiles, pixel_shader=palette2(), width=SN_W,
                                         height=SN_H, tile_width=4, tile_height=4)
            self.group = displayio.Group()
            self.group.append(self.tg)
        self.reset()

    def reset(self):
        occ = self.occ
        tg = self.tg
        for i in range(SN_N):
            occ[i] = 0
            tg[i] = 0
        y = random.randrange(2, SN_H - 2)
        x = random.randrange(2, 10)
        for n in range(3):
            c = y * SN_W + x + n
            self.body[n] = c
            occ[c] = 1
            tg[c] = 1
        self.ti = 0
        self.hi = 2
        self.length = 3
        self.dir = 0                     # 0 right, 1 down, 2 left, 3 up
        self.hunger = 0
        self.dead = 0
        self.place_food()

    def place_food(self):
        occ = self.occ
        f = -1
        for _ in range(40):
            c = random.randrange(SN_N)
            if not occ[c]:
                f = c
                break
        if f < 0:
            for c in range(SN_N):
                if not occ[c]:
                    f = c
                    break
        self.food = f
        if f >= 0:
            self.tg[f] = 2

    def flood(self, s, cap):
        """Free cells reachable from s (s included), counting up to cap."""
        st = self.stamp + 1
        if st > 255:
            seen = self.seen
            for i in range(SN_N):
                seen[i] = 0
            st = 1
        self.stamp = st
        occ = self.occ
        seen = self.seen
        q = self.q
        seen[s] = st
        q[0] = s
        qh = 0
        qt = 1
        while qh < qt:
            c = q[qh]
            qh += 1
            x = c & 31
            for d in range(4):            # no tuples here: this runs per cell
                if d == 0:
                    if x == 0:
                        continue
                    n = c - 1
                elif d == 1:
                    if x == SN_W - 1:
                        continue
                    n = c + 1
                elif d == 2:
                    n = c - SN_W
                    if n < 0:
                        continue
                else:
                    n = c + SN_W
                    if n >= SN_N:
                        continue
                if not occ[n] and seen[n] != st:
                    seen[n] = st
                    q[qt] = n
                    qt += 1
                    if qt >= cap:
                        return qt
        return qt

    def choose(self):
        """Direction 0-3 for the next move, or -1 if every move is fatal."""
        h = self.body[self.hi]
        hx = h & 31
        hy = h >> 5
        f = self.food
        fx = f & 31
        fy = f >> 5
        tail = self.body[self.ti]
        cap = self.length + 4
        best = -1
        best_score = -1
        for d in range(4):
            if d == self.dir ^ 2:
                continue                  # no reversing into the neck
            if d == 0:
                if hx == SN_W - 1:
                    continue
                n = h + 1
            elif d == 2:
                if hx == 0:
                    continue
                n = h - 1
            elif d == 1:
                if hy == SN_H - 1:
                    continue
                n = h + SN_W
            else:
                if hy == 0:
                    continue
                n = h - SN_W
            free_tail = n == tail and n != f   # the tail moves away this step
            if self.occ[n] and not free_tail:
                continue
            if free_tail:
                space = cap
            else:
                space = self.flood(n, cap)
            dist = abs((n & 31) - fx) + abs((n >> 5) - fy)
            if space >= cap:
                score = 1000000 + (64 - dist) * 1000 + space
            else:
                score = space * 1000 + 64 - dist
            if score > best_score:
                best_score = score
                best = d
        return best

    def step(self):
        if self.dead:
            self.dead -= 1
            if not self.dead:
                self.reset()
            return
        d = self.choose()
        if d < 0 or self.food < 0 or self.hunger > SN_STALL:
            self.dead = 8                 # pause on the final frame, then restart
            return
        self.dir = d
        h = self.body[self.hi]
        if d == 0:
            n = h + 1
        elif d == 1:
            n = h + SN_W
        elif d == 2:
            n = h - 1
        else:
            n = h - SN_W
        if n == self.food:
            self.length += 1
            self.hunger = 0
            grow = True
        else:
            self.hunger += 1
            grow = False
            t = self.body[self.ti]        # move the tail first (head may take its cell)
            self.ti = (self.ti + 1) % SN_RING
            self.occ[t] = 0
            self.tg[t] = 0
        self.hi = (self.hi + 1) % SN_RING
        self.body[self.hi] = n
        self.occ[n] = 1
        self.tg[n] = 1
        if grow:
            if self.length >= SN_MAX:
                self.dead = 12
            else:
                self.place_food()


class Bounce:
    """CUTPAD logo drifting diagonally, bouncing off the edges."""
    period = 0.06

    def __init__(self):
        self.group = displayio.Group()
        lbl = label.Label(FONT, text="CUTPAD", color=0xFFFFFF,
                          anchor_point=(0.0, 0.0), anchored_position=(0, 0))
        self.group.append(lbl)
        bb = lbl.bounding_box
        self.xmax = max(1, 128 - bb[2])
        self.ymax = max(1, 64 - bb[3])
        self.group.x = random.randrange(self.xmax)
        self.group.y = random.randrange(self.ymax)
        self.dx = 1
        self.dy = 1

    def step(self):
        g = self.group
        x = g.x + self.dx
        y = g.y + self.dy
        if x <= 0 or x >= self.xmax:
            self.dx = -self.dx
        if y <= 0 or y >= self.ymax:
            self.dy = -self.dy
        g.x = max(0, min(self.xmax, x))
        g.y = max(0, min(self.ymax, y))


ST_N = const(32)


class Stars:
    """Parallax starfield drifting left (x in 1/4 px, speed 1-6 quarter px)."""
    period = 0.05

    def __init__(self):
        self.bmp = displayio.Bitmap(128, 64, 2)
        self.group = displayio.Group()
        self.group.append(displayio.TileGrid(self.bmp, pixel_shader=palette2()))
        self.x = [random.randrange(512) for _ in range(ST_N)]
        self.y = [random.randrange(64) for _ in range(ST_N)]
        self.v = [random.randrange(1, 7) for _ in range(ST_N)]
        self.p = [0] * ST_N               # pixel index drawn last frame

    def step(self):
        bmp = self.bmp
        for i in range(ST_N):
            bmp[self.p[i]] = 0
        for i in range(ST_N):
            x = self.x[i] - self.v[i]
            if x < 0:
                x += 512
                self.y[i] = random.randrange(64)
                self.v[i] = random.randrange(1, 7)
            self.x[i] = x
            n = self.y[i] * 128 + (x >> 2)
            bmp[n] = 1
            self.p[i] = n


S_AWAKE = const(0)
S_DIM = const(1)
S_SAVER = const(2)
S_OFF = const(3)
scr = S_AWAKE
saver = None              # running Snake/Bounce/Stars, or None
saver_next = 0.0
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


def drop_saver():
    """Stop the saver / turn the panel back on, showing the normal UI group."""
    global saver, scr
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
    global saver, scr, saver_next, preview_end, slept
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
    if name != "off":
        gc.collect()
        try:
            saver = Snake() if name == "snake" else Bounce() if name == "bounce" else Stars()
        except MemoryError:
            saver = None
            gc.collect()
    if saver is None:
        scr = S_OFF
        panel_off()
    else:
        scr = S_SAVER
        display.root_group = saver.group
        saver_next = now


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
    if saver is not None and now >= saver_next:
        saver.step()
        saver_next = now + saver.period
        display.refresh(minimum_frames_per_second=0)


def boot_animation():
    """CUTPAD wordmark wiped in left to right with an underline, then the
    firmware version (~1.2 s, blocking). Its objects are freed afterwards."""
    g = displayio.Group()
    g.append(label.Label(FONT, text="CUTPAD", color=0xFFFFFF, scale=3,
                         anchor_point=(0.5, 0.5), anchored_position=(64, 24)))
    ver = label.Label(FONT, text="v" + FW_VERSION, color=0xFFFFFF,
                      anchor_point=(0.5, 0.5), anchored_position=(64, 54))
    ver.hidden = True
    g.append(ver)
    cover = edge = line = None
    if vectorio is not None:
        cover = vectorio.Rectangle(pixel_shader=black, width=128, height=30, x=0, y=9)
        edge = vectorio.Rectangle(pixel_shader=white, width=2, height=30, x=0, y=9)
        line = vectorio.Rectangle(pixel_shader=white, width=1, height=2, x=10, y=42)
        g.append(cover)
        g.append(edge)
        g.append(line)
    set_contrast(CONTRAST)
    display.root_group = g
    if cover is not None:
        for i in range(1, 17):
            x = i * 8
            cover.x = x
            edge.x = min(126, x)
            line.width = max(1, (108 * i) // 16)
            display.refresh(minimum_frames_per_second=0)
            time.sleep(0.03)
        edge.hidden = True
    ver.hidden = False
    display.refresh(minimum_frames_per_second=0)
    time.sleep(0.6)
    display.root_group = root
    g = cover = edge = line = ver = None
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
    """Key (0-5) or knob button (KNOB) pressed/released."""
    global knob_down_at, knob_turned, preview_i, flash_until
    p = PROFILES[cur]
    if k == KNOB:
        send("EV KNOB DOWN" if pressed else "EV KNOB UP")
        if pressed:
            knob_down_at = now
            knob_turned = False
        elif knob_down_at is not None:
            if preview_i is not None:
                i = preview_i
                preview_i = None
                set_profile(i, manual=True)
            elif not knob_turned and now - knob_down_at < knob_tap_max:
                if shuttle_speed:
                    shuttle_stop()
                else:
                    flash_until = now + 0.15
                    run(p[P_KNOB][5])
            preview_i = None
            knob_down_at = None
        return
    send("EV KEY %d %s" % (k, "DOWN" if pressed else "UP"))
    spec = p[P_KEYS][k]
    if pressed:
        held[k] = now
        if not spec[3]:          # no hold: tap fires on press
            fire_key(k, now)
    elif k in held:
        del held[k]
        if spec[3]:
            if k in used_scrub:
                used_scrub.discard(k)
                if spec[3][3]:
                    shuttle_stop()
            else:                # hold key: tap fires on release if not turned
                fire_key(k, now)


def on_turn(steps, now):
    global knob_turned, preview_i, last_step_at, quiet_turn
    send("EV KNOB %s%d" % ("+" if steps > 0 else "", steps))
    fast = (now - last_step_at) < fast_spin
    last_step_at = now
    p = PROFILES[cur]
    if knob_down_at is not None:
        # knob held + turn: choose a profile
        knob_turned = True
        base = cur if preview_i is None else preview_i
        preview_i = (base + (1 if steps > 0 else -1)) % len(PROFILES)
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
            wake_grace = now + WAKE_GRACE   # still spinning after a wake: ignore
        else:
            poke(now)
            on_turn(steps, now)
    screen_tick(now)
    update_led(now)
    if scr < S_SAVER and now - last_draw > 0.05:
        draw(now)
        last_draw = now
