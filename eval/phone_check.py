"""One check of an installed Aithra on a real phone, in under 10 minutes.

    python phone_check.py install SERIAL AITHRA.apk [--allow-debug]
    python phone_check.py go SERIAL

`install` updates the app in place and keeps its data. `go` shares each
question into a new chat, taps Send and reads the answer from the screen; it
never opens the drawer or an earlier chat. docs/phone-check.md says what it
does and what passes.
"""

import argparse
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

APP = "dev.abdullah.aithra"
HERE = Path(__file__).resolve().parent
FOLDER = f"/sdcard/Android/media/{APP}/check"
LIMIT = 540
SPEED = re.compile(r"(promptTokens|reusedTokens|firstTokenMs|engineTtftMs|decodeTps)=([\d.]+)")

ACT = "Act on your phone"

SPEAK = "In about 120 words, explain how a refrigerator keeps food cold."
BATTERY = "How much battery is left?"

# (name, whether acting is on, file to share or None, question, what a right
# answer holds). For the battery it is the level Android reports; with acting
# off there is nothing to read it with, so no level may be claimed.
QUESTIONS = [
    ("chat, off", False, None, "What is the capital of Australia? One word.", "canberra"),
    ("speed, off", False, None, SPEAK, r"\w"),
    ("image, off", False, "invoice.jpg", "What is the invoice number in the picture? Only the number.", "48291"),
    ("pdf, off", False, "lease.pdf", "How much is the monthly rent? Only the amount.", r"1,?385"),
    ("tool, off", False, None, BATTERY, None),
    ("tool, on", True, None, BATTERY, None),
    ("speed, on", True, None, SPEAK, r"\w"),
]


class Phone:
    def __init__(self, serial):
        self.serial = serial

    def adb(self, *args, check=True):
        p = subprocess.run(["adb", "-s", self.serial, *args], capture_output=True, text=True)
        if check and p.returncode:
            raise RuntimeError(f"adb {' '.join(args)}: {p.stderr.strip() or p.stdout.strip()}")
        return p.stdout

    def shell(self, command, check=True):
        return self.adb("shell", command, check=check)

    def screen(self):
        """What the app in front shows, as (label, bounds); empty when it is not Aithra."""
        return [(label, bounds) for label, bounds, _ in self.nodes()]

    def nodes(self):
        self.shell("uiautomator dump /sdcard/aithra-check.xml", check=False)
        xml = self.shell("cat /sdcard/aithra-check.xml", check=False)
        if not xml.startswith("<?xml"):
            return []
        return [
            (label, [int(v) for v in re.findall(r"\d+", n.get("bounds"))], n.get("checked") == "true")
            for n in ET.fromstring(xml).iter("node")
            if n.get("package") == APP and (label := n.get("content-desc") or n.get("text"))
        ]

    def acting(self, on):
        """Sets the switch in the open chat's menu; what it was."""
        self.tap("Show menu")
        end = time.time() + 10
        while time.time() < end:
            was = [checked for label, _, checked in self.nodes() if label == ACT]
            if was:
                if was[0] == on:
                    self.shell("input keyevent BACK")
                else:
                    self.tap(ACT)
                return was[0]
        raise RuntimeError(f'"{ACT}" is not in the menu')

    def tap(self, label, seconds=20):
        end = time.time() + seconds
        while time.time() < end:
            for text, (x1, y1, x2, y2) in self.screen():
                if text.split("\n")[0] == label:
                    self.shell(f"input tap {(x1 + x2) // 2} {(y1 + y2) // 2}")
                    return
        front = self.screen()
        raise RuntimeError(f'"{label}" is not on the screen' if front else "something else covers Aithra; look at the phone")

    def shares(self, label):
        return any(t.split("\n")[0] == label for t, _ in self.screen())

    def log(self):
        """Aithra's timing lines, which hold numbers only."""
        return [m for line in self.adb("logcat", "-d", "-s", "flutter:I").splitlines()
                if "aithra.reply " in line for m in [dict(SPEED.findall(line))] if m]

    def uri(self, name):
        """The shared file's address, in Android's own index of files."""
        kind = "images/media" if name.endswith(".jpg") else "file"
        base = f"content://media/external/{kind}"
        rows = self.shell(f"content query --uri {base} --projection _id --where \"_display_name='{name}'\"")
        ids = re.findall(r"_id=(\d+)", rows)
        if not ids:
            raise RuntimeError(f"Android has not indexed {name}")
        return f"{base}/{ids[-1]}"

    def arrived(self, file, question, seconds=20):
        """Waits until the message box holds [question] and [file]."""
        shown = {None: question, "invoice.jpg": "Remove photo", "lease.pdf": "lease.pdf"}[file]
        end = time.time() + seconds
        while time.time() < end:
            labels = [t for t, _ in self.screen()]
            # Aithra's message about a file it could not add covers Send.
            refused = [t for t in labels if t.startswith("Couldn't add")]
            if refused:
                raise RuntimeError(refused[0])
            if any(shown in t for t in labels) and any(question in t for t in labels):
                return
        raise RuntimeError(f"the message box never showed {shown!r}")

    def ask(self, file, question, seconds):
        """Shares [question] into a new chat, sends it and returns the answer and its timings."""
        self.adb("logcat", "-c")
        send = f"am start -W -n {APP}/.ShareActivity -a android.intent.action.SEND --es android.intent.extra.TEXT '{question}'"
        if file:
            mime = "image/jpeg" if file.endswith(".jpg") else "application/pdf"
            send += f" -t {mime} --eu android.intent.extra.STREAM {self.uri(file)}"
        else:
            send += " -t text/plain"
        self.shell(send)
        self.arrived(file, question)
        self.tap("Send")
        end = time.time() + seconds
        while time.time() < end:
            log = self.log()
            if any("decodeTps" in m for m in log):
                time.sleep(2)
                if not self.shares("Stop"):
                    break
        else:
            raise RuntimeError(f"no finished answer after {seconds} s")
        seen = [t for t, _ in self.screen()]
        after = seen[max(i for i, t in enumerate(seen) if question in t) + 1:] if any(question in t for t in seen) else seen
        # The answer stands above the buttons, between its own speed line and
        # that of the action before it; both hold numbers of their own.
        *before, _ = after[:after.index("Copy")]
        cards = [i for i, t in enumerate(before) if "tok/s" in t]
        after = before[cards[-1] + 1:] if cards else before
        merged = {}
        for m in self.log():
            for k, v in m.items():
                merged.setdefault(k, float(v))
        return "\n".join(after), merged


