"""Classify errors from a session read, after the caller has checked its scope."""
from bridge.clients.errors import TemporaryReadFailure


class SessionDenied(PermissionError):
    """Only the selected session refused an already authenticated passive read."""


def read_page(fetch, *args, **kwargs):
    try:
        return fetch(*args, **kwargs)
    except PermissionError as exc:
        # OS file errors are ambiguous, not an application authorization decision.
        if exc.errno is not None:
            raise TemporaryReadFailure('历史来源暂不可读') from exc
        raise SessionDenied() from exc
