#!/usr/bin/env python3
"""Zero-dependency public repository hygiene check for BetterShot.

Scans tracked files for personal filesystem paths, private Apple Team IDs,
private repository references, hardcoded secrets or tokens, and AI attribution
markers.
"""
import re
import subprocess
import sys
from pathlib import Path

FORBIDDEN_TEAM_ID = "RL574" + "WT5NJ"
PRIVATE_REPO_REF = "better-shot-" + "private"
DOC_TEST_GITHUB_TOKEN = "ghp_" + "16C7e42F292c6912E7710c838347Ae178B4a"

PERSONAL_USER_PATH = re.compile(
    r"/Users/(?!Shared/|you/|name/|user/|username/)[A-Za-z0-9._-]+"
)
PRIVATE_KEY_HEADER = re.compile(
    r"-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP )?PRIVATE KEY-----"
)
SECRET_PATTERNS = [
    ("hardcoded OpenAI/Anthropic key", re.compile(r"\bsk-(?:ant|proj)-[A-Za-z0-9_-]{20,}\b")),
    ("hardcoded GitHub token", re.compile(r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b")),
    ("hardcoded GitHub fine-grained PAT", re.compile(r"\bgithub_pat_[A-Za-z0-9_]{20,}\b")),
    ("hardcoded AWS access key", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("hardcoded Slack token", re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")),
    ("hardcoded Google API key", re.compile(r"\bAIza[0-9A-Za-z_-]{35}\b")),
]
AI_ATTRIBUTION_PATTERNS = [
    (
        "AI Co-Authored-By trailer",
        re.compile(
            r"(?i)\bco-authored-by\s*:[^\n]*(?:claude|anthropic|openai|chatgpt|gpt-|gemini|codex|copilot|cursor|antigravity|\bai\b)"
        ),
    ),
    (
        "AI Generated-with/by marker",
        re.compile(
            r"(?i)\bgenerated\s+(?:with|by)\s+(?:\[?\s*(?:claude|anthropic|openai|chatgpt|gemini|codex|copilot|cursor|antigravity)\b|ai\b)"
        ),
    ),
    (
        "AI author email",
        re.compile(r"(?i)\b(?:noreply|claude|codex|gemini|copilot)@(?:anthropic|openai)\.com\b"),
    ),
]


def tracked_files(root: Path) -> list[Path]:
    """Return tracked file paths relative to root using git ls-files."""
    try:
        result = subprocess.run(
            ["git", "-C", str(root), "ls-files", "-z"],
            check=True,
            capture_output=True,
        )
        entries = [entry for entry in result.stdout.decode("utf-8", errors="replace").split("\0") if entry]
        return [Path(entry) for entry in entries]
    except (subprocess.CalledProcessError, FileNotFoundError):
        return sorted(
            p.relative_to(root)
            for p in root.rglob("*")
            if p.is_file() and ".git" not in p.parts
        )


def scan_file(root: Path, relative: Path) -> list[str]:
    """Scan one tracked text file and return formatted hygiene findings."""
    full_path = root / relative
    if not full_path.is_file():
        return []
    raw = full_path.read_bytes()
    if b"\x00" in raw[:8192]:
        return []
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        return []

    findings: list[str] = []
    rel_str = relative.as_posix()

    for line_no, line in enumerate(text.splitlines(), 1):
        location = f"{rel_str}:{line_no}"

        if PERSONAL_USER_PATH.search(line):
            findings.append(f"{location}: forbidden personal /Users/ path")

        if FORBIDDEN_TEAM_ID in line:
            findings.append(f"{location}: forbidden Apple Team ID")

        if rel_str.startswith("BetterShotMobile/") and "DEVELOPMENT_TEAM" in line:
            findings.append(f"{location}: DEVELOPMENT_TEAM must not be set in BetterShotMobile")

        if PRIVATE_REPO_REF in line.lower():
            findings.append(f"{location}: forbidden private repo reference")

        if PRIVATE_KEY_HEADER.search(line):
            findings.append(f"{location}: hardcoded private key header")

        for label, pattern in SECRET_PATTERNS:
            for match in pattern.finditer(line):
                if rel_str == "Tests/SmartRedactionCheck.swift" and match.group(0) == DOC_TEST_GITHUB_TOKEN:
                    continue
                findings.append(f"{location}: {label}")

        for label, pattern in AI_ATTRIBUTION_PATTERNS:
            if pattern.search(line):
                findings.append(f"{location}: {label}")

    return findings


def main(root: Path) -> int:
    files = tracked_files(root)
    problems: list[str] = []
    for relative in files:
        problems.extend(scan_file(root, relative))

    for problem in problems:
        print(problem)

    if problems:
        print(f"FAIL: {len(problems)} public hygiene finding(s) across {len(files)} tracked files")
        return 1

    print(f"PASS: 0 public hygiene findings across {len(files)} tracked files")
    return 0


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1] if len(sys.argv) > 1 else ".")))
