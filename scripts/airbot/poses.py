"""Named joint poses (rad) — aligned with P7-Airbot SAFE_POSES."""

from __future__ import annotations

from typing import Any, Dict

SAFE_POSES: Dict[str, Dict[str, Any]] = {
    "accueil": {
        "name": "Accueil (Prêt)",
        "q": [0.0, -0.45, 0.0, -0.95, 0.0, 0.35, 0.0],
    },
    "repos": {
        "name": "Zéro doux",
        "q": [0.0, -0.15, 0.0, -0.35, 0.0, 0.10, 0.0],
    },
    "observation": {
        "name": "Observation",
        "q": [0.0, -0.75, 0.0, -1.35, 0.0, 0.45, 0.0],
    },
    "replie": {
        "name": "Replié",
        "q": [0.0, -1.25, 0.0, -1.95, 0.0, -0.35, 0.0],
    },
}
