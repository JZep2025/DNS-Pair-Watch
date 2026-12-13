#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# A small QR code maker (byte mode, error correction level M, versions 1 to 10), enough for the
# otpauth link an authenticator app scans. Drawn on the Pi, so the page loads nothing from elsewhere.

# per version: error correction codewords per block, then (blocks, data codewords) groups, for level M
EC_M = {1: (10, [(1, 16)]), 2: (16, [(1, 28)]), 3: (26, [(1, 44)]), 4: (18, [(2, 32)]), 5: (24, [(2, 43)]),
        6: (16, [(4, 27)]), 7: (18, [(4, 31)]), 8: (22, [(2, 38), (2, 39)]), 9: (22, [(3, 36), (2, 37)]),
        10: (26, [(4, 43), (1, 44)])}
ALIGN = {1: [], 2: [6, 18], 3: [6, 22], 4: [6, 26], 5: [6, 30], 6: [6, 34], 7: [6, 22, 38], 8: [6, 24, 42],
         9: [6, 26, 46], 10: [6, 28, 50]}

# arithmetic in GF(256) with the polynomial QR codes use
EXP, LOG = [0] * 512, [0] * 256
_x = 1
for _i in range(255):
    EXP[_i], LOG[_x] = _x, _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    EXP[_i] = EXP[_i - 255]


def _mul(a, b):
    return 0 if a == 0 or b == 0 else EXP[LOG[a] + LOG[b]]


def _rs(data, n):
    gen = [1]
    for i in range(n):
        gen = [a ^ _mul(b, EXP[i]) for a, b in zip(gen + [0], [0] + gen)]
    rem = [0] * n
    for d in data:
        f = d ^ rem[0]
        rem = rem[1:] + [0]
        for i in range(n):
            rem[i] ^= _mul(gen[i + 1], f)
    return rem


def _codewords(data):
    for v in range(1, 11):
        ec, groups = EC_M[v]
        cap = sum(b * d for b, d in groups)
        bits = 4 + (8 if v < 10 else 16) + 8 * len(data)
        if bits <= cap * 8:
            break
    else:
        raise ValueError("too long for a small QR code")
    bb = []

    def put(val, n):
        bb.extend((val >> i) & 1 for i in range(n - 1, -1, -1))
    put(4, 4)
    put(len(data), 8 if v < 10 else 16)
    for byte in data:
        put(byte, 8)
    put(0, min(4, cap * 8 - len(bb)))
    bb += [0] * (-len(bb) % 8)
    pad = 0
    while len(bb) < cap * 8:
        put((0xEC, 0x11)[pad], 8)
        pad ^= 1
    words = [int("".join(map(str, bb[i:i + 8])), 2) for i in range(0, len(bb), 8)]
    blocks, k = [], 0
    for b, d in groups:
        for _ in range(b):
            blocks.append(words[k:k + d])
            k += d
    ecs = [_rs(bl, ec) for bl in blocks]
    out = []
    for i in range(max(len(bl) for bl in blocks)):
        out += [bl[i] for bl in blocks if i < len(bl)]
    for i in range(ec):
        out += [e[i] for e in ecs]
    return v, out


def _bch(value, poly, bits):
    v = value << bits
    while v.bit_length() > bits:
        v ^= poly << (v.bit_length() - poly.bit_length())
    return v


MASKS = [lambda r, c: (r + c) % 2 == 0, lambda r, c: r % 2 == 0, lambda r, c: c % 3 == 0, lambda r, c: (r + c) % 3 == 0,
         lambda r, c: (r // 2 + c // 3) % 2 == 0, lambda r, c: (r * c) % 2 + (r * c) % 3 == 0,
         lambda r, c: ((r * c) % 2 + (r * c) % 3) % 2 == 0, lambda r, c: ((r + c) % 2 + (r * c) % 3) % 2 == 0]


def _matrix(v, words, mask):
    n = 17 + 4 * v
    m = [[0] * n for _ in range(n)]
    fn = [[False] * n for _ in range(n)]

    def setf(r, c, val):
        if 0 <= r < n and 0 <= c < n:
            m[r][c], fn[r][c] = 1 if val else 0, True
    for i in range(n):
        setf(6, i, i % 2 == 0)
        setf(i, 6, i % 2 == 0)
    for (fr, fc) in ((0, 0), (0, n - 7), (n - 7, 0)):
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                d = max(abs(dr - 3), abs(dc - 3))
                setf(fr + dr, fc + dc, d != 2 and d != 4)
    pos = ALIGN[v]
    for r in pos:
        for c in pos:
            if (r, c) in ((6, 6), (6, pos[-1]), (pos[-1], 6)):
                continue
            for dr in range(-2, 3):
                for dc in range(-2, 3):
                    setf(r + dr, c + dc, max(abs(dr), abs(dc)) != 1)
    # format information, level M is 00
    fmt = ((0 << 3 | mask) << 10 | _bch(0 << 3 | mask, 0x537, 10)) ^ 0x5412
    bit = lambda i: (fmt >> i) & 1
    for i in range(6):
        setf(i, 8, bit(i))
    setf(7, 8, bit(6))
    setf(8, 8, bit(7))
    setf(8, 7, bit(8))
    for i in range(9, 15):
        setf(8, 14 - i, bit(i))
    for i in range(8):
        setf(8, n - 1 - i, bit(i))
    for i in range(8, 15):
        setf(n - 15 + i, 8, bit(i))
    setf(n - 8, 8, 1)
    if v >= 7:
        vi = v << 12 | _bch(v, 0x1F25, 12)
        for i in range(18):
            b = (vi >> i) & 1
            setf(n - 11 + i % 3, i // 3, b)
            setf(i // 3, n - 11 + i % 3, b)
    bits = [(w >> (7 - j)) & 1 for w in words for j in range(8)]
    k = 0
    right = n - 1
    while right >= 1:
        if right == 6:
            right = 5
        for vert in range(n):
            for j in range(2):
                c = right - j
                up = ((right + 1) & 2) == 0
                r = n - 1 - vert if up else vert
                if not fn[r][c]:
                    val = bits[k] if k < len(bits) else 0
                    k += 1
                    m[r][c] = val ^ (1 if MASKS[mask](r, c) else 0)
        right -= 2
    return m


def _penalty(m):
    n, p = len(m), 0
    for grid in (m, [list(x) for x in zip(*m)]):
        for row in grid:
            run, last = 0, None
            for x in row:
                run = run + 1 if x == last else 1
                last = x
                if run == 5:
                    p += 3
                elif run > 5:
                    p += 1
    for r in range(n - 1):
        for c in range(n - 1):
            if m[r][c] == m[r + 1][c] == m[r][c + 1] == m[r + 1][c + 1]:
                p += 3
    dark = sum(map(sum, m)) * 100 // (n * n)
    return p + abs(dark - 50) // 5 * 10


def qr_matrix(text):
    v, words = _codewords(text.encode())
    return min((_matrix(v, words, k) for k in range(8)), key=_penalty)


def qr_svg(text, scale=6, border=4):
    m = qr_matrix(text)
    n = len(m)
    size = (n + 2 * border) * scale
    rects = "".join(f'<rect x="{(c + border) * scale}" y="{(r + border) * scale}" width="{scale}" height="{scale}"/>'
                    for r in range(n) for c in range(n) if m[r][c])
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 {size} {size}">'
            f'<rect width="100%" height="100%" fill="#fff"/><g fill="#000">{rects}</g></svg>')
