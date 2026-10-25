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


class ProfileDecodeTest(unittest.TestCase):
    """Button and trigger layouts differ per pad; a profile names one."""

    def decode(self, profile, etype, number, value, hats=None, triggers=None):
        return helper.decode_event(
            js_event(etype, number, value),
            DEADZONE,
            {} if hats is None else hats,
            profile=helper.select_profile(profile, {}),
            triggers={} if triggers is None else triggers,
        )

    def test_default_profile_keeps_triggers_and_select_start_as_buttons(self):
        for number, name in ((6, "LT"), (7, "RT"), (8, "SELECT"), (9, "START"),
                             (10, "L3"), (11, "R3")):
            with self.subTest(name=name):
                self.assertEqual(
                    self.decode("default", JS_EVENT_BUTTON, number, 1),
                    [("button", name, "down")],
                )

    def test_xpad_back_start_and_sticks_are_buttons_6_to_10(self):
        for number, name in ((6, "SELECT"), (7, "START"), (9, "L3"), (10, "R3")):
            with self.subTest(name=name):
                self.assertEqual(
                    self.decode("xpad", JS_EVENT_BUTTON, number, 1),
                    [("button", name, "down")],
                )
                self.assertEqual(
                    self.decode("xpad", JS_EVENT_BUTTON, number, 0),
                    [("button", name, "up")],
                )

    def test_xpad_guide_button_and_unknown_numbers_are_dropped(self):
        self.assertEqual(self.decode("xpad", JS_EVENT_BUTTON, 8, 1), [])
        self.assertEqual(self.decode("xpad", JS_EVENT_BUTTON, 11, 1), [])

    def test_xpad_triggers_are_axes_that_press_the_lt_rt_buttons(self):
        for number, name in ((2, "LT"), (5, "RT")):
            with self.subTest(name=name):
                triggers = {}
                self.assertEqual(
                    self.decode("xpad", JS_EVENT_AXIS, number, -HAT_FULL,
                                triggers=triggers), [])
                self.assertEqual(
                    self.decode("xpad", JS_EVENT_AXIS, number, HAT_FULL,
                                triggers=triggers),
                    [("button", name, "down")])
                self.assertEqual(
                    self.decode("xpad", JS_EVENT_AXIS, number, HAT_FULL,
                                triggers=triggers), [])
                self.assertEqual(
                    self.decode("xpad", JS_EVENT_AXIS, number, -HAT_FULL,
                                triggers=triggers),
                    [("button", name, "up")])

    def test_a_trigger_resting_at_zero_is_not_pressed(self):
        self.assertEqual(self.decode("xpad", JS_EVENT_AXIS, 2, 0), [])

    def test_default_profile_has_no_trigger_axes(self):
        self.assertEqual(self.decode("default", JS_EVENT_AXIS, 2, HAT_FULL), [])

    def test_sticks_and_hat_decode_the_same_in_both_profiles(self):
        for profile in ("default", "xpad"):
            with self.subTest(profile=profile):
                self.assertEqual(
                    self.decode(profile, JS_EVENT_AXIS, 0, HAT_FULL),
                    [("axis", "LX", 1.0)])
                self.assertEqual(
                    self.decode(profile, JS_EVENT_AXIS, 7, -HAT_FULL),
                    [("button", "UP", "down")])


class SelectProfileTest(unittest.TestCase):
    def test_flag_beats_environment_beats_default(self):
        xpad = helper.PROFILES["xpad"]
        default = helper.PROFILES["default"]
        self.assertIs(helper.select_profile("xpad", {}), xpad)
        self.assertIs(helper.select_profile(
            "default", {"EMACS_ANKI_CONTROLLER_PROFILE": "xpad"}), default)
        self.assertIs(helper.select_profile(
            None, {"EMACS_ANKI_CONTROLLER_PROFILE": "xpad"}), xpad)
        self.assertIs(helper.select_profile(None, {}), default)

    def test_an_unknown_profile_is_refused_by_name(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), self.assertRaises(SystemExit) as caught:
            helper.select_profile("wobbly", {})
        self.assertEqual(caught.exception.code, 2)
        self.assertIn("wobbly", err.getvalue())
        self.assertIn("xpad", err.getvalue())


@unittest.skipUnless(sys.platform.startswith("linux"), "joystick is Linux-only")
class RunLoopTest(unittest.TestCase):
    def run_helper(self, events, profile=None):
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
            self.assertEqual(helper.run(profile), 0)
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

    def test_xpad_profile_reaches_stdout_with_trigger_buttons(self):
        lines = self.run_helper(
            [
                (JS_EVENT_AXIS, 2, -HAT_FULL),
                (JS_EVENT_AXIS, 2, HAT_FULL),
                (JS_EVENT_BUTTON, 7, 1),
                (JS_EVENT_AXIS, 2, -HAT_FULL),
            ],
            profile="xpad",
        )
        self.assertEqual(
            lines, ["BUTTON_DOWN LT", "BUTTON_DOWN START", "BUTTON_UP LT"]
        )


if __name__ == "__main__":
    unittest.main()
