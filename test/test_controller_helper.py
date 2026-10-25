# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/emacs-anki-controller-helper.py event decoding."""
import contextlib
import importlib.util
import io
import os
import signal
import struct
import sys
import unittest
from unittest import mock

_HELPER_PATH = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "scripts",
    "emacs-anki-controller-helper.py",
)
_spec = importlib.util.spec_from_file_location(
    "emacs_anki_controller_helper", _HELPER_PATH
)
helper = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(helper)

JS_EVENT_BUTTON = 0x01
JS_EVENT_AXIS = 0x02
JS_EVENT_INIT = 0x80
DEADZONE = 0.15
HAT_FULL = 32767


def js_event(etype, number, value):
    return struct.pack(helper.JS_EVENT_FMT, 0, value, etype, number)


class DecodeHatTest(unittest.TestCase):
    """The D-pad is a pair of hat axes (6 = X, 7 = Y), not buttons."""

    def decode(self, number, value, hats, etype=JS_EVENT_AXIS):
        return helper.decode_event(js_event(etype, number, value), DEADZONE, hats)

    def test_each_direction_presses_its_button(self):
        for number, value, name in (
            (6, -HAT_FULL, "LEFT"),
            (6, HAT_FULL, "RIGHT"),
            (7, -HAT_FULL, "UP"),
            (7, HAT_FULL, "DOWN"),
        ):
            with self.subTest(name=name):
                self.assertEqual(
                    self.decode(number, value, {}),
                    [("button", name, "down")],
                )

    def test_returning_to_centre_releases_the_held_direction(self):
        hats = {}
        self.decode(7, -HAT_FULL, hats)
        self.assertEqual(self.decode(7, 0, hats), [("button", "UP", "up")])
        self.assertEqual(self.decode(7, 0, hats), [])

    def test_release_names_the_direction_that_was_held(self):
        hats = {}
        self.decode(6, HAT_FULL, hats)
        self.assertEqual(self.decode(6, 0, hats), [("button", "RIGHT", "up")])

    def test_swing_through_centre_releases_then_presses(self):
        hats = {}
        self.decode(6, -HAT_FULL, hats)
        self.assertEqual(
            self.decode(6, HAT_FULL, hats),
            [("button", "LEFT", "up"), ("button", "RIGHT", "down")],
        )

    def test_repeated_same_direction_is_silent(self):
        hats = {}
        self.decode(7, HAT_FULL, hats)
        self.assertEqual(self.decode(7, HAT_FULL, hats), [])

    def test_the_two_hat_axes_are_independent(self):
        hats = {}
        self.decode(6, -HAT_FULL, hats)
        self.assertEqual(
            self.decode(7, HAT_FULL, hats), [("button", "DOWN", "down")]
        )
        self.assertEqual(self.decode(6, 0, hats), [("button", "LEFT", "up")])

    def test_init_event_is_dropped(self):
        self.assertEqual(
            self.decode(7, -HAT_FULL, {}, etype=JS_EVENT_AXIS | JS_EVENT_INIT),
            [],
        )

    def test_stick_axes_still_decode(self):
        self.assertEqual(
            self.decode(0, HAT_FULL, {}), [("axis", "LX", 1.0)]
        )


@unittest.skipUnless(sys.platform.startswith("linux"), "joystick is Linux-only")
class RunLoopTest(unittest.TestCase):
    def run_helper(self, events):
        """Run ``helper.run()`` over ``events``; return its stdout lines.

        The read end of a pipe stands in for ``/dev/input/jsN``; once the
        events are consumed the read fails with ``OSError`` (as an
        unplugged device does), which ends the loop and closes the fd.
        """
        read_fd, write_fd = os.pipe()
        pending = [js_event(*event) for event in events]
        for chunk in pending:
            os.write(write_fd, chunk)
        os.close(write_fd)  # EOF keeps the fd readable so the loop reads on
        real_read = os.read

        def read(fd, size):
            if not pending:
                raise OSError("device gone")
            pending.pop(0)
            return real_read(fd, size)

        out = io.StringIO()
        previous_handler = signal.getsignal(signal.SIGTERM)
        self.addCleanup(signal.signal, signal.SIGTERM, previous_handler)
        with mock.patch.object(
            helper, "find_joystick", return_value=(read_fd, "pipe")
        ), mock.patch.object(helper.os, "read", read), contextlib.redirect_stdout(out):
            self.assertEqual(helper.run(), 0)
        return out.getvalue().splitlines()

    def test_dpad_presses_reach_stdout_as_button_lines(self):
        lines = self.run_helper(
            [
                (JS_EVENT_AXIS, 7, -HAT_FULL),
                (JS_EVENT_AXIS, 7, 0),
                (JS_EVENT_AXIS, 6, HAT_FULL),
                (JS_EVENT_AXIS, 6, 0),
            ]
        )
        self.assertEqual(
            lines,
            [
                "BUTTON_DOWN UP",
                "BUTTON_UP UP",
                "BUTTON_DOWN RIGHT",
                "BUTTON_UP RIGHT",
            ],
        )


if __name__ == "__main__":
    unittest.main()
