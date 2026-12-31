"""Tests that tempo shares a program with other callers of the same C functions.

Mojo accepts one signature per C function in a program, so a declaration in
tempo that differs from the standard library's or `libc`'s makes this file fail
to build.

Run with:

    mojo -I . tests/test_composable.mojo

or via pixi:

    pixi run test-composable
"""

import libc
import std.os
import std.time
from std.testing import assert_equal, assert_false, assert_true
from tempo import Duration, Instant, sleep
from tempo._platform import _Timespec, get_env, readlink_path


def test_sleep_next_to_std_and_libc() raises:
    var start = Instant.now()
    sleep(Duration.from_millis(2))
    std.time.sleep(0.002)
    var request = _Timespec(0, 2_000_000)
    var remaining = _Timespec(0, 0)
    assert_equal(libc.nanosleep(Pointer(to=request), Pointer(to=remaining)), 0)
    assert_true(start.elapsed() >= Duration.from_millis(6))


def test_getenv_next_to_std_and_libc() raises:
    var name = "TEMPO_TEST_COMPOSABLE"
    assert_true(std.os.setenv(name, "value"))
    assert_equal(get_env(name).value(), "value")
    assert_equal(std.os.getenv(name), "value")
    assert_true(Bool(libc.getenv(name.as_c_string_span())))
    assert_true(std.os.unsetenv(name))
    assert_false(Bool(get_env(name)))


def test_readlink_next_to_libc() raises:
    # "/" is not a link, so both report that there is nothing to read.
    var path = "/"
    var buf = List[UInt8](length=16, fill=0)
    assert_false(Bool(readlink_path(path)))
    assert_equal(
        Int(libc.readlink(path.as_c_string_span(), buf.unsafe_ptr(), 16)), -1
    )


def main() raises:
    test_sleep_next_to_std_and_libc()
    test_getenv_next_to_std_and_libc()
    test_readlink_next_to_libc()
    print("All composable tests passed.")
