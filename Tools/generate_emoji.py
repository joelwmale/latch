#!/usr/bin/env python3
"""Builds Latch/Resources/emoji.json from Unicode data.

Usage: generate_emoji.py emoji-test.txt cldr-annotations-en.xml cldr-annotationsDerived-en.xml out.json

Sources (Unicode License v3):
  https://unicode.org/Public/emoji/latest/emoji-test.txt
  https://github.com/unicode-org/cldr/blob/main/common/annotations/en.xml
  https://github.com/unicode-org/cldr/blob/main/common/annotationsDerived/en.xml
"""
import json
import re
import sys
import xml.etree.ElementTree as ET

SKIN_TONES = {chr(c) for c in range(0x1F3FB, 0x1F400)}

# Most-used emoji, most common first, after the Unicode Consortium's 2021 emoji frequency
# ranking (https://home.unicode.org/emoji/emoji-frequency/). Written out as "r" (1-based).
COMMON = (
    "😂❤️🤣👍😭🙏😘🥰😍😊🎉😁💕🥺😅🔥☺️🤦♥️🤷🙄😆🤗😉🎂🤔👏🙂😳🥳😎👌💜😔💪✨💖👀😋😏😢👉💗😩💯🌹💞🎈💙"
    "😃😡💐😜🙈🤞😄🤤🙌🤪❣️😀💋💀👇💔😌💓🤩🙃😬😱😴🤭😐🌞😒😇🌸😈🎶✌️🎊🥵😞💚☀️🖤💰😚👑🎁💥🙋☹️😑🥴👈💩✅"
)


def load_annotations(paths):
    names, keywords = {}, {}
    for path in paths:
        for node in ET.parse(path).getroot().iter("annotation"):
            cp = node.get("cp")
            text = (node.text or "").strip()
            if node.get("type") == "tts":
                names[cp] = text
            else:
                keywords[cp] = [k.strip() for k in text.split("|") if k.strip()]
    return names, keywords


def split_emoji(text):
    """Splits a run of emoji, keeping a trailing VS16 with its base."""
    out = []
    for ch in text:
        if ch == "\ufe0f" and out:
            out[-1] += ch
        else:
            out.append(ch)
    return out


def main(test_path, annotations, derived, out_path):
    names, keywords = load_annotations([annotations, derived])
    line = re.compile(r"^([0-9A-F ]+?)\s*;\s*fully-qualified\s*#\s*(\S+)\s+E[\d.]+\s+(.+)$")
    common = {}
    for ch in split_emoji(COMMON):
        common.setdefault(ch, len(common) + 1)
    entries, group = [], ""
    for raw in open(test_path, encoding="utf-8"):
        if raw.startswith("# group:"):
            group = raw.split(":", 1)[1].strip()
            continue
        match = line.match(raw.strip())
        if not match or group == "Component":
            continue
        emoji = "".join(chr(int(cp, 16)) for cp in match.group(1).split())
        if any(ch in SKIN_TONES for ch in emoji):
            continue
        bare = emoji.replace("️", "")
        name = names.get(emoji) or names.get(bare) or match.group(3)
        words = keywords.get(emoji) or keywords.get(bare) or []
        entry = {"e": emoji, "n": name, "k": [w for w in words if w.lower() != name.lower()], "g": group}
        rank = common.get(emoji) or common.get(bare)
        if rank:
            entry["r"] = rank
        entries.append(entry)

    with open(out_path, "w", encoding="utf-8") as out:
        json.dump(entries, out, ensure_ascii=False, separators=(",", ":"))
    print(f"{len(entries)} emoji -> {out_path}")


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    main(*sys.argv[1:])
