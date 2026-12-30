"""Keep every card and selector covered using passive bundled paths only."""
from pathlib import Path
import re
import unittest
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Tokei/Sources/Tokei"
ART = SRC / "Resources/ToolArt"
MARKS = ART / "marks"
WEB = ROOT / "windows/src"


class ProductArtTests(unittest.TestCase):
    def test_both_apps_bundle_only_passive_assets(self):
        self.assertIn('.copy("Resources/ToolArt")', (ROOT / "Tokei/Package.swift").read_text())
        self.assertIn('cp -R "Sources/Tokei/Resources/ToolArt"', (ROOT / "Tokei/package.sh").read_text())
        self.assertIn('"Tokei/Sources/Tokei/Resources/ToolArt"', (ROOT / "windows/vite.config.ts").read_text())
        self.assertEqual({p.name for p in ART.iterdir() if not p.name.startswith(".")}, {"marks", "NOTICES.txt"})
        self.assertIn("MIT License", (ART / "NOTICES.txt").read_text())
        for path in MARKS.iterdir():
            with self.subTest(path=path.name):
                self.assertFalse(path.is_symlink())
                self.assertRegex(path.name, r"^[a-z0-9_-]+\.svg$")
                raw = path.read_text(encoding="ascii")
                self.assertLessEqual(len(raw), 24 * 1024)
                self.assertNotRegex(raw, r"<!|<\?|&|[\x00-\x09]")
                svg = ElementTree.fromstring(raw)
                self.assertEqual(svg.tag, "{http://www.w3.org/2000/svg}svg")
                self.assertIn(svg.attrib["fill-rule"], ("nonzero", "evenodd"))
                self.assertEqual(svg.attrib, {
                    "viewBox": "0 0 24 24", "width": "24", "height": "24",
                    "fill-rule": svg.attrib["fill-rule"],
                })
                self.assertGreater(len(svg), 0)
                for node in svg:
                    self.assertEqual(node.tag, "{http://www.w3.org/2000/svg}path")
                    self.assertFalse(len(node))
                    self.assertFalse((node.text or "").strip())
                    self.assertRegex(node.attrib["d"], r"^[MmZzLlHhVvCcSsQqTtAa0-9eE+., \-]+$")
                    self.assertIn(node.get("fill-rule", "nonzero"), ("nonzero", "evenodd"))
                    self.assertLessEqual(set(node.attrib), {"d", "fill-rule", "opacity", "fill-opacity"})
                    for key in ("opacity", "fill-opacity"):
                        self.assertRegex(node.get(key, "1"), r"^(0?\.\d+|1)$")

    def test_all_cards_match_toggles_and_have_a_mark(self):
        panel = (SRC / "PanelView.swift").read_text()
        mac = re.findall(r'ToolCardItem\(id: "([^"]+)"', panel)
        prefs = re.findall(r'CardPreference\("([^"]+)"', panel)
        self.assertGreaterEqual(len(mac), 39)
        self.assertEqual(len(mac), len(set(mac)))
        self.assertCountEqual(mac, prefs)
        web = (WEB / "pages/Settings.tsx").read_text().split("const SETTINGS_CARD_ORDER = [", 1)[1].split("];", 1)[0]
        desktop = re.findall(r'"([a-z0-9_-]+)"', web)
        self.assertGreaterEqual(len(desktop), 37)
        self.assertLessEqual(set(desktop), set(mac))
        mapping = (WEB / "ui/kit.tsx").read_text().split("const aliases:", 1)[1].split("};", 1)[0]
        aliases = dict(re.findall(r'"?([a-z0-9_-]+)"?: "([a-z0-9_-]+)"', mapping))
        swift = (SRC / "Design.swift").read_text().split("enum ProductArtwork", 1)[1].split("struct ToolCardMarker", 1)[0]
        mac_aliases = {alias: target for keys, target in re.findall(r'case (.+): name = "([^"]+)"', swift)
                       for alias in re.findall(r'"([^"]+)"', keys)}
        self.assertEqual(aliases, mac_aliases)
        expected = {aliases.get(tool, tool) for tool in mac} | {"antigravity"}
        self.assertEqual(expected, {p.stem for p in MARKS.glob("*.svg")})
