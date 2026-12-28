"""Apply the product name to app-owned Swift copy after the other overlays.

Use SwiftSyntax offsets, not replacements over entire source lines. Only
literal segments can change, never Swift expressions, dynamic titles, file
contents, configuration keys, or the names of the types implementing them.
"""
import json
from pathlib import Path
import re
import subprocess
import tempfile


SCANNER = Path(__file__).resolve().parents[1] / "Localization" / "Scan.swift"
LABEL = re.compile(r'(?<![A-Za-z0-9_./\\-])(?:BCD|iDeck)(?![A-Za-z0-9_-])')
# Stable external contracts, license copy and generated-file sentinels.
LITERALS = {
    "BCD", "iDeck", "BCD (Capcom's codec notice)", "BCD Violet",
    "GOGGalaxyClient/2.0 BCD", "BCD's additional terms (GPL-3.0 section 7)",
}
LOG_CALLS = {"log", "event", "trace", "fputs", "fprintf", "os_log", "debug", "record"}
JIT_COPY = {"StikJITHelper.swift", "JITSetup.swift", "JITNetwork.swift", "EntitlementChecker.swift",
            "ContentView.swift", "JITBuiltInHost.swift"}


def is_copy(row):
    value = "{}".join(row["parts"])
    if not LABEL.search(value) or value in LITERALS:
        return False
    if row["file"] in JIT_COPY and row["call"] in LOG_CALLS:
        # Some recovery guidance is also displayed in the diagnostic console.
        # Protocol prefixes like [jit-helper] contain no product labels.
        return True
    if value.startswith(("#", "[", "rem ", "Includes work from BCD by ", "BCD and Madeira are built on ")):
        return False
    if row["context"] in ("userAgent", "attribution", "opening", "closing"):
        return False
    if row["call"] in LOG_CALLS | {"appendingPathComponent", "range", "setValue", "writeString"}:
        return False
    if "上游项目 BCD Games" in value or "基于 Madeira 和 BCD " in value or "上游 BCD " in value:
        return False
    # Graphics API values are saved with a library entry. Its visible title
    # is a different field. Do not change the persisted API name.
    if value == "BCD Dock" and row["label"] != "title":
        return False
    return " " in value or bool(re.search(r'[一-龥]', value))


def rewrite(text, rows):
    edits = {}
    for row in rows:
        if not is_copy(row):
            continue
        start = row["offset"]
        if text[start:start + row["length"]] != row["literal"].encode():
            raise ValueError("Source changed during product labelling: " + row["file"])
        for token in row["segments"]:
            left, count = token["offset"], token["length"]
            if left < start or left + count > start + row["length"]:
                raise ValueError("Unexpected Swift string boundary")
            original = text[left:left + count].decode()
            branded = LABEL.sub("GLaDiOS", original)
            if branded != original:
                edits[left] = (left + count, branded.encode())
    limit = len(text)
    for left in sorted(edits, reverse=True):
        right, value = edits[left]
        if right > limit:
            raise ValueError("Overlapping Swift string segments")
        text = text[:left] + value + text[right:]
        limit = left
    return text, len(edits)


def scan(app, mode="--product", extra=()):
    with tempfile.TemporaryDirectory() as folder:
        binary = Path(folder) / "copy"
        swiftc = Path(subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip())
        host = swiftc.parent.parent / "lib/swift/host"
        subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-I", host, "-L", host,
                        "-Xlinker", "-rpath", "-Xlinker", host, SCANNER, "-o", binary], check=True)
        output = subprocess.check_output([binary, *([mode] if mode else []), app, *extra])
        for line in output.splitlines():
            rows = json.loads(line)
            if rows:
                yield rows


def apply(app):
    count = 0
    for rows in scan(app):
        path = app / rows[0]["file"]
        if not path.is_file() or path.is_symlink() or not path.resolve().is_relative_to(app.resolve()):
            raise ValueError("Invalid Swift source path")
        result, changes = rewrite(path.read_bytes(), rows)
        if changes:
            count += changes
            if b"Modified 2026-12-22 for GLaDiOS" not in result:
                result = b"// Modified for GLaDiOS: application display text only.\n" + result
            path.write_bytes(result)
    print("GLaDiOS Swift display segments", count)
    generated_copy(app)


def tuning_guidance(text):
    """Update English recommendations only. Matching rules and evidence stay intact."""
    if 'GetMoreRam' not in text:
        return text
    text = re.sub(r"([Aa])dd (?:it|them|the limit) with GetMoreRam .*?paid developer account\.",
                  lambda m: ("R" if m[1]=="A" else "r") +
                  "equest the missing entitlements when signing, then verify them in Installation Check.", text)
    text = (text.replace("Reinstall GLaDiOS with those entitlements (GetMoreRam, or a paid developer account).",
                         "Request both entitlements when signing and verify them in Installation Check.")
            .replace("Extended virtual addressing (with GetMoreRam)", "Extended Virtual Addressing")
            .replace("Sign GLaDiOS with a paid developer account, or add extended virtual addressing (GetMoreRam with SideStore or LiveContainer),",
                     "Request Extended Virtual Addressing when signing")
            .replace(" (GetMoreRam with SideStore or LiveContainer, or a paid developer account)", ""))
    if 'GetMoreRam' in text:
        raise ValueError("Review new signing guidance in AutoTune")
    return text


def generated_copy(app):
    # The generated lists contain both explanatory copy and machine-read
    # matching rules. Do not touch evidence, flags, choice keys, file paths
    # or the original downloadable catalogs.
    literal = r'"(?:[^"\\\n]|\\.)*"'
    for file, prefix in (("ConfigCatalog.generated.swift", r'(\b(?:title|note): )'),
                         ("AutoTuneRules.generated.swift", r'(^ *"(?:reason|lead)": )')):
        path = app / file
        text = path.read_text()
        pattern = re.compile(prefix + '(' + literal + ')', re.MULTILINE)
        def render(match):
            text = LABEL.sub("GLaDiOS", match[2])
            return match[1] + tuning_guidance(text)
        labelled, count = pattern.subn(render, text)
        if not count:
            raise ValueError("Unknown generated copy layout: " + file)
        if labelled != text:
            path.write_text("// GLaDiOS: updated generated display text only.\n" + labelled)
