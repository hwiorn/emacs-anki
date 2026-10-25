#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""emacs-anki controller helper.

Reads Linux joystick events from ``/dev/input/jsN`` and writes a
line-delimited event stream to stdout.  Stdlib only; no ``inputs``,
no pygame, no SDL.  The Elisp side
(``lisp/emacs-anki-controller.el``) spawns this script via
``make-process`` and parses each line as one of:

    BUTTON_DOWN <name>
    BUTTON_UP <name>
    AXIS <name> <value>
    STATUS <kind>

where ``<name>`` is an Xbox-controller token (A, B, X, Y, LB, RB,
LT, RT, SELECT, START, L3, R3, UP, DOWN, LEFT, RIGHT, LX, LY,
RX, RY), ``<value>`` is a signed decimal in ``[-1.0, 1.0]``, and
``<kind>`` is one of ``unavailable`` / ``unsupported``.

A dead-zone (default 0.15) is applied before emitting ``AXIS`` so
the stream does not flood at idle; the axis only emits when the
new value differs from the last emitted value by more than 0.01
OR crosses the dead-zone.  ``BUTTON_DOWN`` / ``BUTTON_UP`` always
emit on a real transition regardless of dead-zone.

Behaviour by platform:

* Linux + at least one readable ``/dev/input/jsN``: enter the read
  loop and emit events until SIGTERM or read error.
* Linux with no readable device: emit ``STATUS unavailable`` once
  and exit 0.
* Any non-Linux platform: emit ``STATUS unsupported`` once and
  exit 0.

The pad layout is chosen by ``--profile NAME`` or, without the flag, the
``EMACS_ANKI_CONTROLLER_PROFILE`` environment variable: ``default`` (the
Xbox layout with the triggers as buttons 6 and 7, Select/Start as buttons 8
and 9) or ``xpad`` (the Linux xpad driver: triggers are axes 2 and 5,
Back/Start are buttons 6 and 7).  An unknown name exits 2 with a message on
stderr.  See ``PROFILES``.

