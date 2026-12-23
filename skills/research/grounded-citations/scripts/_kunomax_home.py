"""Resolve KUNOMAX_HOME for standalone skill scripts.

Skill scripts may run outside the Kunomax process (system Python, nix env,
CI) where ``kunomax_constants`` is not importable.  This module provides the
same ``get_kunomax_home()`` contract without requiring it on ``sys.path``.

When ``kunomax_constants`` IS available it is used directly so profile
resolution and any future enhancements are picked up automatically.
"""

from __future__ import annotations

import os
from pathlib import Path

try:
    from kunomax_constants import get_kunomax_home
except (ModuleNotFoundError, ImportError):

    def get_kunomax_home() -> Path:
        """Return the Kunomax home directory (default: ``~/.kunomax``)."""
        val = os.environ.get("KUNOMAX_HOME", "").strip()
        return Path(val) if val else Path.home() / ".kunomax"
