# CUTPAD screensavers and boot animation (imported by code.py).
# Ships precompiled as lib/screensaver.mpy (firmware/build_mpy.sh): code.py is
# compiled on the device at every boot and has to stay small enough for that.
# code.py runs without this module (no savers: the panel turns off instead,
# no boot animation).
#
# A saver is created when the screen goes to sleep and dropped on wake, so
# it only uses RAM while it runs (snake ~1.5 KB, stars ~1.3 KB, life ~1.7 KB,
# matrix ~0.6 KB, pong ~1 KB, lines ~1.1 KB, fireworks ~1.8 KB). Each has a
# `group` (show it as display.root_group), a `period` in seconds and step(),
# which changes only what moved and never allocates; code.py calls it from
# the main loop every `period` seconds and refreshes the display.
import time
import random
import array
import displayio
import terminalio
from micropython import const
from adafruit_display_text import label

try:
    import vectorio
except ImportError:
    vectorio = None

FONT = terminalio.FONT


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


try:
    from bitmaptools import draw_line
except ImportError:
    draw_line = None


def bres_line(bmp, x0, y0, x1, y1, v):
    """Bresenham on a 128-wide 1-bit Bitmap (fallback without bitmaptools)."""
    dx = abs(x1 - x0)
    dy = -abs(y1 - y0)
    sx = 1 if x0 < x1 else -1
    sy = 128 if y0 < y1 else -128
    sy1 = 1 if y0 < y1 else -1
    err = dx + dy
    n = y0 * 128 + x0
    while True:
        bmp[n] = v
        if x0 == x1 and y0 == y1:
            return
        e2 = err * 2
        if e2 >= dy:
            err += dy
            x0 += sx
            n += sx
        if e2 <= dx:
            err += dx
            y0 += sy1
            n += sy


def bitmap2():
    """128 x 64 1-bit Bitmap and a Group showing it."""
    bmp = displayio.Bitmap(128, 64, 2)
    g = displayio.Group()
    g.append(displayio.TileGrid(bmp, pixel_shader=palette2()))
    return bmp, g


LF_W = const(32)        # life grid: 32 x 16 cells of 4 x 4 px, wrapping edges
LF_H = const(16)
LF_N = const(512)
LF_FLAT = const(30)     # reseed after this many gens with pop == pop 2 gens ago
LF_MAX = const(500)     # ... or after this many generations


