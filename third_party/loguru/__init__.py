"""Minimal loguru shim so arm_p7_sdk imports offline without pip."""

from __future__ import annotations

import logging
import sys
from types import SimpleNamespace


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

    def level(self, name, *args, **kwargs):  # noqa: ANN001
        """Compat for loguru.logger.level(name).name used by arm_p7_sdk."""
        label = str(name).upper()
        return SimpleNamespace(name=label, no=getattr(logging, label, 20))

    def log(self, level, msg, *args, **kwargs):  # noqa: ANN001
        if isinstance(level, str):
            level_no = getattr(logging, level.upper(), logging.INFO)
        else:
            level_no = int(level) if level is not None else logging.INFO
        self._log.log(level_no, str(msg) if not args else " ".join([str(msg), *[str(a) for a in args]]))

    def debug(self, msg, *args, **kwargs):  # noqa: ANN001
        self.log(logging.DEBUG, msg, *args)

    def info(self, msg, *args, **kwargs):  # noqa: ANN001
        self.log(logging.INFO, msg, *args)

    def warning(self, msg, *args, **kwargs):  # noqa: ANN001
        self.log(logging.WARNING, msg, *args)

    def error(self, msg, *args, **kwargs):  # noqa: ANN001
        self.log(logging.ERROR, msg, *args)

    def exception(self, msg, *args, **kwargs):  # noqa: ANN001
        self._log.exception(" ".join([str(msg), *[str(a) for a in args]]))

    def success(self, msg, *args, **kwargs):  # noqa: ANN001
        self.log(logging.INFO, msg, *args)


logger = _Logger()
