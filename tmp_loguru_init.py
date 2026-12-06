"""Minimal loguru shim so arm_p7_sdk imports offline without pip."""

from __future__ import annotations

import logging
import sys


class _Logger:
    def __init__(self) -> None:
        self._log = logging.getLogger("loguru_shim")
        if not self._log.handlers:
            h = logging.StreamHandler(sys.stderr)
            h.setFormatter(logging.Formatter("%(levelname)s %(message)s"))
            self._log.addHandler(h)
            self._log.setLevel(logging.INFO)

    def remove(self, *args, **kwargs):  # noqa: ANN001
        return None

    def add(self, *args, **kwargs):  # noqa: ANN001
        return 0

    def opt(self, *args, **kwargs):  # noqa: ANN001
        return self

    def bind(self, *args, **kwargs):  # noqa: ANN001
        return self

    def debug(self, msg, *args, **kwargs):  # noqa: ANN001
        self._log.debug(str(msg))

    def info(self, msg, *args, **kwargs):  # noqa: ANN001
        self._log.info(str(msg))

    def warning(self, msg, *args, **kwargs):  # noqa: ANN001
        self._log.warning(str(msg))

    def error(self, msg, *args, **kwargs):  # noqa: ANN001
        self._log.error(str(msg))

    def exception(self, msg, *args, **kwargs):  # noqa: ANN001
        self._log.exception(str(msg))

    def success(self, msg, *args, **kwargs):  # noqa: ANN001
        self._log.info(str(msg))


logger = _Logger()