class Life:
    """Conway's Game of Life from a random soup; reseeds when it dies,
    settles into still lifes / blinkers / gliders, or after LF_MAX gens.
    Bit-parallel: each row is two 16-bit words (cells 0-15, 16-31; bit i =
    cell i of the half), so a generation is ~1k small-int operations (no
    allocation: everything stays below 2**17) instead of 512 cell loops."""
    period = 0.12

    def __init__(self):
        self.rows = array.array("H", [0] * (LF_H * 2))    # row y = [2y], [2y+1]
        self.nxt = array.array("H", [0] * (LF_H * 2))
        self.lft = array.array("H", [0] * (LF_H * 2))     # each cell's left neighbour
        self.rgt = array.array("H", [0] * (LF_H * 2))     # ... and right neighbour
        self.bits = bytearray(256)                         # bits set in a byte
        for i in range(1, 256):
            self.bits[i] = (i & 1) + self.bits[i >> 1]
        tiles = displayio.Bitmap(8, 4, 2)
        for y in range(3):
            for x in range(3):
                tiles[(4 + x) + y * 8] = 1
        self.tg = displayio.TileGrid(tiles, pixel_shader=palette2(), width=LF_W,
                                     height=LF_H, tile_width=4, tile_height=4)
        self.group = displayio.Group()
        self.group.append(self.tg)
        self.seed()

    def seed(self):
        rows = self.rows
        tg = self.tg
        bits = self.bits
        pop = 0
        for k in range(LF_H * 2):
            w = random.getrandbits(16) & (random.getrandbits(16) | random.getrandbits(16))
            rows[k] = w                                     # ~37% alive
            pop += bits[w & 255] + bits[w >> 8]
            base = (k >> 1) * LF_W + (k & 1) * 16
            for i in range(16):
                tg[base + i] = (w >> i) & 1
        self.pop = pop
        self.gen = 0
        self.flat = 0
        self.p1 = -1
        self.p2 = -1

    def step(self):
        if self.gen >= LF_MAX or self.flat >= LF_FLAT or self.p1 == 0:
            self.seed()
            return
        rows = self.rows
        nxt = self.nxt
        lft = self.lft
        rgt = self.rgt
        tg = self.tg
        bits = self.bits
        pop = 0
        for k in range(LF_H * 2):                 # neighbour words, wrapping
            x = rows[k]
            o = rows[k ^ 1]                       # the other half of the row
            lft[k] = ((x << 1) | (o >> 15)) & 0xFFFF
            rgt[k] = (x >> 1) | ((o & 1) << 15)
        for k in range(LF_H * 2):
            u = (k - 2) & 31                      # same half, row above / below
            d = (k + 2) & 31
            x = rows[k]
            # bit-sliced adders: o = ones bit of the count, c* = twos carries
            a = lft[u]
            b = rows[u]
            c = rgt[u]
            t = a ^ b
            su = t ^ c
            cu = (a & b) | (c & t)
            a = lft[d]
            b = rows[d]
            c = rgt[d]
            t = a ^ b
            sd = t ^ c
            cd = (a & b) | (c & t)
            a = lft[k]
            c = rgt[k]
            sm = a ^ c
            cm = a & c
            t = su ^ sd
            o = t ^ sm
            co = (su & sd) | (sm & t)
            # count is 2 or 3 <=> exactly one of the four twos carries is set
            p = cu ^ cd
            q = cm ^ co
            w = (p ^ q) & ~((cu & cd) | (cm & co)) & (o | x) & 0xFFFF
            nxt[k] = w
            pop += bits[w & 255] + bits[w >> 8]
            t = w ^ x
            if t:                                 # only changed cells touch the display
                base = (k >> 1) * LF_W + (k & 1) * 16
                for i in range(16):
                    if (t >> i) & 1:
                        tg[base + i] = (w >> i) & 1
        self.rows = nxt
        self.nxt = rows
        self.gen += 1
        self.flat = self.flat + 1 if pop == self.p2 else 0
        self.p2 = self.p1
        self.p1 = pop
        self.pop = pop


MX_COLS = const(32)     # matrix: 32 x 11 cells of 4 x 6 px (last row clipped)
MX_ROWS = const(11)
MX_G = const(12)        # glyphs 1..MX_G; MX_G + 1 = the solid falling head