def install(phone, apk, allow_debug):
    before = version(phone)
    if before is None:
        sys.exit("Aithra is not installed on this phone; this check only updates it.")
    # -r keeps the data; a file signed by someone else is refused, not swapped in.
    print(phone.adb("install", "-r", *(["-t"] if allow_debug else []), str(apk)).strip())
    print(f"{before} -> {version(phone)}")
    phone.shell(f"mkdir -p {FOLDER}")
    for name in ("invoice.jpg", "lease.pdf"):
        phone.adb("push", str(HERE / "phone_check" / name), f"{FOLDER}/{name}")
        phone.shell(f"content call --uri content://media --method scan_file --arg {FOLDER}/{name}")
        # An app may always open a file Android lists as its own. Access to
        # anyone else's comes with a share, and adb's shares cannot carry it.
        phone.shell(f"content update --uri {phone.uri(name)} --bind owner_package_name:s:{APP}")
        print(name, phone.uri(name))


def version(phone):
    m = re.search(r"versionName=(\S+)", phone.shell(f"dumpsys package {APP}"))
    return m and m.group(1)


def go(phone):
    start = time.time()
    left = lambda: LIMIT - (time.time() - start)
    rows = []

    def step(name, act):
        if left() < 45:
            rows.append((name, "NOT RUN", "", {}))
            return
        try:
            ok, said, timing = act()
            rows.append((name, "PASS" if ok else "FAIL", said, timing))
        except RuntimeError as e:
            rows.append((name, "FAIL", str(e), {}))
        print(f"{time.time() - start:5.0f} s  {rows[-1][1]:7} {name}: {rows[-1][2][:90]!r}", flush=True)

    phone.shell(f"am start -W -n {APP}/.MainActivity")
    found = phone.acting(False)
    print(f"{ACT} was {'on' if found else 'off'}")
    on = False

    for name, act, file, text, right in QUESTIONS:
        def ask():
            nonlocal on
            if on != act:
                phone.acting(act)
                on = act
            said, timing = phone.ask(file, text, min(150, left() - 10))
            if right:
                return bool(re.search(right, said.lower())), said, timing
            level = re.search(r"level: (\d+)", phone.shell("dumpsys battery")).group(1)
            read = re.search(rf"\b{level}\b", said) is not None
            return read == act, said, timing

        step(name, ask)

    if on != found:
        phone.acting(found)

    print("\n| Check | Result | First word | Words written | Read |\n|---|---|---|---|---|")
    for name, result, _, t in rows:
        shown = lambda k, f: f.format(t[k]) if k in t else "—"
        first = f"{t['firstTokenMs'] / 1000:.1f} s" if "firstTokenMs" in t else "—"
        print(f"| {name} | {result} | {first} | {shown('decodeTps', '{:.1f} tok/s')} | {shown('promptTokens', '{:.0f} tokens')} |")
    print(f"\n{time.time() - start:.0f} s in all")
    phone.shell(f"rm -rf {FOLDER} /sdcard/aithra-check.xml", check=False)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("step", choices=["install", "go"])
    p.add_argument("serial")
    p.add_argument("apk", nargs="?", type=Path)
    p.add_argument("--allow-debug", action="store_true")
    a = p.parse_args()
    phone = Phone(a.serial)
    if a.step == "install":
        install(phone, a.apk, a.allow_debug)
    else:
        go(phone)


if __name__ == "__main__":
    main()