SIGTERM is caught: the handler flushes stdout and exits 0 so
Emacs' ``kill-emacs-hook`` can rely on a graceful exit within 1 s.
"""

from __future__ import annotations

import argparse
import os
import select
import signal
import struct
import sys


def emit(line: str) -> None:
    """Write a single LF-terminated line to stdout and flush.

    The Elisp process filter reads partial buffers as they arrive; we
    flush after every line so the filter never sees a stuck half-line
    even when the read rate is low.
    """
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


def emit_button(name: str, state: str) -> None:
    emit("BUTTON_DOWN " + name if state == "down" else "BUTTON_UP " + name)


def emit_axis(name: str, value: float) -> None:
    emit("AXIS " + name + " " + format(value, ".3f"))


# Linux joystick event struct (see ``linux/joystick.h``):
#
#     struct js_event {
#         __u32 time;   /* event timestamp in milliseconds */
#         __s16 value;  /* value */
#         __u8 type;    /* event type */
#         __u8 number;  /* axis/button number */
#     };
JS_EVENT_FMT = "IhBB"
JS_EVENT_SIZE = struct.calcsize(JS_EVENT_FMT)

# Pad layouts.  A profile names one: ``buttons`` maps a joystick button
# number to its Xbox token, and ``triggers`` maps an axis number to the
# button token that trigger presses once pulled past half-way (a pad whose
# triggers are buttons has none).
#
# ``default`` is the layout this helper always had: A=0, B=1, X=2, Y=3,
# LB=4, RB=5, LT=6, RT=7, SELECT=8, START=9, L3=10, R3=11.
#
# ``xpad`` is the layout of the Linux ``xpad`` driver (Xbox 360/One pads
# over USB): the triggers are axes 2 (LT) and 5 (RT), resting at -32767,
# and Back/Start are buttons 6/7, with the Guide button at 8 left unmapped
# and the stick clicks at 9/10.
PROFILES: dict[str, dict[str, dict[int, str]]] = {
    "default": {
        "buttons": {
            0: "A", 1: "B", 2: "X", 3: "Y",
            4: "LB", 5: "RB",
            6: "LT", 7: "RT",
            8: "SELECT", 9: "START",
            10: "L3", 11: "R3",
        },
        "triggers": {},
    },
    "xpad": {
        "buttons": {
            0: "A", 1: "B", 2: "X", 3: "Y",
            4: "LB", 5: "RB",
            6: "SELECT", 7: "START",
            9: "L3", 10: "R3",
        },
        "triggers": {2: "LT", 5: "RT"},
    },
}

PROFILE_ENV = "EMACS_ANKI_CONTROLLER_PROFILE"


def select_profile(
    flag: str | None, environ: dict[str, str] | os._Environ[str]
) -> dict[str, dict[int, str]]:
    """Return the profile named by ``flag``, else by the environment,
    else ``default``.  An unknown name is refused on stderr with exit
    code 2, so the Elisp sentinel reports the helper as failed instead of
    the pad silently doing nothing.
    """
    name = flag or environ.get(PROFILE_ENV) or "default"
    if name not in PROFILES:
        sys.stderr.write(
            "unknown controller profile " + repr(name)
            + "; known: " + ", ".join(sorted(PROFILES)) + "\n"
        )
        raise SystemExit(2)
    return PROFILES[name]


# Axis mapping: 0=LX, 1=LY, 3=RX, 4=RY.  We expose four axes.
AXIS_MAP: dict[int, str] = {0: "LX", 1: "LY", 3: "RX", 4: "RY"}

# The D-pad is a hat, reported as two axes (6 = X, 7 = Y) that rest at 0
# and swing to -32767 / +32767.  Each maps to the (negative, positive)
# direction buttons.
HAT_AXES: dict[int, tuple[str, str]] = {
    6: ("LEFT", "RIGHT"),
    7: ("UP", "DOWN"),
}


def find_joystick() -> tuple[int, str] | None:
    """Return ``(fd, path)`` for the first readable ``/dev/input/jsN``,
    or ``None`` if none is readable.  Caps the scan at ``js0..js7``
    which matches the default Linux joystick cap.
    """
    for n in range(0, 8):
        path = "/dev/input/js" + str(n)
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
        except OSError:
            continue
        return (fd, path)
    return None


def decode_hat(
    number: int, raw_value: int, hats: dict[int, str]
) -> list[tuple[str, object, object]]:
    """Turn a hat-axis reading into direction button transitions.

    ``hats`` maps each hat axis to the direction currently held and is
    updated in place, so a return to centre releases the right button
    and a swing straight from one side to the other releases the old
    direction before pressing the new one.
    """
    negative, positive = HAT_AXES[number]
    held = negative if raw_value < 0 else positive if raw_value > 0 else None
    previous = hats.get(number)
    if held == previous:
        return []
    events: list[tuple[str, object, object]] = []
    if previous is not None:
        events.append(("button", previous, "up"))
    if held is None:
        del hats[number]
    else:
        events.append(("button", held, "down"))
        hats[number] = held
    return events


def decode_trigger(
    number: int, raw_value: int, triggers: dict[int, str], name: str
) -> list[tuple[str, object, object]]:
    """Turn a trigger-axis reading into a press or release of ``name``.

    A trigger is pressed once it passes half-way (a raw value above 0, as
    it rests at -32767 or at 0).  ``triggers`` records the axes held and is
    updated in place, so only a change of state answers an event.
    """
    pressed = raw_value > 0
    if pressed == (number in triggers):
        return []
    if pressed:
        triggers[number] = name
        return [("button", name, "down")]
    del triggers[number]
    return [("button", name, "up")]


def decode_event(
    buf: bytes,
    deadzone: float,
    hats: dict[int, str],
    profile: dict[str, dict[int, str]] = PROFILES["default"],
    triggers: dict[int, str] | None = None,
) -> list[tuple[str, object, object]]:
    """Parse one ``js_event`` from ``buf``; return zero or more
    (kind, payload, value) triples.

    ``kind`` is ``"button"`` or ``"axis"``; the payload is the Xbox
    token; the value is ``"down"``/``"up"`` for buttons and a
    ``float`` in ``[-1.0, 1.0]`` for axes.  D-pad hat axes decode to
    ``UP``/``DOWN``/``LEFT``/``RIGHT`` button transitions, tracked in
    ``hats`` (see ``decode_hat``).  Events with the ``JS_EVENT_INIT``
    flag set (high bit of ``type``) are dropped — they are
    device-arrival noise, not user input.

    ``profile`` is the pad layout (see ``PROFILES``).  ``triggers`` is the
    state ``decode_trigger`` keeps for a profile whose triggers are axes;
    pass the same dict on every call.
    """
    _, raw_value, etype, number = struct.unpack(JS_EVENT_FMT, buf)
    if etype & 0x80:
        return []
    if etype == 0x01:  # JS_EVENT_BUTTON
        if number in profile["buttons"]:
            return [("button", profile["buttons"][number],
                     "down" if raw_value else "up")]
    elif etype == 0x02:  # JS_EVENT_AXIS
        if number in HAT_AXES:
            return decode_hat(number, raw_value, hats)
        if number in profile["triggers"]:
            return decode_trigger(
                number, raw_value,
                {} if triggers is None else triggers,
                profile["triggers"][number],
            )
        if number in AXIS_MAP:
            normalized = raw_value / 32767.0
            if abs(normalized) < deadzone:
                return [("axis", AXIS_MAP[number], 0.0)]
            return [("axis", AXIS_MAP[number], normalized)]
    return []


def run(profile_name: str | None = None) -> int:
    """Main entry point.  Returns the process exit code.

    ``profile_name`` is the ``--profile`` flag; see ``select_profile``.
    """
    profile = select_profile(profile_name, os.environ)
    if not sys.platform.startswith("linux"):
        emit("STATUS unsupported")
        return 0

    found = find_joystick()
    if found is None:
        emit("STATUS unavailable")
        return 0
    fd, _path = found

    try:
        deadzone = float(
            os.environ.get("EMACS_ANKI_CONTROLLER_DEADZONE", "0.15")
        )
    except ValueError:
        deadzone = 0.15

    stopped = {"flag": False}

    def on_sigterm(_signo: int, _frame: object) -> None:
        stopped["flag"] = True

    signal.signal(signal.SIGTERM, on_sigterm)

    last_axis: dict[str, float] = {}
    hats: dict[int, str] = {}
    triggers: dict[int, str] = {}
    try:
        while not stopped["flag"]:
            r, _, _ = select.select([fd], [], [], 0.2)
            if not r:
                continue
            try:
                buf = os.read(fd, JS_EVENT_SIZE)
            except BlockingIOError:
                continue
            except OSError:
                break
            if len(buf) < JS_EVENT_SIZE:
                continue
            for ev in decode_event(buf, deadzone, hats, profile, triggers):
                if ev[0] == "button":
                    emit_button(str(ev[1]), str(ev[2]))
                else:  # ev[0] == "axis"
                    name = str(ev[1])
                    value = float(ev[2])
                    prev = last_axis.get(name)
                    if prev is not None and abs(prev - value) < 0.01:
                        continue
                    last_axis[name] = value
                    emit_axis(name, value)
    finally:
        try:
            os.close(fd)
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="emacs-anki controller helper")
    parser.add_argument(
        "--profile",
        help="pad layout (%s); default: $%s, else default"
        % (", ".join(sorted(PROFILES)), PROFILE_ENV),
    )
    sys.exit(run(parser.parse_args().profile))
