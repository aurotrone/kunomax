"""display_kunomax_home() renders POSIX separators on every platform.

Maintainer catch (#95681 arc): on Windows with a custom KUNOMAX_HOME under
the user profile (e.g. AppData/Local/kunomax), ``"~/" +
str(home.relative_to(Path.home()))`` produced the mixed-separator chimera
``~/AppData\\Local\\kunomax`` — which then leaked into every consumer that
appends sub-paths (the skill_manage schema showed the agent
``~/AppData\\Local\\kunomax/skills/``). The ``~/`` shorthand implies POSIX
rendering; the whole string must be consistent.
"""
import os
import sys
import unittest
from pathlib import Path, PureWindowsPath
from unittest.mock import patch

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))


class TestDisplayKunomaxHomePosix(unittest.TestCase):
    def test_nested_home_renders_forward_slashes(self):
        """Simulate the Windows shape portably: home nested several levels
        under the user profile must render with forward slashes only."""
        import kunomax_constants as hc

        fake_userhome = Path.home()
        nested = fake_userhome / "AppData" / "Local" / "kunomax"
        with patch.object(hc, "get_kunomax_home", return_value=nested):
            out = hc.display_kunomax_home()
        self.assertEqual(out, "~/AppData/Local/kunomax")
        self.assertNotIn("\\", out)

    def test_outside_home_falls_back_to_absolute(self):
        import kunomax_constants as hc

        outside = Path("/opt/kunomax-custom") if os.name != "nt" else Path("C:/opt/kunomax-custom")
        with patch.object(hc, "get_kunomax_home", return_value=outside):
            out = hc.display_kunomax_home()
        self.assertEqual(out, str(outside))

    def test_no_serving_schema_carries_tilde_backslash_chimera(self):
        """Fleet guard: no served tool schema string may combine '~/' with
        a backslash — the class of bug, not the one site."""
        from tools.schemas import get_tool_definitions

        offenders = []

        def walk(o, tool):
            if isinstance(o, str):
                if "~/" in o and "\\" in o:
                    offenders.append((tool, o[:80]))
            elif isinstance(o, dict):
                for v in o.values():
                    walk(v, tool)
            elif isinstance(o, list):
                for v in o:
                    walk(v, tool)

        for t in get_tool_definitions(quiet_mode=True):
            walk(t, t["function"]["name"])
        self.assertEqual(offenders, [])


if __name__ == "__main__":
    unittest.main()
