"""Fixtures shared by the app and picker tests."""
from unittest.mock import MagicMock, patch


def legacy_app_api():
    """Exercise fallback on ABI 1 releases predating caller-owned slots."""
    api = MagicMock()
    del api.tidal_app_open_into
    del api.tidal_app_request_stop
    return patch("tidal._app_api", return_value=api)
