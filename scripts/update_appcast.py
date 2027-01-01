#!/usr/bin/env python3
"""Prepend a new release entry to appcast.xml.

Usage: update_appcast.py VERSION ED_SIGNATURE LENGTH

Called by `make publish`. Embed recent Mac releases from CHANGES.md as
inline HTML. Sparkle marks the installed build so the update window can
hide changes the user already has.
"""
import sys
import os
import re
import html
from datetime import datetime, timezone


MAX_RELEASES = 3
CHANGELOG_URL = "https://github.com/vmlrodrigues/Siloquy/blob/main/CHANGES.md"


def _inline(text):
    """Escape HTML, then render `code` spans and **bold** into inline tags.

    Sparkle shows the appcast <description> as HTML, so markdown emphasis has to
    be converted or it renders as literal asterisks in the update dialog.
    """
    out = html.escape(text)
    out = re.sub(r"`([^`]+)`", r"<code>\1</code>", out)
    out = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", out)
    return out


def _recent_releases(version, changes_path):
    """Read up to MAX_RELEASES entries, starting at the exact version requested."""
    releases = []
    try:
        with open(changes_path, encoding="utf-8") as changes:
            for line in changes:
                match = re.match(r"^###\s+(\S+)", line)
                if match:
                    number = match.group(1)
                    if not releases and number != version:
                        continue
                    if len(releases) == MAX_RELEASES:
                        break
                    body = []
                    releases.append((number, line[4:].strip(), body))
                elif releases:
                    body.append(line)
    except OSError:
        return []
    return releases


def _render_release(number, heading, lines):
    """Keep each release in a separate sibling so Sparkle can hide older ones."""
    parts = [
        f'    <section data-sparkle-version="{html.escape(number)}">',
        f"    <h2>{_inline(heading)}</h2>",
    ]
    in_list, bullet = False, None

    def flush():
        nonlocal bullet
        if bullet is not None:
            parts.append(f"      <li>{_inline(bullet.strip())}</li>")
            bullet = None

    def close_list():
        nonlocal in_list
        if in_list:
            parts.append("    </ul>")
            in_list = False

    for line in lines:
        s = line.strip()
        if s.startswith("#### "):
            flush()
            close_list()
            parts.append(f"    <h3>{_inline(s[5:].strip())}</h3>")
        elif s.startswith("- "):
            flush()
            if not in_list:
                parts.append("    <ul>")
                in_list = True
            bullet = s[2:]
        elif s.startswith("---"):
            flush()
            close_list()
        elif s == "":
            flush()
        elif bullet is not None:
            bullet += " " + s  # continuation of the current bullet
    flush()
    close_list()
    parts.append("    </section>")
    return "\n".join(parts)


def render_notes_html(version, changes_path):
    """The full history link remains visible even if the local notes are missing."""
    body_html = "\n".join(_render_release(*entry) for entry in _recent_releases(version, changes_path))
    return (
        "\n"
        "    <style>\n"
        "      body { background:#fff; color:#1d1d1f; margin:0; padding:14px 16px;\n"
        "             font:13px/1.5 -apple-system, system-ui, sans-serif; }\n"
        "      h2 { font-size:1.6em; font-weight:700; color:#0a84ff; margin:1.4em 0 .4em; }\n"
        "      section:first-of-type h2 { margin-top:.1em; }\n"
        "      .sparkle-installed-version, .sparkle-installed-version ~ section { display:none; }\n"
        "      a:link, a:visited { color:#0066cc; }\n"
        "      h3 { font-size:.8em; font-weight:700; text-transform:uppercase;\n"
        "           letter-spacing:.05em; color:#86868b; margin:1.1em 0 .35em; }\n"
        "      ul { margin:.2em 0 .9em; padding-left:1.25em; }\n"
        "      li { margin:.35em 0; }\n"
        "      code { font-family:ui-monospace, SFMono-Regular, monospace; font-size:.88em;\n"
        "             background:#f0f0f2; padding:.08em .35em; border-radius:4px; }\n"
        "      strong { font-weight:700; }\n"
        "    </style>\n"
        f"{body_html}\n"
        f'    <footer><a href="{CHANGELOG_URL}">View full Mac changelog</a></footer>\n'
    )


def main():
    if len(sys.argv) != 4:
        print(f"Usage: {sys.argv[0]} VERSION ED_SIGNATURE LENGTH", file=sys.stderr)
        sys.exit(1)

    version, ed_sig, length = sys.argv[1], sys.argv[2], sys.argv[3]
    pub_date = datetime.now(timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")

    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    download_url = (
        f"https://github.com/vmlrodrigues/Siloquy/releases/download/v{version}/Siloquy.dmg"
    )

    notes_html = render_notes_html(version, os.path.join(repo_root, "CHANGES.md"))
    # Guard against the (very unlikely) CDATA terminator appearing in the notes.
    notes_html = notes_html.replace("]]>", "]]]]><![CDATA[>")

    item = (
        f"        <item>\n"
        f"            <title>Siloquy {version}</title>\n"
        f"            <pubDate>{pub_date}</pubDate>\n"
        f"            <sparkle:version>{version}</sparkle:version>\n"
        f"            <sparkle:shortVersionString>{version}</sparkle:shortVersionString>\n"
        f"            <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>\n"
        f"            <sparkle:fullReleaseNotesLink>{CHANGELOG_URL}</sparkle:fullReleaseNotesLink>\n"
        f"            <description><![CDATA[{notes_html}            ]]></description>\n"
        f"            <enclosure\n"
        f'                url="{download_url}"\n'
        f'                sparkle:edSignature="{ed_sig}"\n'
        f'                length="{length}"\n'
        f'                type="application/octet-stream"/>\n'
        f"        </item>"
    )

    appcast_path = os.path.join(repo_root, "appcast.xml")
    with open(appcast_path) as f:
        content = f.read()

    # Prepend before the first <item>, or before </channel> if the feed is empty.
    if "<item>" in content:
        content = content.replace("<item>", item + "\n        <item>", 1)
    else:
        content = content.replace("    </channel>", item + "\n    </channel>")

    with open(appcast_path, "w") as f:
        f.write(content)

    print(f"  ✓ appcast.xml updated with v{version} (inline release notes)")


if __name__ == "__main__":
    main()
