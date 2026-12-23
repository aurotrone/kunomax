"""Termux's interactive fast launch keeps main's deferred-startup hints (main's KunomaxCLI runs again)."""
import sys

import pytest


def test_termux_fast_launch_defers_agent_startup_like_main(monkeypatch):
    from kunomax_cli import main

    monkeypatch.setenv("TERMUX_VERSION", "fixture")
    monkeypatch.delenv("KUNOMAX_TERMUX_DISABLE_FAST_CLI", raising=False)
    monkeypatch.delenv("KUNOMAX_DEFER_AGENT_STARTUP", raising=False)
    monkeypatch.delenv("KUNOMAX_FAST_STARTUP_BANNER", raising=False)
    monkeypatch.setattr(sys, "argv", ["kunomax", "--cli"])
    launches = []
    monkeypatch.setattr(main, "cmd_chat", launches.append)
    assert main._try_termux_fast_cli_launch()
    assert len(launches) == 1
    assert launches[0].compact is True
    import os
    assert os.environ["KUNOMAX_DEFER_AGENT_STARTUP"] == "1"
    assert os.environ["KUNOMAX_FAST_STARTUP_BANNER"] == "1"


@pytest.mark.parametrize("argv", [
    ["-z", "hi"], ["--oneshot=hi"], ["--oneshot", "hi"], ["-m", "foo", "-z", "hi"], ["-z", "hi", "chat"]])
def test_top_level_oneshot_still_takes_the_termux_fast_path(monkeypatch, argv):
    from kunomax_cli import main

    monkeypatch.setenv("TERMUX_VERSION", "fixture")
    monkeypatch.delenv("KUNOMAX_TERMUX_DISABLE_FAST_CLI", raising=False)
    monkeypatch.setattr(sys, "argv", ["kunomax", *argv])
    monkeypatch.setattr(main, "_prepare_agent_startup", lambda args: None)
    prompts = []

    def run(args):
        prompts.append(args.oneshot)
        raise SystemExit(0)

    monkeypatch.setattr(main, "_run_oneshot_from_args", run)
    with pytest.raises(SystemExit):
        main._try_termux_fast_cli_launch()
    assert prompts == ["hi"]


@pytest.mark.parametrize("argv", [["mycmd", "-z", "hello"], ["mycmd", "-z"], ["-m", "foo", "mycmd", "-z", "hello"]])
def test_an_option_after_another_command_is_not_a_oneshot(monkeypatch, argv):
    from kunomax_cli import main

    monkeypatch.setenv("TERMUX_VERSION", "fixture")
    monkeypatch.delenv("KUNOMAX_TERMUX_DISABLE_FAST_CLI", raising=False)
    monkeypatch.setattr(sys, "argv", ["kunomax", *argv])
    assert main._try_termux_fast_cli_launch() is False
