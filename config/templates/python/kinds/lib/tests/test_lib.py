from {{snake_name}} import __version__, name


def test_name() -> None:
    assert name() == "{{PROJECT_NAME}}"


def test_version() -> None:
    assert __version__ == "0.1.0"