class Matrix:
    """Digital rain: per column a drop with a solid head and a trail of
    random glyphs that flicker; each drop has its own speed and length."""
    period = 0.06

    def __init__(self):
        w = 4 * (MX_G + 2)
        sheet = displayio.Bitmap(w, 6, 2)
        for g in range(1, MX_G + 1):
            for y in range(5):
                for x in range(3):
                    if random.randrange(100) < 55:
                        sheet[g * 4 + x + y * w] = 1
        for y in range(5):
            for x in range(3):
                sheet[(MX_G + 1) * 4 + x + y * w] = 1
        self.tg = displayio.TileGrid(sheet, pixel_shader=palette2(), width=MX_COLS,
                                     height=MX_ROWS, tile_width=4, tile_height=6)
        self.group = displayio.Group()
        self.group.append(self.tg)
        self.head = array.array("b", [0] * MX_COLS)
        self.ln = bytearray(MX_COLS)
        self.spd = bytearray(MX_COLS)
        self.cnt = bytearray(MX_COLS)
        for x in range(MX_COLS):
            self.drop(x)
            self.head[x] = random.randrange(-MX_ROWS, MX_ROWS)

    def drop(self, x):
        self.head[x] = -random.randrange(1, 16)   # negative = waiting above the top
        self.ln[x] = random.randrange(3, 9)
        self.spd[x] = random.randrange(1, 4)
        self.cnt[x] = 1

    def step(self):
        tg = self.tg
        for x in range(MX_COLS):
            c = self.cnt[x] - 1
            if c:
                self.cnt[x] = c
                continue
            self.cnt[x] = self.spd[x]
            h = self.head[x]
            if 0 <= h < MX_ROWS:
                tg[h * MX_COLS + x] = random.randrange(1, MX_G + 1)
            h += 1
            if 0 <= h < MX_ROWS:
                tg[h * MX_COLS + x] = MX_G + 1
            t = h - self.ln[x]
            if 0 <= t < MX_ROWS:
                tg[t * MX_COLS + x] = 0
            if t >= MX_ROWS - 1:
                self.drop(x)
            else:
                self.head[x] = h
        for _ in range(4):                        # trail glyphs flicker
            c = random.randrange(MX_COLS * MX_ROWS)
            if 0 < tg[c] <= MX_G:
                tg[c] = random.randrange(1, MX_G + 1)


PG_PH = const(12)       # pong paddle height (px); positions in 1/16 px
PG_MAXV = const(40)     # ball speed cap (1/16 px per frame)


