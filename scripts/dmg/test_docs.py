"""Exercise the website release checks without accessing the network or credentials."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class WebsiteTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        shutil.copytree(ROOT / "docs", self.work / "docs")
        shutil.copy(ROOT / "README.md", self.work)
        tools = self.work / "tools"
        tools.mkdir()
        for name in ("deploy-docs.sh", "check_docs.py"):
            shutil.copy(ROOT / "tools" / name, tools)
        (self.work / ".env").write_text(
            "WEBDAV_USER=test\nWEBDAV_PASS=test\nWEBDAV_URL=https://upload.invalid/\nWEBDAV_REMOTE_PATH=site\n"
        )
        (self.work / "public").mkdir()
        curl = self.work / "curl"
        curl.write_text(r"""#!/bin/bash
set -eu
url=${!#}
name=${url##*/}
case $url in
  https://upload.invalid/site/*)
    echo "$name" >> uploads
    [[ $name != "${FAIL_FILE:-}" ]] || exit 22
    while [[ $1 != --upload-file ]]; do shift; done
    cp "$2" "public/$name" ;;
  https://siloquy.jeunj.com/*)
    echo "$name" >> requests
    name=${name%%\?*}
    cat "public/${name:-index.html}" ;;
  *) exit 1 ;;
esac
""")
        curl.chmod(0o700)

    def command(self, *args, **extra):
        env = dict(os.environ, PATH=f"{self.work}:{os.environ['PATH']}", **extra)
        return subprocess.run(args, cwd=self.work, env=env, capture_output=True, text=True)

    def test_upload_order_and_stale_page_even_with_successful_http_response(self):
        (self.work / "docs" / "private.txt").write_text("ignored")
        upload = self.command("bash", "tools/deploy-docs.sh", "deploy")
        self.assertEqual(upload.returncode, 0, upload.stderr)
        files = (self.work / "uploads").read_text().splitlines()
        self.assertNotIn("private.txt", files)
        self.assertLess(files.index("site.css"), files.index("guide.html"))
        for name in ("iphone-ready.png", "iphone-listening.png", "iphone-copied.png", "iphone-privacy.html",
                     "testflight.png", "about.html"):
            self.assertLess(files.index(name), files.index("iphone.html"))
        self.assertLess(files.index("iphone.html"), files.index("guide.html"))
        self.assertEqual(files[-1], "index.html")
        (self.work / "public" / "guide.html").write_text("older version")
        check = self.command("python3", "tools/check_docs.py", "--live")
        self.assertNotEqual(check.returncode, 0)
        self.assertIn("differs at https://siloquy.jeunj.com/guide.html", check.stderr)

    def test_failed_asset_upload_stops_before_homepage(self):
        upload = self.command("bash", "tools/deploy-docs.sh", "deploy", FAIL_FILE="site.js")
        self.assertNotEqual(upload.returncode, 0)
        self.assertFalse((self.work / "public" / "index.html").exists())

    def test_iphone_requires_reviewed_invite_and_privacy_destinations(self):
        page = self.work / "docs" / "iphone.html"
        original = page.read_text()
        for current, replacement, error in (
            ('class="primary beta-invite"', 'class="primary"', "TestFlight"),
            ('class="beta-invite"', 'class="link"', "TestFlight"),
            ("testflight.apple.com/join/nj5nTEAn", "testflight.apple.com/join/unknown", "TestFlight"),
            ('class="testflight-app"', 'class="beta-invite"', "TestFlight"),
            ("apps.apple.com/app/testflight/id899247664", "testflight.apple.com/join/unknown", "TestFlight"),
            ('href="about.html"', 'href="index.html"', "About"),
            ("testflight.png?v=", "testflight.png?v=old", "TestFlight"),
            ("apps.apple.com/app/testflight", "example.org/app/testflight", "TestFlight"),
            ('href="iphone-privacy.html"', 'href="index.html"', "privacy"),
            ("iphone-privacy.html#testflight", "iphone-privacy.html#history", "privacy"),
            ("</main>", '<a href="https://testflight.apple.com/join/unknown">Join</a></main>', "TestFlight"),
        ):
            with self.subTest(destination=current):
                page.write_text(original.replace(current, replacement))
                check = self.command("python3", "tools/check_docs.py")
                self.assertNotEqual(check.returncode, 0)
                self.assertIn(error, check.stderr)

    def test_footer_about_link_cannot_replace_main_navigation(self):
        for name in ("index.html", "iphone.html"):
            with self.subTest(page=name):
                page = self.work / "docs" / name
                header, rest = page.read_text().split("</header>", 1)
                self.assertIn('href="about.html"', rest)
                page.write_text(header.replace('href="about.html"', 'href="index.html"')
                                + "</header>" + rest)
                check = self.command("python3", "tools/check_docs.py")
                self.assertNotEqual(check.returncode, 0)
                self.assertIn(f"Missing About link in main navigation of {name}", check.stderr)

    def test_no_email_waitlist_or_unapproved_join_link(self):
        for name, link in (("iphone.html", "mailto:siloquy@jeunj.com?subject=TestFlight"),
                           ("index.html", "https://testflight.apple.com/join/unknown")):
            with self.subTest(page=name):
                page = self.work / "docs" / name
                original = page.read_text()
                page.write_text(original.replace("</main>", f'<a href="{link}">Join</a></main>'))
                check = self.command("python3", "tools/check_docs.py")
                self.assertNotEqual(check.returncode, 0)
                self.assertIn(name, check.stderr)
                page.write_text(original)

    def test_iphone_screenshots_require_fresh_links(self):
        photo = self.work / "docs" / "iphone-listening.png"
        photo.write_bytes(b"replacement")
        check = self.command("python3", "tools/check_docs.py")
        self.assertNotEqual(check.returncode, 0)
        self.assertIn(photo.name, check.stderr)

    def test_live_check_requests_the_same_asset_urls_as_visitors(self):
        upload = self.command("bash", "tools/deploy-docs.sh", "deploy")
        self.assertEqual(upload.returncode, 0, upload.stderr)
        requests = (self.work / "requests").read_text().splitlines()
        for asset in ("site.css", "site.js", "siloquy.svg"):
            url, = [r for r in requests if r.startswith(asset + "?v=")]
            for page in (self.work / "docs").glob("*.html"):
                self.assertIn(f'"{url}"', page.read_text())

    def test_asset_changes_require_fresh_links_before_upload(self):
        with (self.work / "docs" / "site.css").open("a") as css:
            css.write("/* changed */")
        result = self.command("bash", "tools/deploy-docs.sh", "deploy")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("use site.css?v=", result.stderr)
        self.assertFalse((self.work / "uploads").exists())

    def test_cdn_may_strip_email_directives_but_not_change_the_address(self):
        upload = self.command("bash", "tools/deploy-docs.sh", "deploy")
        self.assertEqual(upload.returncode, 0, upload.stderr)
        page = self.work / "public" / "guide.html"
        html = page.read_text().replace("<!--email_off-->", "").replace("<!--/email_off-->", "")
        page.write_text(html)
        check = self.command("python3", "tools/check_docs.py", "--live")
        self.assertEqual(check.returncode, 0, check.stderr)
        page.write_text(html.replace("mailto:siloquy@", "mailto:wrong@"))
        check = self.command("python3", "tools/check_docs.py", "--live")
        self.assertNotEqual(check.returncode, 0)
        self.assertIn("differs at https://siloquy.jeunj.com/guide.html", check.stderr)

    def test_broken_fragment_stops_before_any_upload(self):
        with (self.work / "docs" / "index.html").open("a") as page:
            page.write('<a href="guide.html#no-such-section">Broken link</a>')
        upload = self.command("bash", "tools/deploy-docs.sh", "deploy")
        self.assertNotEqual(upload.returncode, 0)
        self.assertIn("guide.html#no-such-section", upload.stderr)
        self.assertFalse((self.work / "uploads").exists())

    def test_download_button_is_required_even_when_footer_link_works(self):
        page = self.work / "docs" / "index.html"
        page.write_text(page.read_text().replace('class="primary"', 'class="secondary"', 1))
        check = self.command("python3", "tools/check_docs.py")
        self.assertNotEqual(check.returncode, 0)
        self.assertIn("Download for Mac", check.stderr)

    def test_downloads_must_always_follow_the_public_release(self):
        for name in ("index.html", "guide.html", "dictate-to-ai.html"):
            with self.subTest(page=name):
                page = self.work / "docs" / name
                original = page.read_text()
                page.write_text(original.replace("latest/download/", "download/v0.18.0/"))
                check = self.command("python3", "tools/check_docs.py")
                self.assertNotEqual(check.returncode, 0)
                self.assertIn(name, check.stderr)
                page.write_text(original)

    def test_both_installer_links_must_serve_the_reviewed_size(self):
        (self.work / "Siloquy.dmg").write_bytes(b"image")
        curl = self.work / "curl"
        curl.write_text("""#!/bin/bash
case "${!#}" in
  https://github.com/vmlrodrigues/Siloquy/releases/download/v1.0.0/Siloquy.dmg)
    echo "$VERSIONED" ;;
  https://github.com/vmlrodrigues/Siloquy/releases/latest/download/Siloquy.dmg)
    echo "$LATEST" ;;
  *) exit 1 ;;
esac
""")
        sleep = self.work / "sleep"
        sleep.write_text("#!/bin/bash\\nexit 0\\n")
        sleep.chmod(0o700)
        for versioned, latest, ok in [
            ("200 5", "200 5", True), ("404 5", "200 5", False),
            ("200 5", "200 4", False), ("200 0", "200 5", False)
        ]:
            with self.subTest(versioned=versioned, latest=latest):
                check = self.command("bash", ROOT / "scripts/dmg/check-download.sh",
                                     "1.0.0", "Siloquy.dmg", VERSIONED=versioned, LATEST=latest)
                self.assertEqual(check.returncode == 0, ok, check.stderr)
