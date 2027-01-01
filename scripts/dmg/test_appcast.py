"""Check the Sparkle feed locally, without signing or publishing an update."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

from scripts import update_appcast


ROOT = Path(__file__).resolve().parents[2]
CHANGELOG = "https://github.com/vmlrodrigues/Siloquy/blob/main/CHANGES.md"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"

CHANGES = """# Mac releases
### 1.0.10
- Future change
---
### 1.0.1 — Today
#### Fixes & improvements
- **Audio** now starts
  with `A & B` <ready> ]]>
- Last bullet
### 1.0.0
- Redesign
---
### 0.18.0
- More languages
---
### 0.17.0
- Older change
"""


def parse_notes(markup):
    return ET.fromstring(f"<body>{markup}</body>")


class AppcastTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.changes = self.work / "CHANGES.md"
        self.changes.write_text(CHANGES, encoding="utf-8")

    def notes(self, version):
        return parse_notes(update_appcast.render_notes_html(version, self.changes))

    def test_upgrade_from_100_includes_the_gemma_setup_path(self):
        notes = parse_notes(update_appcast.render_notes_html("1.0.1", ROOT / "CHANGES.md"))
        section = notes.find("section")
        self.assertEqual(section.get("data-sparkle-version"), "1.0.1")
        self.assertIn("Home → Manage writing tools", "".join(section.itertext()))
        self.assertIn("Gemma", "".join(section.itertext()))

    def test_exact_version_and_two_predecessors_with_wrapped_markup(self):
        notes = self.notes("1.0.1")
        self.assertEqual([s.get("data-sparkle-version") for s in notes.findall("section")],
                         ["1.0.1", "1.0.0", "0.18.0"])
        self.assertEqual([s.findtext("h2") for s in notes.findall("section")],
                         ["1.0.1 — Today", "1.0.0", "0.18.0"])
        self.assertEqual(notes.findtext("section/h3"), "Fixes & improvements")
        bullets = notes.findall("section/ul/li")
        self.assertEqual(["".join(b.itertext()) for b in bullets],
                         ["Audio now starts with A & B <ready> ]]>", "Last bullet", "Redesign", "More languages"])
        self.assertEqual(bullets[0].findtext("strong"), "Audio")
        self.assertEqual(bullets[0].findtext("code"), "A & B")

    def test_installed_and_older_sections_hide_without_hiding_the_link(self):
        notes = self.notes("1.0.1")
        self.assertRegex(notes.findtext("style"),
                         r"\.sparkle-installed-version,\s*\.sparkle-installed-version ~ section\s*\{\s*display:\s*none")
        self.assertEqual(notes[-1].tag, "footer")
        self.assertEqual([a.get("href") for a in notes.iter("a")], [CHANGELOG])
        self.assertEqual(notes.findtext("footer/a"), "View full Mac changelog")
        self.assertIsNone(notes.find(".//script"))

    def test_short_history_does_not_pad_with_later_releases(self):
        self.assertEqual([s.get("data-sparkle-version") for s in self.notes("0.18.0").findall("section")],
                         ["0.18.0", "0.17.0"])
        self.assertEqual(len(self.notes("0.17.0").findall("section")), 1)

    def test_missing_version_or_file_still_links_to_full_history(self):
        for version in ("1.0", "1.0.1"):
            with self.subTest(version=version):
                if version == "1.0.1":
                    self.changes.unlink()
                notes = self.notes(version)
                self.assertEqual(notes.findall("section"), [])
                self.assertEqual(notes.find("footer/a").get("href"), CHANGELOG)

    def test_generated_feed_keeps_previous_items_and_download_metadata(self):
        scripts = self.work / "scripts"
        scripts.mkdir()
        script = scripts / "update_appcast.py"
        shutil.copyfile(ROOT / "scripts" / script.name, script)
        feed = self.work / "appcast.xml"
        shutil.copyfile(ROOT / "appcast.xml", feed)

        def items():
            return ET.parse(feed).findall("channel/item")

        previous = [ET.tostring(item) for item in items()]
        subprocess.run([sys.executable, "-B", script, "1.0.1", "sample-signature", "1234"],
                       cwd=self.work, check=True, capture_output=True)
        latest, *older = items()
        self.assertEqual([ET.tostring(item) for item in older], previous)
        self.assertEqual(latest.findtext(SPARKLE + "version"), "1.0.1")
        self.assertEqual(latest.findtext(SPARKLE + "fullReleaseNotesLink"), CHANGELOG)
        self.assertIsNone(latest.find(SPARKLE + "releaseNotesLink"))
        self.assertEqual(latest.findtext("description").strip(),
                         update_appcast.render_notes_html("1.0.1", self.changes).strip())
        enclosure = latest.find("enclosure")
        self.assertEqual(enclosure.get("url"),
                         "https://github.com/vmlrodrigues/Siloquy/releases/download/v1.0.1/Siloquy.dmg")
        self.assertEqual(enclosure.get(SPARKLE + "edSignature"), "sample-signature")
        self.assertEqual(enclosure.get("length"), "1234")
        self.assertEqual(self.changes.read_text(encoding="utf-8"), CHANGES)