class Pong:
    """Two imperfect AI paddles rally; a miss shows the score briefly and
    serves again from the middle."""
    period = 0.04

    def __init__(self):
        pal = palette2()
        pb = displayio.Bitmap(2, PG_PH, 2)
        pb.fill(1)
        bb = displayio.Bitmap(2, 2, 2)
        bb.fill(1)
        self.lp = displayio.TileGrid(pb, pixel_shader=pal, x=2, y=26)
        self.rp = displayio.TileGrid(pb, pixel_shader=pal, x=124, y=26)
        self.ball = displayio.TileGrid(bb, pixel_shader=pal)
        self.score = label.Label(FONT, text="0  0", color=0xFFFFFF,
                                 anchor_point=(0.5, 0.0), anchored_position=(64, 1))
        self.score.hidden = True
        self.group = displayio.Group()
        for o in (self.lp, self.rp, self.ball, self.score):
            self.group.append(o)
        self.ly = self.ry = 26 * 16       # paddle tops
        self.ls = self.rs = 0             # scores
        self.lerr = self.rerr = 0         # aim error (px) for the current approach
        self.lhome = self.rhome = 26 * 16  # where an idle paddle drifts to
        self.serve(random.randrange(2))

    def serve(self, right):
        self.bx = 63 * 16
        self.by = random.randrange(16, 46) * 16
        self.vx = 24 if right else -24
        self.vy = random.randrange(8, 21) * (1 if random.randrange(2) else -1)
        self.wait = 0
        self.aim()

    def aim(self):
        e = 12 if random.randrange(6) == 0 else 7   # now and then a likely miss
        self.lerr = random.randrange(-e, e + 1)
        self.rerr = random.randrange(-e, e + 1)
        self.lhome = random.randrange(4, 64 - PG_PH - 4) * 16   # idle spot varies (burn-in)
        self.rhome = random.randrange(4, 64 - PG_PH - 4) * 16

    def paddle(self, py, err, toward, dist, home):
        if toward and dist < 80 * 16:
            t = self.by + (1 - PG_PH // 2 + err) * 16
            sp = 22
        else:
            t = home
            sp = 8
        if py < t:
            py += min(sp, t - py)
        elif py > t:
            py -= min(sp, py - t)
        return max(0, min((64 - PG_PH) * 16, py))

    def hit(self, py):
        """vy after a paddle hit: steeper further from the paddle centre."""
        off = (self.by + 16) - (py + PG_PH * 8)       # 1/16 px, about +-6 px
        vy = off // 4 + random.randrange(-5, 6)        # plus spin, so rallies wander
        return vy if vy else 4

    def step(self):
        if self.wait:
            self.wait -= 1
            if not self.wait:
                self.score.hidden = True
                self.ball.hidden = False
                self.serve(random.randrange(2))
            self.ly = self.paddle(self.ly, 0, False, 0, self.lhome)
            self.ry = self.paddle(self.ry, 0, False, 0, self.rhome)
        else:
            bx = self.bx + self.vx
            by = self.by + self.vy
            if by < 0:
                by = -by
                self.vy = -self.vy
            elif by > 62 * 16:
                by = 124 * 16 - by
                self.vy = -self.vy
            self.by = by
            vx = self.vx
            if vx < 0 and bx <= 4 * 16 < self.bx:
                if self.ly - 32 <= by <= self.ly + PG_PH * 16:
                    bx = 4 * 16
                    self.vx = min(PG_MAXV, 1 - vx)
                    self.vy = self.hit(self.ly)
                    self.aim()
            elif vx > 0 and self.bx < 122 * 16 <= bx:
                if self.ry - 32 <= by <= self.ry + PG_PH * 16:
                    bx = 122 * 16
                    self.vx = -min(PG_MAXV, vx + 1)
                    self.vy = self.hit(self.ry)
                    self.aim()
            self.bx = bx
            if bx < -4 * 16 or bx > 130 * 16:
                if bx < 0:
                    self.rs = (self.rs + 1) % 10
                else:
                    self.ls = (self.ls + 1) % 10
                self.score.text = "%d  %d" % (self.ls, self.rs)   # once per point
                self.score.hidden = False
                self.ball.hidden = True
                self.wait = 30
            self.ly = self.paddle(self.ly, self.lerr, self.vx < 0, self.bx, self.lhome)
            self.ry = self.paddle(self.ry, self.rerr, self.vx > 0, 128 * 16 - self.bx, self.rhome)
        self.ball.x = self.bx >> 4
        self.ball.y = self.by >> 4
        self.lp.y = self.ly >> 4
        self.rp.y = self.ry >> 4


LN_K = const(2)         # lines: bouncing segments
LN_T = const(7)         # trail length (segments kept on screen per line)


class Lines:
    """Qix / Mystify: LN_K lines whose ends bounce off the edges, each
    leaving a trail of LN_T copies; the oldest copy is erased."""
    period = 0.05

    def __init__(self):
        self.bmp, self.group = bitmap2()
        self.p = array.array("h", [0] * (LN_K * 4))       # x0 y0 x1 y1 per line
        self.v = array.array("h", [0] * (LN_K * 4))
        self.ring = bytearray(LN_K * LN_T * 4)            # past segments
        self.n = 0                                        # segments in the ring
        self.i = 0                                        # next ring slot
        for j in range(LN_K * 4):
            self.p[j] = random.randrange(128 if j % 2 == 0 else 64)
            self.v[j] = random.randrange(1, 4) * (1 if random.randrange(2) else -1)

    def step(self):
        p = self.p
        v = self.v
        for j in range(LN_K * 4):
            hi = 127 if j % 2 == 0 else 63
            q = p[j] + v[j]
            if q < 0 or q > hi:
                s = random.randrange(1, 4)
                v[j] = s if q < 0 else -s
                q = 0 if q < 0 else hi
            p[j] = q
        bmp = self.bmp
        ring = self.ring
        base = self.i * LN_K * 4
        if self.n == LN_T:                                # erase the oldest
            for k in range(LN_K):
                o = base + k * 4
                if draw_line:
                    draw_line(bmp, ring[o], ring[o + 1], ring[o + 2], ring[o + 3], 0)
                else:
                    bres_line(bmp, ring[o], ring[o + 1], ring[o + 2], ring[o + 3], 0)
        else:
            self.n += 1
        for k in range(LN_K * 4):
            ring[base + k] = p[k]
        self.i = (self.i + 1) % LN_T
        if draw_line:
            # redraw what is left (erasing cut holes where lines crossed): cheap in C
            for s in range(LN_T):
                if s < self.n:
                    for k in range(LN_K):
                        o = s * LN_K * 4 + k * 4
                        draw_line(bmp, ring[o], ring[o + 1], ring[o + 2], ring[o + 3], 1)
        else:
            for k in range(LN_K):
                bres_line(bmp, p[k * 4], p[k * 4 + 1], p[k * 4 + 2], p[k * 4 + 3], 1)


FW_N = const(56)        # fireworks: particle pool (rockets + sparks), 1/16 px units
FW_DX = (16, 15, 11, 6, 0, -6, -11, -15, -16, -15, -11, -6, 0, 6, 11, 15)


class Fireworks:
    """Rockets rise, burst into sparks that fall under gravity and flicker
    out. Every lit pixel belongs to a particle and is erased next frame."""
    period = 0.05

    def __init__(self):
        self.bmp, self.group = bitmap2()
        self.kind = bytearray(FW_N)                    # 0 free, 1 rocket, 2 spark
        self.life = bytearray(FW_N)
        self.x = array.array("h", [0] * FW_N)
        self.y = array.array("h", [0] * FW_N)
        self.vx = array.array("h", [0] * FW_N)
        self.vy = array.array("h", [0] * FW_N)
        self.prev = array.array("h", [-1] * FW_N)      # pixel drawn last frame
        self.rockets = 0
        self.wait = 0

    def free(self, start):
        kind = self.kind
        for i in range(start, FW_N):
            if not kind[i]:
                return i
        return -1

    def launch(self):
        i = self.free(0)
        if i < 0:
            return
        self.kind[i] = 1
        self.x[i] = random.randrange(20, 108) * 16
        self.y[i] = 63 * 16
        self.vx[i] = random.randrange(-6, 7)
        self.vy[i] = -random.randrange(40, 57)
        self.rockets += 1

    def burst(self, x, y):
        n = random.randrange(12, 22)
        sp = random.randrange(12, 22)
        d0 = random.randrange(16)
        i = 0
        for k in range(n):
            i = self.free(i)
            if i < 0:
                return
            d = (d0 + k * 16 // n) & 15
            s = sp + random.randrange(-3, 4)
            self.kind[i] = 2
            self.x[i] = x
            self.y[i] = y
            self.vx[i] = FW_DX[d] * s >> 4
            self.vy[i] = (FW_DX[(d + 4) & 15] * s >> 4) - 6
            self.life[i] = random.randrange(16, 30)

    def step(self):
        self.wait -= 1
        if self.wait <= 0 and self.rockets < 2:
            self.launch()
            self.wait = random.randrange(8, 30)
        bmp = self.bmp
        kind = self.kind
        prev = self.prev
        for i in range(FW_N):
            n = prev[i]
            if n >= 0:
                bmp[n] = 0
                prev[i] = -1
            k = kind[i]
            if not k:
                continue
            x = self.x[i] + self.vx[i]
            y = self.y[i] + self.vy[i]
            if k == 1:
                vy = self.vy[i] + 2
                self.vy[i] = vy
                if vy >= -4:
                    kind[i] = 0
                    self.rockets -= 1
                    self.burst(x, y)
                    continue
            else:
                self.vy[i] += 1
                l = self.life[i] - 1
                if l <= 0 or x < 0 or x >= 128 * 16 or y >= 64 * 16:
                    kind[i] = 0
                    continue
                self.life[i] = l
            self.x[i] = x
            self.y[i] = y
            if y >= 0 and (k == 1 or l > 8 or l & 1):   # sparks flicker out
                n = (y >> 4) * 128 + (x >> 4)
                bmp[n] = 1
                prev[i] = n


# Set by code.py after boot: (firmware version, profile count, [key presses, knob clicks]).
ctx = None


def _uptime(sec):
    sec = int(sec)
    d, h, m = sec // 86400, sec // 3600 % 24, sec // 60 % 60
    if d:
        return "%dd %02dh %02dm" % (d, h, m)
    return "%dh %02dm %02ds" % (h, m, sec % 60)


class About:
    """Who made it plus nerdy facts about the pad, 4 lines at a time. Every page
    shifts the whole screen a few pixels so no pixel stays lit (burn-in)."""
    period = 3.5

    def __init__(self):
        self.group = displayio.Group()
        self.lines = []
        title = label.Label(FONT, text="MADE BY ABHIRAM", color=0xFFFFFF,
                            anchor_point=(0.5, 0.0), anchored_position=(62, 0))
        self.group.append(title)
        self.title = title
        if vectorio is not None:
            self.group.append(vectorio.Rectangle(pixel_shader=palette2(), width=120, height=1,
                                                 x=2, y=11, color_index=1))
        for i in range(4):
            lb = label.Label(FONT, text="", color=0xFFFFFF,
                             anchor_point=(0.0, 0.0), anchored_position=(2, 15 + i * 12))
            self.lines.append(lb)
            self.group.append(lb)
        self.page = -1

    def facts(self):
        import gc
        import os
        import microcontroller
        fw, nprof, stats = ctx if ctx else ("?", 0, (0, 0))
        cpu = microcontroller.cpu
        try:
            temp = "%.1f C" % cpu.temperature
        except Exception:
            temp = "?"
        try:
            cp = os.uname().release.split("-")[0]
        except Exception:
            cp = "?"
        try:
            mhz = cpu.frequency // 1000000
        except Exception:
            mhz = 125
        gc.collect()
        return (
            "CUTPAD FW " + fw, "CIRCUITPYTHON " + cp,
            "RP2040 2x CORTEX-M0+", "CLOCK %d MHZ" % mhz,
            "CPU TEMP " + temp, "UP " + _uptime(time.monotonic()),
            "FREE RAM %d KB" % (gc.mem_free() // 1024), "SRAM 264K FLASH 2M",
            "KEY PRESSES %d" % stats[0], "KNOB CLICKS %d" % stats[1],
            "PROFILES %d" % nprof, "6 MX KEYS + EC11",
            "OLED SSD1306 I2C 3C", "128x64 MONOCHROME",
            "USB HID + 2x CDC", "HANDWIRED, PEBBLE",
        )

    def step(self):
        f = self.facts()
        pages = len(f) // 4
        self.page = (self.page + 1) % pages
        for i in range(4):
            self.lines[i].text = f[self.page * 4 + i]
        self.group.x = random.randrange(0, 5)
        self.group.y = random.randrange(0, 3)


SAVER_CLASSES = {"snake": Snake, "bounce": Bounce, "stars": Stars, "life": Life,
                 "matrix": Matrix, "pong": Pong, "lines": Lines, "fireworks": Fireworks,
                 "about": About}


def boot_animation(display, version):
    """CUTPAD wordmark wiped in left to right with an underline, then the
    firmware version (~1.2 s, blocking). The caller sets the contrast first
    and puts its own root group back afterwards; these objects are freed."""
    white = displayio.Palette(1)
    white[0] = 0xFFFFFF
    black = displayio.Palette(1)
    black[0] = 0x000000
    g = displayio.Group()
    g.append(label.Label(FONT, text="CUTPAD", color=0xFFFFFF, scale=3,
                         anchor_point=(0.5, 0.5), anchored_position=(64, 24)))
    ver = label.Label(FONT, text="v" + version, color=0xFFFFFF,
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


def make(name):
    """A new saver by name (a key of SAVER_CLASSES); raises MemoryError."""
    return SAVER_CLASSES[name]()
