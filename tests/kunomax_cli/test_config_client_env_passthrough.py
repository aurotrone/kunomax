"""``terminal.client_env_passthrough`` (a shell client's extra toolchain names) is a registered key."""
from kunomax_cli.config import _validate_config_key


def test_client_env_passthrough_is_a_recognized_key():
    assert _validate_config_key("terminal.client_env_passthrough") == (True, None)
