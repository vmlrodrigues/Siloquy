"""Validate links locally and, before releasing the app, check the public copy."""
import argparse
import hashlib
from html.parser import HTMLParser
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
SITE = "https://siloquy.jeunj.com/"
INSTALLER = "https://github.com/vmlrodrigues/Siloquy/releases/latest/download/Siloquy.dmg"
TESTFLIGHT = "https://apps.apple.com/app/testflight/id899247664"
INVITE = "https://testflight.apple.com/join/nj5nTEAn"
MAC_PAGES = ("dictate-to-ai.html", "guide.html", "index.html")
PREVIEWS = ("iphone-ready.png", "iphone-listening.png", "iphone-copied.png")
# Explicit allowlist, in upload order. Never publish scratch files from docs/.
FILES = ("siloquy.svg", "site.css", "site.js", *PREVIEWS, "testflight.png",
         "about.html", "iphone-privacy.html", "iphone.html", "dictate-to-ai.html",
         "guide.html", "enhancement-pipeline.md", "index.html")


def public_path(root, name):
    # A CDN can cache even a 404 for hours. Verify the exact URL browsers use.
    if name.endswith((".css", ".js", ".svg", ".png")):
        digest = hashlib.sha256((root / "docs" / name).read_bytes()).hexdigest()
        return f"{name}?v={digest[:10]}"
    return name


class Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = set()
        self.links = []
        self.in_main_nav = False
        self.main_nav_links = []
        self.download_buttons = []
        self.invitations = []
        self.testflight_apps = []

    def handle_starttag(self, tag, attrs):
        if tag == "nav":
            self.in_main_nav = dict(attrs).get("aria-label") == "Main"
        if tag == "a":
            attributes = dict(attrs)
            if self.in_main_nav:
                self.main_nav_links.append(attributes.get("href"))
            classes = (attributes.get("class") or "").split()
            if "primary" in classes or "download" in classes:
                self.download_buttons.append(attributes.get("href"))
            if "beta-invite" in classes:
                self.invitations.append(attributes.get("href"))
            if "testflight-app" in classes:
                self.testflight_apps.append(attributes.get("href"))
        for key, value in attrs:
            if key == "id":
                if not value or value in self.ids:
                    raise ValueError(f"Missing or duplicate id {value!r}")
                self.ids.add(value)
            if key in ("href", "src"):
                self.links.append(value)
            if key in ("aria-controls", "aria-labelledby"):
                self.links.extend("#" + target for target in value.split())

    def handle_endtag(self, tag):
        if tag == "nav":
            self.in_main_nav = False


def check_links(root):
    pages = {}
    for name in FILES:
        path = root / "docs" / name
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Missing, empty or linked file: {name}")
        page = pages[name] = Page()
        if name.endswith(".html"):
            page.feed(path.read_text(encoding="utf-8"))
            page.close()
            if name in MAC_PAGES and page.download_buttons != [INSTALLER]:
                raise ValueError(f"Missing or incorrect main Download for Mac button in {name}")
            if name == "iphone.html":
                if (page.download_buttons != [INVITE] or page.invitations != [INVITE, INVITE]
                        or page.testflight_apps != [TESTFLIGHT]
                        or public_path(root, "testflight.png") not in page.links):
                    raise ValueError("Check the iPhone beta and TestFlight invitation links")
                if not {"iphone-privacy.html", "iphone-privacy.html#testflight"}.issubset(page.links):
                    raise ValueError("Missing iPhone privacy policy link")
                for preview in PREVIEWS:
                    if public_path(root, preview) not in page.links:
                        raise ValueError(f"Missing or stale iPhone preview: {preview}")
            if name == "index.html" and "iphone.html" not in page.links:
                raise ValueError("Missing iPhone page link on the homepage")
            if name in ("index.html", "iphone.html") and "about.html" not in page.main_nav_links:
                raise ValueError(f"Missing About link in main navigation of {name}")
            if name != "about.html" and "about.html" not in page.links:
                raise ValueError(f"Missing About link in {name}")
        elif name.endswith(".md"):
            page.links = re.findall(r"\]\(([^)]+)\)", path.read_text(encoding="utf-8"))

    # README links go to the public site. Links inside bundled pages stay relative.
    readme = (root / "README.md").read_text(encoding="utf-8")
    pages["README.md"] = Page()
    pages["README.md"].links = re.findall(re.escape(SITE) + r"([^)]+)\)", readme)
    count = 0
    for name, page in pages.items():
        for link in page.links:
            url = urlsplit(link)
            if url.path.lower().endswith(".dmg") and link != INSTALLER:
                raise ValueError(f"Unexpected installer link in {name}: {link!r}")
            if url.hostname == "testflight.apple.com" and link != INVITE:
                raise ValueError(f"Unreviewed TestFlight invitation in {name}")
            if url.scheme == "https" and url.netloc and url.netloc != urlsplit(SITE).netloc:
                continue
            if link == "mailto:siloquy@jeunj.com":
                continue
            target = url.path or name
            if (not link or url.scheme or url.netloc or target not in FILES or
                    (url.fragment and url.fragment not in pages[target].ids)):
                raise ValueError(f"Broken or non-portable link in {name}: {link!r}")
            expected = public_path(root, target)
            if expected != target and link != expected:
                raise ValueError(f"Stale asset URL in {name}: use {expected}")
            count += 1
    print(f"Verified {count} local links, assets and section references.", file=sys.stderr)


def check_live(root):
    errors = []
    # A 200 response alone can be the old guide, an error page or a stale cache.
    for name in (*FILES, ""):
        url = SITE + public_path(root, name)
        result = subprocess.run(["curl", "--fail", "--silent", "--show-error",
                                 "--max-time", "20", "--compressed", url],
                                stdout=subprocess.PIPE)
        if result.returncode:
            errors.append(f"Could not fetch {url}")
            continue
        expected = (root / "docs" / (name or "index.html")).read_bytes()
        if result.stdout == expected:
            continue
        # Cloudflare consumes these directives. Still compare the full mailto
        # address, label and every other byte of the delivered page.
        if not name or name.endswith(".html"):
            expected = expected.replace(b"<!--email_off-->", b"").replace(b"<!--/email_off-->", b"")
        if result.stdout != expected:
            errors.append(f"Public content differs at {url}")
    if errors:
        raise ValueError("\n".join(errors) + "\nDeploy the reviewed site and recheck before publishing the app.")
    print(f"Verified the homepage and all {len(FILES)} files at {SITE}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--live", action="store_true", help="also compare the public site")
    mode.add_argument("--files", action="store_true", help="list files in deployment order")
    args = parser.parse_args()
    try:
        check_links(ROOT)
        if args.live:
            check_live(ROOT)
        if args.files:
            print(*FILES, sep="\n")
    except (OSError, ValueError) as error:
        sys.exit(str(error))
