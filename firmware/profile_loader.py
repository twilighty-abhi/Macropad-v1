# CUTPAD profile loader (imported once by code.py at boot, then unloaded).
# Streams /profiles.json and compiles each profile into compact tuples
# (key names -> Keycode ints); the JSON dicts are dropped. Ships precompiled
# as lib/profile_loader.mpy (firmware/build_mpy.sh), so its code costs no RAM
# after boot and code.py stays small enough to compile on the device.
# The A_* / P_* numbers below must match code.py.
import gc
import json
from micropython import const
from adafruit_hid.keycode import Keycode
from adafruit_hid.consumer_control_code import ConsumerControlCode

A_KEYS = const(0)
A_MEDIA = const(1)
A_TEXT = const(2)
A_SHUTTLE = const(3)
A_PROFILE = const(4)
A_MULTI = const(5)
A_HOST = const(6)
P_ID = const(0)
P_ENTER = const(4)
P_KNOB = const(5)
P_KEYS = const(6)
PK_ALWAYS = const(0)   # P_PICK: when the profile is in the knob picker
PK_APP = const(1)
PK_NEVER = const(2)
PICKERS = {"always": PK_ALWAYS, "app": PK_APP, "never": PK_NEVER}

KEY_ALIAS = {"CMD": "GUI", "COMMAND": "GUI", "OPT": "ALT", "OPTION": "ALT",
             "CTRL": "CONTROL"}

_on_error = print     # set by load()


def load_error(text):
    _on_error(text)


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
        return ("", "", None, None, False, None, "")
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
    confirm = k.get("confirm") is True
    # double: fires on a second tap within doubleTapMs (not on confirm keys,
    # which already use the double tap); doubleToast "" = "<LABEL> X2".
    double = None if confirm else safe_action(k.get("double"), where + ".double")
    dtoast = ""
    if double is not None:
        dtoast = text_field(k.get("doubleToast"), 10) or intern((lbl + " X2")[:10])
    return intern((lbl, toast_txt, tap, hold, confirm, double, dtoast))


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
        safe_action(knob.get("doublePress"), pid + ".knob.doublePress"),
    ))
    raw = p.get("keys")
    if not isinstance(raw, list):
        load_error(pid + ".keys: not a list")
        raw = []
    elif len(raw) != 6:
        load_error("%s.keys: %d keys, expected 6" % (pid, len(raw)))
    keys_t = tuple(compile_key(raw[i] if i < len(raw) else None, "%s.keys[%d]" % (pid, i))
                   for i in range(6))
    # picker: "auto" (default) = always without apps, else only while one is frontmost
    pick = PICKERS.get(p.get("picker"), PK_APP if apps else PK_ALWAYS)
    return (pid, name, apps, parse_color(p.get("color")), on_enter, knob_t, keys_t, pick)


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


def load(path, on_settings, on_error):
    """Compiled profiles from the JSON file at path ([] if none are usable:
    the caller then uses its built-in profile). on_settings(dict) gets the
    "settings" object; on_error(text) every problem, already explained."""
    global _on_error
    _on_error = on_error
    out = []
    ids = []
    state = {"n": 0, "off": 0}   # profiles seen in the file, disabled ones

    def on_member(key, text):
        if key == "settings":
            on_settings(json.loads(text))

    def on_profile(text):
        n = state["n"]
        state["n"] = n + 1
        p = json.loads(text)
        pid = p.get("id") if isinstance(p, dict) else None
        if pid is not None and p.get("enabled") is False:
            state["off"] += 1     # kept on the Mac only (the app never sends these)
            return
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
        with open(path, "rb") as f:
            scan_json(f, on_member, on_profile)
        if state["n"] == state["off"]:
            load_error("no %sprofiles, using built-in profile" % ("enabled " if state["off"] else ""))
        elif not out:
            load_error("no valid profiles, using built-in profile")
    except OSError:
        load_error("missing, using built-in profile")
        out = []
    except ValueError as e:
        load_error("invalid JSON (%s), using built-in profile" % e)
        out = []
    except MemoryError:
        # Keep the profiles that fit (code.py holds back RAM for the rest of
        # the firmware while this runs); the ERR tells the app how many made it.
        ACTION_CACHE.clear()
        gc.collect()
        if out:
            load_error("too large for RAM, loaded first %d profiles" % len(out))
        else:
            load_error("too large for RAM, using built-in profile")
    ACTION_CACHE.clear()
    gc.collect()
    # Warn about profile actions that point at unknown ids.
    for p in out:
        acts = [p[P_ENTER]] + list(p[P_KNOB][1:])
        for k in p[P_KEYS]:
            acts.append(k[2])
            acts.append(k[5])
            if k[3]:
                acts.append(k[3][1])
                acts.append(k[3][2])
        for a in acts:
            if a and a[0] == A_PROFILE and a[1] not in ("next", "prev") and a[1] not in ids:
                load_error("%s: profile action to unknown id %s" % (p[P_ID], a[1]))
    return out
