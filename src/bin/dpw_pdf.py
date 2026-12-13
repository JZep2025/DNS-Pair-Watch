#!/usr/bin/env python3
# DNS Pair Watch for Pi-hole. Copyright (c) 2026 John Zeppos.
# Released under the MIT licence, see the LICENSE file. Not affiliated with Pi-hole LLC.
# A small PDF writer for the availability report: A4 pages, headings, wrapped text and tables,
# in the PDF standard fonts, so nothing has to be installed on the Pi.
import time

W, H, M = 595.28, 841.89, 50
WIDTHS = {}
# average Helvetica widths per character class, close enough to wrap text and fit table cells
for ch in "il.,:;|!'`":
    WIDTHS[ch] = 0.28
for ch in "fjrt()[]-/ ":
    WIDTHS[ch] = 0.33
for ch in "mwMW%@":
    WIDTHS[ch] = 0.85
for ch in "ABCDEFGHKNOPQRSUVXYZ&":
    WIDTHS[ch] = 0.68


def tw(text, size, bold=False):
    return sum(WIDTHS.get(c, 0.56) for c in text) * size * (1.05 if bold else 1)


def _esc(t):
    return t.encode("cp1252", "replace").replace(b"\\", b"\\\\").replace(b"(", b"\\(").replace(b")", b"\\)")


class Pdf:
    def __init__(self, title, subtitle=""):
        self.title, self.subtitle = title, subtitle
        self.pages, self.ops, self.y = [], [], 0
        self.new_page()

    def new_page(self):
        if self.ops:
            self.pages.append(self.ops)
        self.ops, self.y = [], H - M
        self.text(M, H - 30, self.title, 8, gray=0.45)
        self.y -= 6

    def text(self, x, y, t, size, bold=False, gray=0.0):
        self.ops.append(b"BT /%s %d Tf %.2f g %.2f %.2f Td (" % (b"F2" if bold else b"F1", size, gray, x, y) + _esc(t) + b") Tj ET")

    def line(self, x1, y1, x2, y2, gray=0.8, width=0.6):
        self.ops.append(b"%.2f G %.2f w %.2f %.2f m %.2f %.2f l S" % (gray, width, x1, y1, x2, y2))

    def box(self, x, y, w, h, gray):
        self.ops.append(b"%.2f g %.2f %.2f %.2f %.2f re f" % (gray, x, y, w, h))

    def need(self, h):
        if self.y - h < M + 20:
            self.new_page()

    def wrap(self, t, size, width, bold=False):
        lines, cur = [], ""
        for word in str(t).split():
            trial = (cur + " " + word).strip()
            if tw(trial, size, bold) <= width or not cur:
                cur = trial
            else:
                lines.append(cur)
                cur = word
        return lines + ([cur] if cur else [""])

    def h1(self, t):
        self.need(40)
        self.text(M, self.y - 20, t, 18, True)
        self.y -= 32

    def h2(self, t):
        self.need(34)
        self.y -= 8
        self.text(M, self.y - 13, t, 12, True)
        self.y -= 20

    def p(self, t, size=10, gray=0.0):
        for ln in self.wrap(t, size, W - 2 * M):
            self.need(size + 4)
            self.text(M, self.y - size, ln, size, gray=gray)
            self.y -= size + 4
        self.y -= 4

    def kv(self, rows, size=10):
        for k, v in rows:
            lines = self.wrap(v, size, W - 2 * M - 190)
            self.need((size + 4) * len(lines))
            self.text(M, self.y - size, k, size, gray=0.35)
            for ln in lines:
                self.text(M + 190, self.y - size, ln, size)
                self.y -= size + 4
        self.y -= 4

    def table(self, head, rows, widths, size=8.5):
        total = W - 2 * M
        ws = [total * w / sum(widths) for w in widths]

        def row(cells, bold, shade):
            wrapped = [self.wrap(c, size, ws[i] - 8, bold) for i, c in enumerate(cells)]
            h = max(len(w) for w in wrapped) * (size + 3) + 6
            if self.y - h < M + 20:
                self.new_page()
                if not bold:
                    row(head, True, 0.92)
            if shade is not None:
                self.box(M, self.y - h, total, h, shade)
            x = M
            for i, lines in enumerate(wrapped):
                yy = self.y - 3 - size
                for ln in lines:
                    self.text(x + 4, yy, ln, size, bold)
                    yy -= size + 3
                x += ws[i]
            self.line(M, self.y - h, M + total, self.y - h)
            self.y -= h
        row(head, True, 0.92)
        for n, r in enumerate(rows):
            row([str(c) for c in r], False, None)
        self.y -= 8

    def render(self, footer=""):
        self.pages.append(self.ops)
        n = len(self.pages)
        objs = [b"<< /Type /Catalog /Pages 2 0 R >>", None,
                b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
                b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"]
        kids = []
        for i, ops in enumerate(self.pages, 1):
            foot = [b"BT /F1 7 Tf 0.45 g %.2f %.2f Td (" % (M, 28) + _esc(footer) + b") Tj ET",
                    b"BT /F1 7 Tf 0.45 g %.2f %.2f Td (" % (W - M - 40, 28) + _esc(f"Page {i} of {n}") + b") Tj ET"]
            stream = b"\n".join(ops + foot)
            objs.append(b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream")
            content = len(objs)
            objs.append(b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.2f %.2f] /Contents %d 0 R "
                        b"/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> >>" % (W, H, content))
            kids.append(len(objs))
        objs[1] = b"<< /Type /Pages /Kids [" + b" ".join(b"%d 0 R" % k for k in kids) + b"] /Count %d >>" % n
        info = (b"<< /Title (" + _esc(self.title) + b") /Producer (DNS Pair Watch) /CreationDate (D:" +
                time.strftime("%Y%m%d%H%M%S").encode() + b") >>")
        objs.append(info)
        out, offs = b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n", []
        for i, o in enumerate(objs, 1):
            offs.append(len(out))
            out += b"%d 0 obj\n" % i + o + b"\nendobj\n"
        xref = len(out)
        out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % o for o in offs)
        out += b"trailer\n<< /Size %d /Root 1 0 R /Info %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, len(objs), xref)
        return out
