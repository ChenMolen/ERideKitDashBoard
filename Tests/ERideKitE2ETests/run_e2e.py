#!/usr/bin/env python3
"""E2E Test Runner & Static/Compliance Gate for ERideKitDashBoard (ERideDash).

Implements Channels A, B, and C:
  - --mode infra : Channel A static architecture, SwiftPM topology, project gen,
                   license/hygiene, legacy cleanup, and App/ structural checks.
  - --mode swift : Channel B standalone SwiftPM E2E suite (zero @testable import).
  - --mode xcode : Channel C Debug + Release iOS Simulator xcodebuild (0 warnings)
                   + Release binary symbol exclusion check (sendRawHex/DebugProbe).
  - --mode full  : Runs infra + swift + xcode end-to-end.
  - --self-test  : Runs unit tests of run_e2e.py, feature_matrix.json, fixtures,
                   and synthetic negative violation tests in isolated temp dirs.
"""

from __future__ import annotations

import argparse
import dataclasses
import datetime
import json
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from typing import Any, Dict, List, Optional, Sequence, Tuple

E2E_ROOT = pathlib.Path(__file__).resolve().parent
REPO_ROOT = E2E_ROOT.parents[1]
FIXTURES_DIR = E2E_ROOT / "Sources" / "E2ETestSupport" / "Fixtures"

EXPECTED_LIBS = [
    "CKCP",
    "ERideDomain",
    "ERideRadio",
    "ERideCore",
    "ERideRendering",
    "ERideNavigation",
    "ERidePreviewServer",
    "PluginBatteryANTBMS",
    "PluginBatteryDalyBMS",
    "PluginBatteryJKBMS",
    "PluginControllerFarDriver",
    "PluginControllerLingbo",
    "PluginVehicleNinebot",
    "PluginVehicleM365",
    "PluginVehicleOpenCAN",
    "PluginDisplayNinebot",
    "PluginDisplayZeeho",
    "PluginDisplayOpenCast",
]

EXPECTED_TEST_TARGETS = [
    "ERideDomainTests",
    "ERideRadioTests",
    "ERideCoreTests",
    "ERideRenderingTests",
    "ERideNavigationTests",
    "ERidePreviewServerTests",
    "PluginBatteryANTBMSTests",
    "PluginBatteryDalyBMSTests",
    "PluginBatteryJKBMSTests",
    "PluginControllerFarDriverTests",
    "PluginControllerLingboTests",
    "PluginVehicleNinebotTests",
    "PluginVehicleM365Tests",
    "PluginVehicleOpenCANTests",
    "PluginDisplayNinebotTests",
    "PluginDisplayZeehoTests",
    "PluginDisplayOpenCastTests",
]

KERNEL_MODULES = [
    "ERideDomain",
    "ERideRadio",
    "ERideCore",
    "ERideRendering",
    "ERideNavigation",
    "ERidePreviewServer",
]

STREAMING_FILES = [
    "NinebotProtocol.swift",
    "NinebotH264Encoder.swift",
    "NinebotUDPSocket.swift",
    "NinebotKCPVideo.swift",
]

LEGACY_REMOVED_PATHS = [
    "LingboDashBoard.xcodeproj",
    "App/LingboDashBoard-Bridging-Header.h",
    "App/LingboDashBoard.entitlements",
    "App/LingboDashBoardApp.swift",
    "Tests/LingboDashBoardTests",
    "App/BLE",
    "App/Background",
    "App/Coordinator",
    "App/Models",
    "App/Navigation",
    "App/PreviewServer",
    "App/Rendering",
    "App/Streaming",
    "App/Telemetry",
]


@dataclasses.dataclass
class CheckResult:
    check_id: str
    features: List[str]
    channel: str
    passed: bool
    details: str
    duration_sec: float = 0.0
    violations: List[str] = dataclasses.field(default_factory=list)


# ---------------------------------------------------------------------------
# Swift Source Stripping & Static Guard Helpers (Pure Python 3)
# ---------------------------------------------------------------------------

def strip_swift_comments(text: str, strip_strings: bool = False) -> str:
    """Replace // and /* ... */ comments with spaces while preserving line numbers.

    Properly tracks Swift single-line ("..."), multi-line (\"\"\"...\"\"\"),
    raw (#"..."#, #\"\"\"...\"\"\"#), escapes, and string interpolation (\\(...))
    so quotes inside multiline strings or comments never desynchronize parsing.
    When strip_strings=True, string literal contents (not delimiters/newlines)
    are also replaced with spaces.
    """
    out: List[str] = []
    i = 0
    n = len(text)
    in_line_comment = False
    block_depth = 0
    # Stack entries: ("str", multiline: bool, hashes: int) or ("interp", paren_depth: int)
    string_stack: List[Tuple[Any, ...]] = []

    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""

        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                out.append("\n")
            else:
                out.append(" ")
            i += 1
            continue

        if block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                out.append("  ")
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                out.append("  ")
                i += 2
            elif ch == "\n":
                out.append("\n")
                i += 1
            else:
                out.append(" ")
                i += 1
            continue

        if string_stack and string_stack[-1][0] == "str":
            _, multiline, hashes = string_stack[-1]
            if ch == "\\":
                hash_seq = "#" * hashes
                if text[i + 1 : i + 1 + hashes] == hash_seq:
                    j = i + 1 + hashes
                    if j < n:
                        esc_ch = text[j]
                        if esc_ch == "(":
                            out.append(" " * (1 + hashes + 1) if strip_strings else text[i : j + 1])
                            string_stack.append(("interp", 1))
                            i = j + 1
                            continue
                        if esc_ch == "\n":
                            out.append((" " * (1 + hashes) if strip_strings else text[i:j]) + "\n")
                            i = j + 1
                            continue
                        out.append(" " * (1 + hashes + 1) if strip_strings else text[i : j + 1])
                        i = j + 1
                        continue
            if multiline:
                close_seq = '"""' + ("#" * hashes)
                if text[i : i + len(close_seq)] == close_seq:
                    out.append(close_seq)
                    string_stack.pop()
                    i += len(close_seq)
                    continue
                if ch == "\n":
                    out.append("\n")
                else:
                    out.append(" " if strip_strings else ch)
                i += 1
                continue
            else:
                if ch == "\n":
                    # Recover gracefully if a single-line string is unclosed before EOL
                    string_stack.pop()
                    out.append("\n")
                    i += 1
                    continue
                close_seq = '"' + ("#" * hashes)
                if text[i : i + len(close_seq)] == close_seq:
                    out.append(close_seq)
                    string_stack.pop()
                    i += len(close_seq)
                    continue
                out.append(" " if strip_strings else ch)
                i += 1
                continue

        if ch == "/" and nxt == "/":
            in_line_comment = True
            out.append("  ")
            i += 2
            continue
        if ch == "/" and nxt == "*":
            block_depth = 1
            out.append("  ")
            i += 2
            continue

        if string_stack and string_stack[-1][0] == "interp":
            paren_depth = string_stack[-1][1]
            if ch == "(":
                string_stack[-1] = ("interp", paren_depth + 1)
                out.append(ch)
                i += 1
                continue
            if ch == ")":
                if paren_depth <= 1:
                    string_stack.pop()
                else:
                    string_stack[-1] = ("interp", paren_depth - 1)
                out.append(ch)
                i += 1
                continue

        # Check string / raw string literal start: #*" or #*"""
        if ch == "#" or ch == '"':
            hashes = 0
            while i + hashes < n and text[i + hashes] == "#":
                hashes += 1
            if i + hashes < n and text[i + hashes] == '"':
                if text[i + hashes : i + hashes + 3] == '"""':
                    open_seq = text[i : i + hashes + 3]
                    out.append(open_seq)
                    string_stack.append(("str", True, hashes))
                    i += hashes + 3
                    continue
                open_seq = text[i : i + hashes + 1]
                out.append(open_seq)
                string_stack.append(("str", False, hashes))
                i += hashes + 1
                continue
            if hashes > 0:
                out.append("#" * hashes)
                i += hashes
                continue

        out.append(ch)
        i += 1

    return "".join(out)


def iter_swift_files(root: pathlib.Path) -> List[pathlib.Path]:
    if not root.exists():
        return []
    return sorted(p for p in root.rglob("*.swift") if p.is_file())


def check_e2e_zero_testable_import(e2e_root: pathlib.Path) -> List[str]:
    violations: List[str] = []
    pattern = re.compile(r"(?:^|\s)@testable\s+import\b")
    for path in iter_swift_files(e2e_root):
        raw = path.read_text(encoding="utf-8", errors="replace")
        stripped = strip_swift_comments(raw)
        for lineno, line in enumerate(stripped.splitlines(), start=1):
            if pattern.search(line):
                violations.append(f"{path}:{lineno}: forbidden '@testable import'")
    return violations


def check_kernel_no_vendor_names(packages_root: pathlib.Path) -> List[str]:
    violations: List[str] = []
    vendor_re = re.compile(r"(ninebot|lingbo|segway|zeeho|fardriver|yadea)", re.IGNORECASE)
    niu_word_re = re.compile(r"(?<![a-zA-Z])niu(?![a-zA-Z])", re.IGNORECASE)
    niu_camel_re = re.compile(r"Niu(?=[A-Z]|$)")
    for mod in KERNEL_MODULES:
        mod_dir = packages_root / "Sources" / mod
        if not mod_dir.exists():
            violations.append(f"Missing kernel module directory: {mod_dir}")
            continue
        for path in iter_swift_files(mod_dir):
            raw_lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
            stripped = strip_swift_comments("\n".join(raw_lines))
            for lineno, line in enumerate(stripped.splitlines(), start=1):
                if lineno - 1 < len(raw_lines) and "arch-guard:allow" in raw_lines[lineno - 1]:
                    continue
                m = vendor_re.search(line) or niu_word_re.search(line) or niu_camel_re.search(line)
                if m:
                    violations.append(f"{path}:{lineno}: vendor name '{m.group(0)}' in kernel module '{mod}'")
    return violations


def check_core_domain_no_ui_ble(repo_root: pathlib.Path) -> List[str]:
    violations: List[str] = []
    packages_sources = repo_root / "Packages" / "ERideKit" / "Sources"

    import_prefix = (
        r"^\s*(?:@(?:_exported|testable|_implementationOnly|preconcurrency|_spi\([^)]*\))\s+)*"
        r"(?:(?:public|internal|package|fileprivate|private)\s+)?"
        r"import\s+"
        r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"
    )
    forbidden_core_domain = re.compile(import_prefix + r"(CoreBluetooth|UIKit|SwiftUI|CoreGraphics)\b")
    for mod in ("ERideDomain", "ERideCore"):
        mod_dir = packages_sources / mod
        for path in iter_swift_files(mod_dir):
            stripped = strip_swift_comments(path.read_text(encoding="utf-8", errors="replace"), strip_strings=True)
            for lineno, line in enumerate(stripped.splitlines(), start=1):
                m = forbidden_core_domain.match(line)
                if m:
                    violations.append(f"{path}:{lineno}: forbidden 'import {m.group(1)}' in '{mod}'")

    # ERideRendering, ERideNavigation, ERidePreviewServer, and all Plugin* modules must not import UIKit/SwiftUI
    forbidden_ui = re.compile(import_prefix + r"(UIKit|SwiftUI)\b")
    plugin_mods = sorted(
        p.name for p in packages_sources.glob("Plugin*") if p.is_dir()
    )
    for mod in ("ERideRendering", "ERideNavigation", "ERidePreviewServer", *plugin_mods):
        mod_dir = packages_sources / mod
        for path in iter_swift_files(mod_dir):
            stripped = strip_swift_comments(path.read_text(encoding="utf-8", errors="replace"), strip_strings=True)
            for lineno, line in enumerate(stripped.splitlines(), start=1):
                m = forbidden_ui.match(line)
                if m:
                    violations.append(f"{path}:{lineno}: forbidden 'import {m.group(1)}' in '{mod}'")

    # CBCentralManager allowed ONLY in ERideRadio
    cb_re = re.compile(r"\bCBCentralManager\b")
    for search_root in (packages_sources, repo_root / "App"):
        for path in iter_swift_files(search_root):
            try:
                rel = path.relative_to(packages_sources)
                if rel.parts and rel.parts[0] == "ERideRadio":
                    continue
            except ValueError:
                pass
            stripped = strip_swift_comments(path.read_text(encoding="utf-8", errors="replace"), strip_strings=True)
            for lineno, line in enumerate(stripped.splitlines(), start=1):
                if cb_re.search(line):
                    violations.append(f"{path}:{lineno}: CBCentralManager outside ERideRadio")
    return violations


def check_no_crash_ban_in_sources(sources_roots: Sequence[pathlib.Path]) -> List[str]:
    violations: List[str] = []
    crash_re = re.compile(r"\b(precondition|fatalError)\s*\(|(?<![\w\"])try!(?!\w)")
    for root in sources_roots:
        for path in iter_swift_files(root):
            # Exclude CKCP C files automatically (iter_swift_files only visits .swift)
            raw_lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
            stripped_lines = strip_swift_comments("\n".join(raw_lines)).splitlines()
            for lineno, (raw_line, stripped_line) in enumerate(zip(raw_lines, stripped_lines), start=1):
                if "arch-guard:allow" in raw_line:
                    continue
                if crash_re.search(stripped_line):
                    violations.append(f"{path}:{lineno}: crash-ban pattern ({stripped_line.strip()})")
    return violations


def _is_swift_data_type(type_expr: str) -> bool:
    """Return True if a Swift type annotation refers to Foundation.Data (including Data? / Data!)."""
    t = re.sub(
        r"(?:\b(?:inout|borrowing|consuming|sending)\b|@(?:escaping|autoclosure|Sendable)\b)",
        "",
        type_expr,
    ).strip()
    return bool(re.match(r"^(?:Foundation\.)?Data(?:\.SubSequence)?(?:\s*[?!])?$", t))


def _skip_balanced_parens(s: str, pos: int) -> Optional[int]:
    """If s[pos] == '(', return index right after its matching ')', else None."""
    if pos >= len(s) or s[pos] != "(":
        return None
    depth = 1
    i = pos + 1
    n = len(s)
    while i < n and depth > 0:
        if s[i] == "(":
            depth += 1
        elif s[i] == ")":
            depth -= 1
        i += 1
    return i if depth == 0 else None


def _find_matching_angle(s: str, open_idx: int) -> Optional[int]:
    """If s[open_idx] == '<' looks like a generic arg list, return index of matching '>'."""
    n = len(s)
    if open_idx <= 0 or open_idx >= n or s[open_idx] != "<":
        return None
    prev_ch = s[open_idx - 1]
    if not (prev_ch.isalnum() or prev_ch in "_)]>?"):
        return None
    if s[open_idx : open_idx + 2] in ("<=", "<<"):
        return None

    depth = 1
    p_depth = 0
    b_depth = 0
    i = open_idx + 1
    while i < n:
        ch = s[i]
        if ch == "(":
            p_depth += 1
        elif ch == ")":
            p_depth = max(0, p_depth - 1)
        elif ch == "[":
            b_depth += 1
        elif ch == "]":
            b_depth = max(0, b_depth - 1)
        elif p_depth == 0 and b_depth == 0:
            two = s[i : i + 2]
            if two in ("&&", "||", "==", "!=", "<=", ">="):
                return None
            if ch in ";{}\n":
                return None
            if s[i:].startswith(("let ", "var ", "else ", "where ")):
                return None
            if ch == "<" and s[i - 1 : i + 1] != "->":
                prev_inner = s[i - 1]
                if (prev_inner.isalnum() or prev_inner in "_)]>?, ") and s[i : i + 2] not in ("<=", "<<"):
                    depth += 1
            elif ch == ">" and s[i - 1 : i + 1] != "->":
                depth -= 1
                if depth == 0:
                    return i
        i += 1
    return None


def _split_top_level_commas(s: str) -> List[str]:
    """Split s on commas outside (), [], and matched generic <...>."""
    parts: List[str] = []
    cur: List[str] = []
    p_depth = 0
    b_depth = 0
    i = 0
    n = len(s)
    while i < n:
        ch = s[i]
        if ch == "(":
            p_depth += 1
        elif ch == ")":
            p_depth = max(0, p_depth - 1)
        elif ch == "[":
            b_depth += 1
        elif ch == "]":
            b_depth = max(0, b_depth - 1)
        elif ch == "<" and p_depth == 0 and b_depth == 0:
            close_idx = _find_matching_angle(s, i)
            if close_idx is not None:
                cur.append(s[i : close_idx + 1])
                i = close_idx + 1
                continue
        elif ch == "," and p_depth == 0 and b_depth == 0:
            parts.append("".join(cur))
            cur = []
            i += 1
            continue
        cur.append(ch)
        i += 1
    if cur or parts:
        parts.append("".join(cur))
    return parts


def _extract_func_params(sig: str) -> Tuple[set[str], set[str]]:
    """Extract (data_params, non_data_params) from a possibly multi-line func/init/subscript signature."""
    data_params: set[str] = set()
    non_data_params: set[str] = set()

    # Locate the parameter list '(' after func/init/subscript (skipping generic <...>)
    m = re.search(r"(?<!\.)\b(?:func|init|subscript)\b", sig)
    if not m:
        return data_params, non_data_params
    pos = m.end()
    n = len(sig)
    angle_depth = 0
    while pos < n:
        ch = sig[pos]
        if ch == "<":
            angle_depth += 1
        elif ch == ">" and angle_depth > 0:
            angle_depth -= 1
        elif ch == "(" and angle_depth == 0:
            break
        pos += 1
    if pos >= n or sig[pos] != "(":
        return data_params, non_data_params

    # Extract balanced (...) parameter list
    paren_depth = 0
    start = pos + 1
    end = start
    i = pos
    while i < n:
        ch = sig[i]
        if ch == "(":
            paren_depth += 1
        elif ch == ")":
            paren_depth -= 1
            if paren_depth == 0:
                end = i
                break
        i += 1
    if paren_depth != 0:
        return data_params, non_data_params

    param_body = sig[start:end]
    # Split on top-level commas
    parts: List[str] = []
    cur: List[str] = []
    p_depth = b_depth = a_depth = 0
    for ch in param_body:
        if ch == "(":
            p_depth += 1
        elif ch == ")":
            p_depth = max(0, p_depth - 1)
        elif ch == "[":
            b_depth += 1
        elif ch == "]":
            b_depth = max(0, b_depth - 1)
        elif ch == "<":
            a_depth += 1
        elif ch == ">" and a_depth > 0:
            a_depth -= 1
        elif ch == "," and p_depth == 0 and b_depth == 0 and a_depth == 0:
            parts.append("".join(cur))
            cur = []
            continue
        cur.append(ch)
    if cur:
        parts.append("".join(cur))

    for part in parts:
        # Strip top-level default value '= ...'
        no_default: List[str] = []
        p_d = b_d = a_d = 0
        for ch in part:
            if ch == "(":
                p_d += 1
            elif ch == ")":
                p_d = max(0, p_d - 1)
            elif ch == "[":
                b_d += 1
            elif ch == "]":
                b_d = max(0, b_d - 1)
            elif ch == "<":
                a_d += 1
            elif ch == ">" and a_d > 0:
                a_d -= 1
            elif ch == "=" and p_d == 0 and b_d == 0 and a_d == 0:
                break
            no_default.append(ch)
        clean_part = "".join(no_default).strip()
        if ":" not in clean_part:
            continue
        lhs, rhs = clean_part.split(":", 1)
        lhs_tokens = lhs.strip().split()
        if not lhs_tokens:
            continue
        pname = lhs_tokens[-1]
        if not re.match(r"^[A-Za-z_]\w*$", pname):
            continue
        if _is_swift_data_type(rhs):
            data_params.add(pname)
        else:
            non_data_params.add(pname)

    return data_params, non_data_params


def check_no_data_subscript_in_plugins(packages_root: pathlib.Path) -> List[str]:
    violations: List[str] = []
    sources_dir = packages_root / "Sources"
    if not sources_dir.exists():
        return violations

    func_start_re = re.compile(r"(?<!\.)\b(?:func|init|subscript)\b")
    type_decl_re = re.compile(r"\b(?:struct|class|actor|enum|extension|protocol)\b")
    ctrl_kw_re = re.compile(r"(?<!#)(?<!\.)\b(?:if|guard|while)\b")
    guard_kw_re = re.compile(r"(?<!#)(?<!\.)\bguard\b")
    header_keep_re = re.compile(
        r"(?<!#)(?<!\.)\b(?:struct|class|actor|enum|extension|protocol|if|guard|while)\b"
    )
    non_body_reset_re = re.compile(
        r"^\s*(?:@(?:available|discardableResult|MainActor|objc|inlinable|usableFromInline)\b|\s)*(?:public|internal|private|fileprivate|open|static|class|override|mutating|nonisolated|async|final|weak|unowned|lazy)?\s*(?:func|init|subscript|var|let|struct|class|actor|enum|protocol|extension|typealias|associatedtype)\b"
    )
    slice_step_re = re.compile(r"^\s*(?:\?\s*)?\.\s*(subdata|dropFirst|dropLast|prefix|suffix)\s*\(")
    subdata_start_re = re.compile(r"\.\s*subdata\s*\(")
    data_ctor_start_re = re.compile(r"\b(?:Foundation\.)?Data\s*\(")
    decl_kw_re = re.compile(r"(?<!\.)\b(?:let|var)\b")

    def skip_slice_chain(s: str, pos: int) -> Tuple[int, bool]:
        saw_subdata = False
        while pos < len(s):
            m = slice_step_re.match(s[pos:])
            if not m:
                break
            open_p = pos + m.end() - 1
            after_p = _skip_balanced_parens(s, open_p)
            if after_p is None:
                break
            if m.group(1) == "subdata":
                saw_subdata = True
            pos = after_p
        return pos, saw_subdata

    def lookup_is_data(scopes: List[Dict[str, Any]], name: str) -> bool:
        for sc in reversed(scopes):
            if name in sc["non_data"]:
                return False
            if name in sc["data"]:
                return True
        return False

    def lookup_type_is_data(scopes: List[Dict[str, Any]], name: str) -> bool:
        for sc in reversed(scopes):
            if sc["kind"] == "type":
                if name in sc["non_data"]:
                    return False
                if name in sc["data"]:
                    return True
        return False

    def active_data_vars(scopes: List[Dict[str, Any]]) -> Tuple[set[str], set[str]]:
        vars_set: set[str] = set()
        for sc in scopes:
            vars_set |= sc["data"]
            vars_set -= sc["non_data"]
        type_vars: set[str] = set()
        for sc in scopes:
            if sc["kind"] == "type":
                type_vars |= sc["data"]
                type_vars -= sc["non_data"]
        return vars_set, type_vars

    def classify_rhs_is_data(rhs: str, scopes: List[Dict[str, Any]]) -> Optional[bool]:
        r = rhs.strip()
        if not r:
            return None
        m_cast = re.search(r"\bas[?!]?\s+([^\s;\{]+)\s*$", r)
        if m_cast:
            cast_t = m_cast.group(1)
            if _is_swift_data_type(cast_t):
                return True
            if re.match(r"^\[UInt8\]|^Array\b", cast_t):
                return False
        if re.match(r"^\[UInt8\]\s*\(", r) or re.match(r"^Array\s*(?:<|\()", r):
            return False

        m_data_ctor = re.match(r"^(?:Foundation\.)?Data\s*\(", r)
        if m_data_ctor:
            after = _skip_balanced_parens(r, m_data_ctor.end() - 1)
            if after is not None:
                end, _ = skip_slice_chain(r, after)
                if r[end:].strip() in ("", "?", "!"):
                    return True

        m_base = re.match(r"^(self\.)?([A-Za-z_]\w*)\b", r)
        if m_base:
            is_self = bool(m_base.group(1))
            base = m_base.group(2)
            end, saw_subdata = skip_slice_chain(r, m_base.end())
            if end > m_base.end():
                if r[end:].strip() in ("", "?", "!"):
                    if saw_subdata:
                        return True
                    is_d = lookup_type_is_data(scopes, base) if is_self else lookup_is_data(scopes, base)
                    return True if is_d else False
            rest = r[m_base.end() :]
            if re.match(r"^\s*\??\s*\[", rest):
                is_d = lookup_type_is_data(scopes, base) if is_self else lookup_is_data(scopes, base)
                return True if is_d else (False if is_self else None)
            if rest.strip() in ("", "?", "!"):
                if is_self:
                    return True if lookup_type_is_data(scopes, base) else None
                if lookup_is_data(scopes, base):
                    return True

        for m_subdata in subdata_start_re.finditer(r):
            after = _skip_balanced_parens(r, m_subdata.end() - 1)
            if after is not None:
                end, _ = skip_slice_chain(r, after)
                if r[end:].strip() in ("", "?", "!"):
                    return True
        return None

    def parse_single_declarator(part: str) -> Optional[Tuple[str, Optional[str], Optional[str]]]:
        p = part.strip()
        if not p:
            return None
        p = re.sub(r"^(?:let|var)\b\s*", "", p)
        if not p or re.match(r"^case\b", p):
            return None
        # Find first top-level ':' or single '=' (excluding ==, !=, <=, >=, +=, etc.)
        p_d = 0
        b_d = 0
        i = 0
        n = len(p)
        colon_idx: Optional[int] = None
        eq_idx: Optional[int] = None
        while i < n:
            ch = p[i]
            if ch == "(":
                p_d += 1
            elif ch == ")":
                p_d = max(0, p_d - 1)
            elif ch == "[":
                b_d += 1
            elif ch == "]":
                b_d = max(0, b_d - 1)
            elif ch == "<" and p_d == 0 and b_d == 0:
                close_a = _find_matching_angle(p, i)
                if close_a is not None:
                    i = close_a + 1
                    continue
            elif p_d == 0 and b_d == 0:
                if ch == ":" and colon_idx is None:
                    colon_idx = i
                elif ch == "=":
                    prev_c = p[i - 1] if i > 0 else ""
                    next_c = p[i + 1] if i + 1 < n else ""
                    if prev_c not in "=!<>+-*/%&|^~" and next_c not in "=>":
                        eq_idx = i
                        break
            i += 1

        if colon_idx is not None:
            vname = p[:colon_idx].strip()
            if not re.match(r"^[A-Za-z_]\w*$", vname):
                return None
            if eq_idx is not None:
                t_ann = p[colon_idx + 1 : eq_idx].strip()
                rhs = p[eq_idx + 1 :].strip()
            else:
                t_ann = p[colon_idx + 1 :].strip()
                rhs = None
            if not t_ann:
                return None
            return vname, t_ann, rhs
        if eq_idx is not None:
            vname = p[:eq_idx].strip()
            if not re.match(r"^[A-Za-z_]\w*$", vname):
                return None
            rhs = p[eq_idx + 1 :].strip()
            return vname, None, rhs
        return None

    def process_declarations(seg: str, target_scope: Dict[str, Any], lookup_scopes: List[Dict[str, Any]]) -> None:
        effective_scopes = lookup_scopes if target_scope in lookup_scopes else lookup_scopes + [target_scope]
        pos = 0
        n = len(seg)
        while pos < n:
            m = decl_kw_re.search(seg, pos)
            if not m:
                break
            if re.search(r"\bcase\s+$", seg[: m.start()]):
                pos = m.end()
                continue
            body_start = m.end()
            p_d = 0
            b_d = 0
            i = body_start
            while i < n:
                ch = seg[i]
                if ch == "(":
                    p_d += 1
                elif ch == ")":
                    p_d = max(0, p_d - 1)
                elif ch == "[":
                    b_d += 1
                elif ch == "]":
                    b_d = max(0, b_d - 1)
                elif ch == "<" and p_d == 0 and b_d == 0:
                    close_a = _find_matching_angle(seg, i)
                    if close_a is not None:
                        i = close_a + 1
                        continue
                elif p_d == 0 and b_d == 0:
                    if ch in ";{}":
                        break
                    if (i == body_start or not (seg[i - 1].isalnum() or seg[i - 1] == "_")) and re.match(
                        r"^(?:else|where)\b", seg[i:]
                    ):
                        break
                i += 1
            decl_body = seg[body_start:i]
            for part in _split_top_level_commas(decl_body):
                parsed = parse_single_declarator(part)
                if not parsed:
                    continue
                vname, t_ann, rhs = parsed
                if t_ann is not None:
                    if _is_swift_data_type(t_ann):
                        target_scope["data"].add(vname)
                        target_scope["non_data"].discard(vname)
                    else:
                        target_scope["non_data"].add(vname)
                        target_scope["data"].discard(vname)
                elif rhs is not None:
                    res = classify_rhs_is_data(rhs, effective_scopes)
                    if res is True:
                        target_scope["data"].add(vname)
                        target_scope["non_data"].discard(vname)
                    elif res is False:
                        target_scope["non_data"].add(vname)
                        target_scope["data"].discard(vname)
            pos = i + 1 if i < n and seg[i] == ";" else i

    def find_subscript_violation(eval_seg: str, data_vars: set[str], type_vars: set[str]) -> Optional[str]:
        for m in data_ctor_start_re.finditer(eval_seg):
            after = _skip_balanced_parens(eval_seg, m.end() - 1)
            if after is not None:
                end, _ = skip_slice_chain(eval_seg, after)
                if re.match(r"^\s*\??\s*\[", eval_seg[end:]):
                    return "direct Data subscripting"

        for m in subdata_start_re.finditer(eval_seg):
            after = _skip_balanced_parens(eval_seg, m.end() - 1)
            if after is not None:
                end, _ = skip_slice_chain(eval_seg, after)
                if re.match(r"^\s*\??\s*\[", eval_seg[end:]):
                    return "direct Data subscripting"

        for var in sorted(data_vars | type_vars):
            if var in data_vars:
                for m in re.finditer(rf"(?<!\.)\b{re.escape(var)}\b", eval_seg):
                    end, _ = skip_slice_chain(eval_seg, m.end())
                    if re.match(r"^\s*\??\s*\[", eval_seg[end:]):
                        return f"Data subscripting on '{var}'"
            if var in type_vars:
                for m in re.finditer(rf"\bself\.{re.escape(var)}\b", eval_seg):
                    end, _ = skip_slice_chain(eval_seg, m.end())
                    if re.match(r"^\s*\??\s*\[", eval_seg[end:]):
                        return f"Data subscripting on '{var}'"
        return None

    def parens_balanced(s: str) -> bool:
        depth = 0
        seen_open = False
        for ch in s:
            if ch == "(":
                depth += 1
                seen_open = True
            elif ch == ")":
                depth -= 1
        return seen_open and depth <= 0

    def decl_incomplete(s: str) -> bool:
        stripped_s = s.rstrip()
        if stripped_s.endswith((",", "=", ":")):
            return True
        p_d = 0
        b_d = 0
        for ch in s:
            if ch == "(":
                p_d += 1
            elif ch == ")":
                p_d = max(0, p_d - 1)
            elif ch == "[":
                b_d += 1
            elif ch == "]":
                b_d = max(0, b_d - 1)
        return p_d > 0 or b_d > 0

    for plugin_dir in sorted(sources_dir.glob("Plugin*")):
        if not plugin_dir.is_dir():
            continue
        for path in iter_swift_files(plugin_dir):
            raw_lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
            clean_lines = strip_swift_comments("\n".join(raw_lines), strip_strings=True).splitlines()

            scopes: List[Dict[str, Any]] = [{"kind": "file", "data": set(), "non_data": set()}]
            in_sig = False
            sig_buf = ""
            header_buf = ""
            decl_buf = ""
            prev_expr_seg = ""

            for lineno, (raw_line, line) in enumerate(zip(raw_lines, clean_lines), start=1):
                allow_line = "arch-guard:allow" in raw_line
                # If previous line ended a protocol signature (balanced parens, no body), drop stale sig
                if in_sig and parens_balanced(sig_buf) and non_body_reset_re.match(line):
                    in_sig = False
                    sig_buf = ""

                tokens = re.split(r"([{}])", line)
                line_flagged = False

                for idx, tok in enumerate(tokens):
                    if tok == "{":
                        if decl_buf.strip():
                            process_declarations(decl_buf, scopes[-1], scopes)
                            decl_buf = ""
                        prev_expr_seg = ""
                        if in_sig:
                            d_params, nd_params = _extract_func_params(sig_buf)
                            scopes.append({"kind": "block", "data": d_params, "non_data": nd_params})
                            in_sig = False
                            sig_buf = ""
                            header_buf = ""
                        else:
                            # Handle `guard let ... else {` (binds in enclosing scope) vs `if/while let ... {` (binds in new block)
                            if guard_kw_re.search(header_buf):
                                process_declarations(header_buf, scopes[-1], scopes)
                                scopes.append({"kind": "block", "data": set(), "non_data": set()})
                            elif ctrl_kw_re.search(header_buf):
                                new_sc: Dict[str, Any] = {"kind": "block", "data": set(), "non_data": set()}
                                process_declarations(header_buf, new_sc, scopes)
                                scopes.append(new_sc)
                            else:
                                kind = "type" if type_decl_re.search(header_buf) else "block"
                                scopes.append({"kind": kind, "data": set(), "non_data": set()})
                            header_buf = ""
                        continue

                    if tok == "}":
                        if decl_buf.strip():
                            process_declarations(decl_buf, scopes[-1], scopes)
                            decl_buf = ""
                        prev_expr_seg = ""
                        in_sig = False
                        sig_buf = ""
                        header_buf = ""
                        if len(scopes) > 1:
                            scopes.pop()
                        continue

                    seg = tok
                    # Check if a function/init signature starts in this segment
                    if not in_sig:
                        m_fn = func_start_re.search(seg)
                        if m_fn:
                            before_fn = seg[: m_fn.start()]
                            if decl_buf.strip():
                                process_declarations(decl_buf + ("\n" + before_fn if before_fn.strip() else ""), scopes[-1], scopes)
                                decl_buf = ""
                            elif before_fn.strip():
                                process_declarations(before_fn, scopes[-1], scopes)
                            prev_expr_seg = ""
                            in_sig = True
                            sig_buf = seg[m_fn.start() :]
                        else:
                            header_buf = (header_buf + "\n" + seg) if header_buf else seg
                            # Check closure parameter list right after '{': e.g. `{ (frame: Data) in`
                            if idx > 0 and tokens[idx - 1] == "{":
                                m_cl = re.match(r"^\s*\(([^)]+)\)(?:\s*->\s*[^\{]+)?\s+in\b", seg)
                                if m_cl:
                                    d_cp, nd_cp = _extract_func_params("func _cl(" + m_cl.group(1) + ")")
                                    scopes[-1]["data"] |= d_cp
                                    scopes[-1]["non_data"] |= nd_cp
                            # Only record let/var immediately if NOT inside `if`/`guard`/`while` header waiting for `{`
                            if not ctrl_kw_re.search(header_buf):
                                if decl_buf:
                                    decl_buf = decl_buf + "\n" + seg
                                elif decl_kw_re.search(seg) and not re.search(r"\bcase\s+(?:let|var)\b", seg):
                                    decl_buf = seg
                                if decl_buf and not decl_incomplete(decl_buf):
                                    process_declarations(decl_buf, scopes[-1], scopes)
                                    decl_buf = ""
                    else:
                        sig_buf += "\n" + seg

                    seg_stripped = seg.strip()
                    if seg_stripped:
                        if prev_expr_seg and re.match(r"^(?:\?\s*)?[\.\[]", seg_stripped):
                            eval_seg = prev_expr_seg + "\n" + seg
                        else:
                            eval_seg = seg
                    else:
                        eval_seg = seg

                    if not allow_line and not line_flagged:
                        data_vars, type_vars = active_data_vars(scopes)
                        msg = find_subscript_violation(eval_seg, data_vars, type_vars)
                        if msg:
                            violations.append(f"{path}:{lineno}: {msg}")
                            line_flagged = True

                    if seg_stripped:
                        if seg_stripped.endswith(";"):
                            prev_expr_seg = ""
                        else:
                            prev_expr_seg = eval_seg

                # Clear header_buf on newline if not inside an open statement like if/guard/struct
                if not in_sig and not header_keep_re.search(header_buf):
                    header_buf = ""

    return violations


def check_no_queue_sync_in_sources(sources_roots: Sequence[pathlib.Path]) -> List[str]:
    violations: List[str] = []
    var_sync_re = re.compile(r"\b\w*queue\w*\s*\.\s*sync\b", re.IGNORECASE)
    dq_re = re.compile(r"\bDispatchQueue\b", re.IGNORECASE)
    member_re = re.compile(r"^\s*\.\s*([A-Za-z_]\w*)")
    sync_call_re = re.compile(r"^\s*\.\s*sync\b", re.IGNORECASE)

    for root in sources_roots:
        for path in iter_swift_files(root):
            raw_text = path.read_text(encoding="utf-8", errors="replace")
            raw_lines = raw_text.splitlines()
            clean_text = strip_swift_comments(raw_text, strip_strings=True)
            seen_sync_starts: set[int] = set()
            matches: List[Tuple[int, int, str]] = []

            for m in dq_re.finditer(clean_text):
                pos = m.end()
                n = len(clean_text)
                while pos < n:
                    ws = re.match(r"^\s*", clean_text[pos:])
                    ws_len = ws.end() if ws else 0
                    if pos + ws_len < n and clean_text[pos + ws_len] == "(":
                        after = _skip_balanced_parens(clean_text, pos + ws_len)
                        if after is None:
                            break
                        pos = after
                        continue
                    m_sync = sync_call_re.match(clean_text[pos:])
                    if m_sync:
                        sync_pos = pos + m_sync.start()
                        if sync_pos not in seen_sync_starts:
                            seen_sync_starts.add(sync_pos)
                            matches.append((m.start(), pos + m_sync.end(), clean_text[m.start() : pos + m_sync.end()]))
                        break
                    m_mem = member_re.match(clean_text[pos:])
                    if m_mem:
                        pos += m_mem.end()
                        continue
                    break

            for m in var_sync_re.finditer(clean_text):
                dot_idx = clean_text.find(".", m.start(), m.end())
                if dot_idx != -1 and dot_idx in seen_sync_starts:
                    continue
                if dot_idx != -1:
                    seen_sync_starts.add(dot_idx)
                matches.append((m.start(), m.end(), m.group(0)))

            matches.sort(key=lambda x: x[0])
            for start_off, end_off, raw_snip in matches:
                start_line = clean_text.count("\n", 0, start_off) + 1
                end_line = clean_text.count("\n", 0, end_off) + 1
                if any(
                    0 <= ln - 1 < len(raw_lines) and "arch-guard:allow" in raw_lines[ln - 1]
                    for ln in range(start_line, end_line + 1)
                ):
                    continue
                snippet = " ".join(raw_snip.split())
                violations.append(f"{path}:{start_line}: forbidden queue.sync ({snippet})")
    return violations


_SWIFT_COND_FUNCS = {
    "os",
    "arch",
    "canImport",
    "targetEnvironment",
    "swift",
    "compiler",
    "_compiler_version",
    "_endian",
    "_runtime",
    "_ptrauth",
}


def _tokenize_swift_pp(cond: str) -> List[Tuple[str, str]]:
    tokens: List[Tuple[str, str]] = []
    i = 0
    n = len(cond)
    while i < n:
        ch = cond[i]
        if ch.isspace():
            i += 1
            continue
        if cond[i : i + 2] == "&&":
            tokens.append(("AND", "&&"))
            i += 2
            continue
        if cond[i : i + 2] == "||":
            tokens.append(("OR", "||"))
            i += 2
            continue
        if ch == "!":
            tokens.append(("NOT", "!"))
            i += 1
            continue
        if ch == "(":
            tokens.append(("LPAREN", "("))
            i += 1
            continue
        if ch == ")":
            tokens.append(("RPAREN", ")"))
            i += 1
            continue
        if ch.isalpha() or ch == "_":
            j = i + 1
            while j < n and (cond[j].isalnum() or cond[j] == "_"):
                j += 1
            ident = cond[i:j]
            k = j
            while k < n and cond[k].isspace():
                k += 1
            if k < n and cond[k] == "(" and (j == k or ident in _SWIFT_COND_FUNCS):
                depth = 1
                m = k + 1
                while m < n and depth > 0:
                    if cond[m] == "(":
                        depth += 1
                    elif cond[m] == ")":
                        depth -= 1
                    m += 1
                if depth != 0:
                    return [("INVALID", cond[i:])]
                tokens.append(("ATOM", ident + cond[k:m].strip()))
                i = m
                continue
            tokens.append(("ATOM", ident))
            i = j
            continue
        return [("INVALID", cond[i:])]
    return tokens


def _parse_swift_pp_expr(cond: str) -> Tuple[Any, ...]:
    """Parse a Swift #if condition into a boolean AST with DEBUG=False for Release."""
    tokens = _tokenize_swift_pp(cond)
    if not tokens or any(t[0] == "INVALID" for t in tokens):
        return ("CONST", True)
    pos = 0

    def peek() -> Optional[Tuple[str, str]]:
        return tokens[pos] if pos < len(tokens) else None

    def parse_or() -> Tuple[Any, ...]:
        node = parse_and()
        while peek() and peek()[0] == "OR":  # type: ignore[index]
            nonlocal pos
            pos += 1
            node = ("OR", node, parse_and())
        return node

    def parse_and() -> Tuple[Any, ...]:
        node = parse_unary()
        while peek() and peek()[0] == "AND":  # type: ignore[index]
            nonlocal pos
            pos += 1
            node = ("AND", node, parse_unary())
        return node

    def parse_unary() -> Tuple[Any, ...]:
        tok = peek()
        if tok and tok[0] == "NOT":
            nonlocal pos
            pos += 1
            return ("NOT", parse_unary())
        return parse_primary()

    def parse_primary() -> Tuple[Any, ...]:
        nonlocal pos
        tok = peek()
        if not tok:
            raise ValueError("unexpected EOF")
        if tok[0] == "LPAREN":
            pos += 1
            inner = parse_or()
            closing = peek()
            if not closing or closing[0] != "RPAREN":
                raise ValueError("missing ')'")
            pos += 1
            return inner
        if tok[0] == "ATOM":
            pos += 1
            val = tok[1]
            if val == "DEBUG":
                return ("CONST", False)
            if val == "true":
                return ("CONST", True)
            if val == "false":
                return ("CONST", False)
            return ("VAR", val)
        raise ValueError(f"unexpected token {tok}")

    try:
        ast = parse_or()
        if pos != len(tokens):
            return ("CONST", True)
        return ast
    except ValueError:
        return ("CONST", True)


def _simplify_pp_ast(node: Tuple[Any, ...]) -> Tuple[Any, ...]:
    op = node[0]
    if op in ("CONST", "VAR"):
        return node
    if op == "NOT":
        sub = _simplify_pp_ast(node[1])
        if sub[0] == "CONST":
            return ("CONST", not sub[1])
        return ("NOT", sub)
    if op == "AND":
        l = _simplify_pp_ast(node[1])
        if l == ("CONST", False):
            return ("CONST", False)
        r = _simplify_pp_ast(node[2])
        if r == ("CONST", False):
            return ("CONST", False)
        if l == ("CONST", True):
            return r
        if r == ("CONST", True):
            return l
        return ("AND", l, r)
    if op == "OR":
        l = _simplify_pp_ast(node[1])
        if l == ("CONST", True):
            return ("CONST", True)
        r = _simplify_pp_ast(node[2])
        if r == ("CONST", True):
            return ("CONST", True)
        if l == ("CONST", False):
            return r
        if r == ("CONST", False):
            return l
        return ("OR", l, r)
    return ("CONST", True)


def _pp_is_reachable_in_release(node: Tuple[Any, ...]) -> bool:
    """Return True if the AST can evaluate to True when DEBUG=False."""
    s = _simplify_pp_ast(node)
    if s[0] == "CONST":
        return bool(s[1])

    vars_set: set[str] = set()

    def collect(n: Tuple[Any, ...]) -> None:
        if n[0] == "VAR":
            vars_set.add(n[1])
        elif n[0] == "NOT":
            collect(n[1])
        elif n[0] in ("AND", "OR"):
            collect(n[1])
            collect(n[2])

    collect(s)
    vars_list = sorted(vars_set)
    if len(vars_list) > 12:
        return True

    def eval_ast(n: Tuple[Any, ...], env: Dict[str, bool]) -> bool:
        if n[0] == "CONST":
            return bool(n[1])
        if n[0] == "VAR":
            return env[n[1]]
        if n[0] == "NOT":
            return not eval_ast(n[1], env)
        if n[0] == "AND":
            return eval_ast(n[1], env) and eval_ast(n[2], env)
        if n[0] == "OR":
            return eval_ast(n[1], env) or eval_ast(n[2], env)
        return True

    for mask in range(1 << len(vars_list)):
        env = {v: bool((mask >> idx) & 1) for idx, v in enumerate(vars_list)}
        if eval_ast(s, env):
            return True
    return False


def check_send_raw_hex_debug_only(sources_roots: Sequence[pathlib.Path]) -> List[str]:
    violations: List[str] = []
    if_re = re.compile(r"^\s*#if\b(.*)$")
    elseif_re = re.compile(r"^\s*#elseif\b(.*)$")
    else_re = re.compile(r"^\s*#else\b")
    endif_re = re.compile(r"^\s*#endif\b")
    send_raw_re = re.compile(r"\bsendRawHex\b")

    def _needs_continuation(expr: str) -> bool:
        s = expr.rstrip()
        if s.endswith(("\\", "&&", "||", "(", ",", "!")):
            return True
        depth = 0
        for ch in s:
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
        return depth > 0

    def _collect_pp_cond(lines: List[str], idx: int, initial: str) -> Tuple[str, int]:
        parts: List[str] = []
        cur = initial.strip()
        j = idx
        while True:
            has_bs = cur.endswith("\\")
            if has_bs:
                cur = cur[:-1].rstrip()
            parts.append(cur)
            combined = " ".join(p for p in parts if p)
            if not (has_bs or _needs_continuation(combined)):
                break
            if j + 1 >= len(lines):
                break
            nxt = lines[j + 1].strip()
            if nxt.startswith("#"):
                break
            j += 1
            cur = nxt
        return " ".join(p for p in parts if p), j

    for root in sources_roots:
        for path in iter_swift_files(root):
            raw = path.read_text(encoding="utf-8", errors="replace")
            directive_lines = strip_swift_comments(raw, strip_strings=True).splitlines()
            code_lines = strip_swift_comments(raw).splitlines()
            # Stack entries: (prior_negated_asts: List[AST], current_ast: AST)
            stack: List[Tuple[List[Tuple[Any, ...]], Tuple[Any, ...]]] = []
            i = 0
            n_lines = len(directive_lines)
            while i < n_lines:
                dline = directive_lines[i]
                cline = code_lines[i] if i < len(code_lines) else ""
                m_if = if_re.match(dline)
                if m_if:
                    cond_expr, last_idx = _collect_pp_cond(directive_lines, i, m_if.group(1))
                    stack.append(([], _parse_swift_pp_expr(cond_expr)))
                    i = last_idx + 1
                    continue
                m_elseif = elseif_re.match(dline)
                if m_elseif and stack:
                    cond_expr, last_idx = _collect_pp_cond(directive_lines, i, m_elseif.group(1))
                    priors, cur = stack[-1]
                    priors.append(("NOT", cur))
                    stack[-1] = (priors, _parse_swift_pp_expr(cond_expr))
                    i = last_idx + 1
                    continue
                if else_re.match(dline) and stack:
                    priors, cur = stack[-1]
                    priors.append(("NOT", cur))
                    stack[-1] = (priors, ("CONST", True))
                    i += 1
                    continue
                if endif_re.match(dline) and stack:
                    stack.pop()
                    i += 1
                    continue

                if send_raw_re.search(cline):
                    conj: Tuple[Any, ...] = ("CONST", True)
                    for priors, cur in stack:
                        for p in priors:
                            conj = ("AND", conj, p)
                        conj = ("AND", conj, cur)
                    if _pp_is_reachable_in_release(conj):
                        violations.append(f"{path}:{i + 1}: 'sendRawHex' reachable when DEBUG is not set (Release)")
                i += 1
    return violations


def check_xcodebuild_zero_warnings(build_output: str) -> List[str]:
    warnings: List[str] = []
    warn_re = re.compile(
        r"^(?:warning:|(?!note:|error:|remark:)[^:\n\"]+?(?::\d+(?::\d+)?)?:\s*warning:)\s+.+$",
        re.IGNORECASE,
    )
    for line in build_output.splitlines():
        s = line.strip()
        if warn_re.match(s):
            warnings.append(s)
    return warnings


# ---------------------------------------------------------------------------
# Feature Matrix & Fixture Verification
# ---------------------------------------------------------------------------

def load_feature_matrix(matrix_path: pathlib.Path = FIXTURES_DIR / "feature_matrix.json") -> Dict[str, Any]:
    return json.loads(matrix_path.read_text(encoding="utf-8"))


def validate_feature_matrix(matrix: Dict[str, Any]) -> List[str]:
    errors: List[str] = []
    areas = matrix.get("areas", {})
    features = matrix.get("features", {})
    tests = matrix.get("tests", [])

    expected_areas = {f"A{i}" for i in range(1, 10)}
    if set(areas.keys()) != expected_areas:
        errors.append(f"Expected areas A1..A9, got {sorted(areas.keys())}")

    expected_features = {f"F{i}" for i in range(1, 52)}
    if set(features.keys()) != expected_features:
        missing = sorted(expected_features - set(features.keys()))
        extra = sorted(set(features.keys()) - expected_features)
        errors.append(f"Feature keys mismatch: missing={missing}, extra={extra}")

    seen_ids: set[str] = set()
    tier_counts = {1: 0, 2: 0, 3: 0, 4: 0}
    tier1_per_area = {a: 0 for a in expected_areas}
    tier2_per_area = {a: 0 for a in expected_areas}
    test_by_id: Dict[str, Dict[str, Any]] = {}

    for t in tests:
        tid = t.get("id", "")
        tier = t.get("tier")
        area = t.get("area")
        t_feats = t.get("features", [])
        if not tid or tid in seen_ids:
            errors.append(f"Duplicate or empty test id: '{tid}'")
        seen_ids.add(tid)
        test_by_id[tid] = t
        if tier not in tier_counts:
            errors.append(f"Invalid tier {tier} on test {tid}")
        else:
            tier_counts[tier] += 1
        if area not in expected_areas:
            errors.append(f"Invalid area '{area}' on test {tid}")
        else:
            if tier == 1:
                tier1_per_area[area] += 1
            elif tier == 2:
                tier2_per_area[area] += 1
        if not t_feats:
            errors.append(f"Test {tid} has empty features list")
        for f in t_feats:
            if f not in expected_features:
                errors.append(f"Test {tid} references unknown feature '{f}'")

    if tier_counts[1] != 109:
        errors.append(f"Expected 109 Tier 1 tests, got {tier_counts[1]}")
    if tier_counts[2] != 111:
        errors.append(f"Expected 111 Tier 2 tests, got {tier_counts[2]}")
    if tier_counts[3] != 40:
        errors.append(f"Expected 40 Tier 3 tests, got {tier_counts[3]}")
    if tier_counts[4] != 18:
        errors.append(f"Expected 18 Tier 4 tests, got {tier_counts[4]}")

    for a in sorted(expected_areas):
        if tier1_per_area[a] < 5:
            errors.append(f"Area {a} has {tier1_per_area[a]} Tier 1 tests (need >= 5)")
        if tier2_per_area[a] < 5:
            errors.append(f"Area {a} has {tier2_per_area[a]} Tier 2 tests (need >= 5)")

    for i in range(39, 52):
        fid = f"F{i}"
        fmeta = features.get(fid, {})
        if len(fmeta.get("tier1", [])) < 5:
            errors.append(f"Phase 2 feature {fid} has {len(fmeta.get('tier1', []))} Tier 1 tests (need >= 5)")
        if len(fmeta.get("tier2", [])) < 5:
            errors.append(f"Phase 2 feature {fid} has {len(fmeta.get('tier2', []))} Tier 2 tests (need >= 5)")

    for fname, fmeta in features.items():
        if fmeta.get("area") not in expected_areas:
            errors.append(f"Feature {fname} has invalid area {fmeta.get('area')}")
        channels = fmeta.get("channels", [])
        if not channels or any(c not in ("A", "B", "C") for c in channels):
            errors.append(f"Feature {fname} has invalid channels {channels}")
        for tier_num in (1, 2, 3, 4):
            key = f"tier{tier_num}"
            tlist = fmeta.get(key, [])
            if tier_num in (1, 2, 4) and not tlist:
                errors.append(f"Feature {fname} missing coverage in {key}")
            for tid in tlist:
                if tid not in test_by_id:
                    errors.append(f"Feature {fname}.{key} references unknown test '{tid}'")
                else:
                    if test_by_id[tid]["tier"] != tier_num:
                        errors.append(f"Feature {fname}.{key} references test '{tid}' of wrong tier {test_by_id[tid]['tier']}")
                    if fname not in test_by_id[tid]["features"]:
                        errors.append(f"Bidirectional mismatch: {fname}.{key} lists '{tid}' but test omits '{fname}'")

        # Reverse bidirectional check
        for tid, t in test_by_id.items():
            if fname in t.get("features", []):
                key = f"tier{t['tier']}"
                if tid not in fmeta.get(key, []):
                    errors.append(f"Bidirectional mismatch: test '{tid}' lists '{fname}' but {fname}.{key} omits '{tid}'")

    return errors


# ---------------------------------------------------------------------------
# Channel A: Infra & Compliance Checks (F1-F5, F34-F38)
# ---------------------------------------------------------------------------

def run_cmd(cmd: Sequence[str], cwd: pathlib.Path) -> Tuple[int, str]:
    proc = subprocess.run(
        list(cmd),
        cwd=str(cwd),
        capture_output=True,
        text=True,
    )
    combined = (proc.stdout or "") + ("\n" + proc.stderr if proc.stderr else "")
    return proc.returncode, combined.strip()


def check_f1_swiftpm_topology(repo_root: pathlib.Path) -> CheckResult:
    t0 = time.monotonic()
    pkg_dir = repo_root / "Packages" / "ERideKit"
    pkg_swift = pkg_dir / "Package.swift"
    violations: List[str] = []

    if not pkg_swift.is_file():
        return CheckResult("F1_SwiftPM_Topology", ["F1", "F43"], "A", False, f"Missing {pkg_swift}", time.monotonic() - t0, [f"Missing {pkg_swift}"])

    if "TEST_HOST" in pkg_swift.read_text(encoding="utf-8", errors="replace"):
        violations.append("Packages/ERideKit/Package.swift must not define TEST_HOST")

    modulemap = pkg_dir / "Sources" / "CKCP" / "include" / "module.modulemap"
    if not modulemap.is_file():
        violations.append(f"Missing {modulemap}")

    with tempfile.TemporaryDirectory() as scratch_dir:
        rc, out = run_cmd(
            [
                "swift",
                "package",
                "--package-path",
                str(pkg_dir),
                "--scratch-path",
                scratch_dir,
                "dump-package",
            ],
            repo_root,
        )
    if rc != 0:
        violations.append(f"swift package dump-package failed (exit {rc}): {out[:400]}")
        return CheckResult("F1_SwiftPM_Topology", ["F1", "F43"], "A", False, "dump-package failed", time.monotonic() - t0, violations)

    try:
        dump = json.loads(out)
    except json.JSONDecodeError as exc:
        violations.append(f"dump-package returned invalid JSON: {exc}")
        return CheckResult("F1_SwiftPM_Topology", ["F1", "F43"], "A", False, "invalid dump-package JSON", time.monotonic() - t0, violations)

    platforms = {p.get("platformName"): p.get("version") for p in dump.get("platforms", [])}
    if platforms.get("ios") != "16.0":
        violations.append(f"Expected iOS 16.0 platform, got {platforms.get('ios')}")
    if platforms.get("macos") != "13.0":
        violations.append(f"Expected macOS 13.0 platform, got {platforms.get('macos')}")

    products = [p.get("name") for p in dump.get("products", [])]
    if sorted(products) != sorted(EXPECTED_LIBS):
        violations.append(f"Expected products {EXPECTED_LIBS}, got {products}")

    targets_by_name = {t.get("name"): t for t in dump.get("targets", [])}
    test_targets = sorted(name for name, t in targets_by_name.items() if t.get("type") == "test")
    if test_targets != sorted(EXPECTED_TEST_TARGETS):
        violations.append(f"Expected {len(EXPECTED_TEST_TARGETS)} test targets {EXPECTED_TEST_TARGETS}, got {test_targets}")

    def dep_names(target_name: str) -> List[str]:
        t = targets_by_name.get(target_name, {})
        names: List[str] = []
        for dep in t.get("dependencies", []):
            if "byName" in dep and dep["byName"]:
                names.append(dep["byName"][0])
            elif "target" in dep and dep["target"]:
                names.append(dep["target"][0])
        return sorted(names)

    expected_target_deps: Dict[str, List[str]] = {
        "CKCP": [],
        "ERideDomain": [],
        "ERideRadio": ["ERideDomain"],
        "ERideCore": ["ERideDomain"],
        "ERideRendering": ["ERideDomain"],
        "ERideNavigation": ["ERideDomain"],
        "ERidePreviewServer": ["ERideDomain"],
        "PluginBatteryANTBMS": ["ERideDomain"],
        "PluginBatteryDalyBMS": ["ERideDomain"],
        "PluginBatteryJKBMS": ["ERideDomain"],
        "PluginControllerFarDriver": ["ERideDomain"],
        "PluginControllerLingbo": ["ERideDomain"],
        "PluginVehicleNinebot": ["ERideDomain"],
        "PluginVehicleM365": ["ERideDomain"],
        "PluginVehicleOpenCAN": ["ERideDomain"],
        "PluginDisplayNinebot": ["CKCP", "ERideDomain"],
        "PluginDisplayZeeho": ["ERideDomain"],
        "PluginDisplayOpenCast": ["ERideDomain"],
    }
    for target_name, expected_deps in expected_target_deps.items():
        if target_name not in targets_by_name:
            violations.append(f"Missing {target_name} target")
        else:
            actual_deps = dep_names(target_name)
            if actual_deps != expected_deps:
                violations.append(f"{target_name} must depend ONLY on {expected_deps}, got {actual_deps}")

    passed = len(violations) == 0
    return CheckResult("F1_SwiftPM_Topology", ["F1", "F43"], "A", passed, f"SwiftPM {len(EXPECTED_LIBS)} libs / {len(EXPECTED_TEST_TARGETS)} test targets / dependency rules verified" if passed else "; ".join(violations), time.monotonic() - t0, violations)


def _strip_xcconfig_comment(line: str) -> str:
    """Strip // line comments outside double-quoted strings in an .xcconfig line."""
    in_quote = False
    i = 0
    n = len(line)
    while i < n:
        ch = line[i]
        if ch == '"' and (i == 0 or line[i - 1] != "\\"):
            in_quote = not in_quote
        elif not in_quote and ch == "/" and i + 1 < n and line[i + 1] == "/":
            return line[:i]
        i += 1
    return line


def _expand_xcconfig_inherited(val: str, prior: str) -> str:
    if "$(inherited)" in val or "${inherited}" in val:
        return re.sub(r"\$\(inherited\)|\$\{inherited\}", prior, val).strip()
    return val


def _parse_xcconfig_file(
    xcconfig_path: pathlib.Path,
    visited: Optional[set[pathlib.Path]] = None,
    _inherited: Optional[Dict[str, str]] = None,
) -> Dict[str, str]:
    """Parse an .xcconfig file, following non-Local includes with cycle protection."""
    if visited is None:
        visited = set()
    resolved = xcconfig_path.resolve()
    if resolved in visited or not resolved.is_file():
        return {}
    visited.add(resolved)

    settings: Dict[str, str] = dict(_inherited) if _inherited else {}
    raw_lines = resolved.read_text(encoding="utf-8", errors="replace").splitlines()
    for raw_line in raw_lines:
        cleaned = _strip_xcconfig_comment(raw_line).strip()
        if not cleaned:
            continue

        inc_match = re.match(r'^#include\??\s+"([^"]+)"\s*;?$', cleaned)
        if inc_match:
            inc_target = inc_match.group(1).strip()
            # Skip gitignored developer-local overrides so baseline verification is deterministic.
            if pathlib.PurePosixPath(inc_target.replace("\\", "/")).name == "Local.xcconfig":
                continue
            inc_path = xcconfig_path.parent / inc_target
            if inc_path.is_file():
                inc_settings = _parse_xcconfig_file(inc_path, visited, _inherited=settings)
                settings.update(inc_settings)
            continue

        kv_match = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*;?\s*$", cleaned)
        if kv_match:
            key, val = kv_match.group(1), kv_match.group(2).strip()
            if len(val) >= 2 and val.startswith('"') and val.endswith('"'):
                val = val[1:-1]
            settings[key] = _expand_xcconfig_inherited(val, settings.get(key, ""))

    return settings


def _resolve_pbx_file_ref_path(
    objs: Dict[str, Any],
    file_ref_id: str,
    repo_root: pathlib.Path,
) -> Optional[pathlib.Path]:
    """Resolve a PBXFileReference ID to a filesystem path honoring nested PBXGroup paths."""
    file_ref = objs.get(file_ref_id)
    if not isinstance(file_ref, dict) or file_ref.get("isa") != "PBXFileReference":
        return None
    ref_path = file_ref.get("path")
    if not ref_path or not isinstance(ref_path, str):
        return None

    source_tree = file_ref.get("sourceTree", "<group>")
    if source_tree == "<absolute>" or os.path.isabs(ref_path):
        return pathlib.Path(ref_path)
    if source_tree == "SOURCE_ROOT":
        return repo_root / ref_path
    if source_tree != "<group>":
        return repo_root / ref_path

    parent_of: Dict[str, str] = {}
    for obj_id, obj in objs.items():
        if not isinstance(obj, dict) or obj.get("isa") not in ("PBXGroup", "PBXVariantGroup"):
            continue
        for child_id in obj.get("children", []):
            if isinstance(child_id, str):
                parent_of[child_id] = obj_id

    group_paths: List[str] = []
    seen_groups: set[str] = set()
    cur = parent_of.get(file_ref_id)
    while cur is not None and cur not in seen_groups:
        seen_groups.add(cur)
        grp = objs.get(cur)
        if not isinstance(grp, dict):
            break
        grp_tree = grp.get("sourceTree", "<group>")
        grp_path = grp.get("path")
        if isinstance(grp_path, str) and grp_path:
            group_paths.append(grp_path)
        if grp_tree == "SOURCE_ROOT":
            break
        if grp_tree == "<absolute>":
            if group_paths:
                return pathlib.Path(*reversed(group_paths)) / ref_path
            return pathlib.Path(ref_path)
        cur = parent_of.get(cur)

    return repo_root.joinpath(*reversed(group_paths), ref_path)


def check_f2_xcode_project(repo_root: pathlib.Path) -> CheckResult:
    t0 = time.monotonic()
    violations: List[str] = []
    gen_script = repo_root / "Tools" / "generate_project.py"
    if not gen_script.is_file():
        return CheckResult("F2_Xcode_Project_Generator", ["F2", "F43"], "A", False, f"Missing {gen_script}", time.monotonic() - t0, [f"Missing {gen_script}"])

    rc, out = run_cmd([sys.executable, str(gen_script), "--check"], repo_root)
    if rc != 0:
        violations.append(f"generate_project.py --check failed (exit {rc}): {out}")

    xcodeproj = repo_root / "ERideKitDashBoard.xcodeproj"
    pbxproj = xcodeproj / "project.pbxproj"
    if not pbxproj.is_file():
        violations.append(f"Missing {pbxproj}")
    else:
        rc_p, xml_out = run_cmd(["plutil", "-convert", "xml1", "-o", "-", str(pbxproj)], repo_root)
        raw_pbx = pbxproj.read_text(encoding="utf-8", errors="replace")
        if rc_p == 0:
            plist_data = plistlib.loads(xml_out.encode("utf-8"))
            objs = plist_data.get("objects", {})
            bundle_ids: List[str] = []
            teams: List[str] = []
            bridging_headers: List[str] = []
            local_pkgs: List[str] = []
            effective_by_cfg_id: Dict[str, Dict[str, Any]] = {}

            for obj_id, obj in objs.items():
                if not isinstance(obj, dict):
                    continue
                if obj.get("isa") == "XCBuildConfiguration":
                    effective_bs: Dict[str, Any] = {}
                    xc_team = ""
                    base_ref = obj.get("baseConfigurationReference")
                    if base_ref:
                        xcconfig_path = _resolve_pbx_file_ref_path(objs, str(base_ref), repo_root)
                        if xcconfig_path is None or not xcconfig_path.is_file():
                            violations.append(
                                f"Missing baseConfigurationReference target for XCBuildConfiguration {obj_id} ({obj.get('name', '?')}): {xcconfig_path or base_ref}"
                            )
                        else:
                            xcconfig_settings = _parse_xcconfig_file(xcconfig_path)
                            effective_bs.update(xcconfig_settings)
                            xc_team = str(xcconfig_settings.get("DEVELOPMENT_TEAM", "")).strip()
                            if xc_team:
                                teams.append(xc_team)

                    inline_bs = obj.get("buildSettings", {})
                    if isinstance(inline_bs, dict):
                        for k, v in inline_bs.items():
                            prior = effective_bs.get(k, "")
                            if isinstance(v, str):
                                prior_str = " ".join(str(x) for x in prior) if isinstance(prior, list) else str(prior)
                                effective_bs[k] = _expand_xcconfig_inherited(v, prior_str)
                            elif isinstance(v, list):
                                expanded_list: List[Any] = []
                                for item in v:
                                    if isinstance(item, str) and item in ("$(inherited)", "${inherited}"):
                                        if isinstance(prior, list):
                                            expanded_list.extend(prior)
                                        elif str(prior).strip():
                                            expanded_list.append(str(prior).strip())
                                    elif isinstance(item, str) and ("$(inherited)" in item or "${inherited}" in item):
                                        prior_str = " ".join(str(x) for x in prior) if isinstance(prior, list) else str(prior)
                                        expanded_list.append(_expand_xcconfig_inherited(item, prior_str))
                                    else:
                                        expanded_list.append(item)
                                effective_bs[k] = expanded_list
                            else:
                                effective_bs[k] = v

                    effective_by_cfg_id[str(obj_id)] = effective_bs
                    bid = str(effective_bs.get("PRODUCT_BUNDLE_IDENTIFIER", "")).strip()
                    if bid:
                        bundle_ids.append(bid)
                    eff_team = str(effective_bs.get("DEVELOPMENT_TEAM", "")).strip()
                    if eff_team and eff_team != xc_team:
                        teams.append(eff_team)
                    bh = str(effective_bs.get("SWIFT_OBJC_BRIDGING_HEADER", "")).strip()
                    if bh:
                        bridging_headers.append(bh)
                if obj.get("isa") == "XCLocalSwiftPackageReference":
                    local_pkgs.append(obj.get("relativePath", ""))

            native_targets = [
                obj
                for obj in objs.values()
                if isinstance(obj, dict)
                and obj.get("isa") == "PBXNativeTarget"
                and obj.get("name") == "ERideKitDashBoard"
            ]
            if not native_targets:
                violations.append("Missing PBXNativeTarget 'ERideKitDashBoard'")
            else:
                for target in native_targets:
                    cfg_list_id = target.get("buildConfigurationList")
                    cfg_list = objs.get(cfg_list_id, {}) if cfg_list_id else {}
                    cfg_ids = cfg_list.get("buildConfigurations", []) if isinstance(cfg_list, dict) else []
                    seen_cfg_names: set[str] = set()
                    for cid in cfg_ids:
                        cfg_obj = objs.get(cid, {})
                        cfg_name = str(cfg_obj.get("name", cid)) if isinstance(cfg_obj, dict) else str(cid)
                        seen_cfg_names.add(cfg_name)
                        eff = effective_by_cfg_id.get(str(cid), {})
                        cfg_bid = str(eff.get("PRODUCT_BUNDLE_IDENTIFIER", "")).strip()
                        if cfg_bid != "com.eridekit.dashboard":
                            violations.append(
                                f"ERideKitDashBoard target configuration '{cfg_name}' PRODUCT_BUNDLE_IDENTIFIER expected 'com.eridekit.dashboard', got {cfg_bid!r}"
                            )
                    for req_cfg in ("Debug", "Release"):
                        if req_cfg not in seen_cfg_names:
                            violations.append(f"ERideKitDashBoard target missing '{req_cfg}' build configuration")

            if "com.eridekit.dashboard" not in bundle_ids:
                violations.append(f"PRODUCT_BUNDLE_IDENTIFIER 'com.eridekit.dashboard' not found in {bundle_ids}")
            if teams:
                violations.append(f"Hardcoded DEVELOPMENT_TEAM found: {teams}")
            if bridging_headers:
                violations.append(f"SWIFT_OBJC_BRIDGING_HEADER must be absent, found {bridging_headers}")
            if not any("Packages/ERideKit" in str(p) for p in local_pkgs):
                violations.append(f"Local SwiftPM ref to Packages/ERideKit missing (found {local_pkgs})")
        else:
            base_xcconfig = repo_root / "Config" / "Base.xcconfig"
            has_bundle_id = "com.eridekit.dashboard" in raw_pbx
            if "Base.xcconfig" in raw_pbx and base_xcconfig.is_file():
                xc_settings = _parse_xcconfig_file(base_xcconfig)
                if not has_bundle_id:
                    has_bundle_id = xc_settings.get("PRODUCT_BUNDLE_IDENTIFIER", "").strip() == "com.eridekit.dashboard"
                if xc_settings.get("DEVELOPMENT_TEAM", "").strip():
                    violations.append("Hardcoded DEVELOPMENT_TEAM found in Config/Base.xcconfig")
            if not has_bundle_id:
                violations.append("com.eridekit.dashboard missing in project.pbxproj and referenced Config/Base.xcconfig")
            if "SWIFT_OBJC_BRIDGING_HEADER" in raw_pbx:
                violations.append("SWIFT_OBJC_BRIDGING_HEADER found in project.pbxproj")

        scheme_candidates = list(xcodeproj.glob("xcshareddata/xcschemes/ERideKitDashBoard.xcscheme"))
        if not scheme_candidates:
            violations.append("Missing shared scheme ERideKitDashBoard.xcscheme")

    passed = len(violations) == 0
    return CheckResult("F2_Xcode_Project_Generator", ["F2", "F43"], "A", passed, "generate_project.py --check & pbxproj/xcconfig metadata verified" if passed else "; ".join(violations), time.monotonic() - t0, violations)


def check_f3_static_arch_guard(repo_root: pathlib.Path, e2e_root: pathlib.Path) -> CheckResult:
    t0 = time.monotonic()
    violations: List[str] = []
    guard_script = repo_root / "Tools" / "arch_guard.py"
    if not guard_script.is_file():
        violations.append(f"Missing {guard_script}")
    else:
        rc, out = run_cmd([sys.executable, str(guard_script)], repo_root)
        if rc != 0:
            violations.append(f"Tools/arch_guard.py failed (exit {rc}): {out}")

    pkg_root = repo_root / "Packages" / "ERideKit"
    sources_roots = [pkg_root / "Sources", repo_root / "App"]

    violations.extend(check_kernel_no_vendor_names(pkg_root))
    violations.extend(check_core_domain_no_ui_ble(repo_root))
    violations.extend(check_no_crash_ban_in_sources(sources_roots))
    violations.extend(check_no_data_subscript_in_plugins(pkg_root))
    violations.extend(check_no_queue_sync_in_sources(sources_roots))
    violations.extend(check_send_raw_hex_debug_only(sources_roots))
    violations.extend(check_e2e_zero_testable_import(e2e_root))

    passed = len(violations) == 0
    return CheckResult("F3_Static_Arch_Guard", ["F3", "F39", "F43"], "A", passed, "arch_guard.py + all 7 independent static rules passed" if passed else f"{len(violations)} violation(s)", time.monotonic() - t0, violations)


def check_f4_clean_room_compliance(repo_root: pathlib.Path) -> CheckResult:
    t0 = time.monotonic()
    violations: List[str] = []

    lic = repo_root / "LICENSE"
    if not lic.is_file():
        violations.append("Missing LICENSE")
    else:
        lic_txt = lic.read_text(encoding="utf-8", errors="replace")
        if "GNU GENERAL PUBLIC LICENSE" not in lic_txt or "Version 3" not in lic_txt:
            violations.append("LICENSE does not appear to be GNU GPL v3")

    kcp_lic = repo_root / "Packages" / "ERideKit" / "Sources" / "CKCP" / "KCP-LICENSE.txt"
    if not kcp_lic.is_file():
        violations.append(f"Missing {kcp_lic}")
    else:
        kcp_txt = kcp_lic.read_text(encoding="utf-8", errors="replace")
        if "MIT" not in kcp_txt and "Permission is hereby granted, free of charge" not in kcp_txt:
            violations.append("KCP-LICENSE.txt does not contain MIT license text")

    display_dir = repo_root / "Packages" / "ERideKit" / "Sources" / "PluginDisplayNinebot"
    for fname in STREAMING_FILES:
        fpath = display_dir / fname
        if not fpath.is_file():
            violations.append(f"Missing streaming file {fpath}")
            continue
        head = "\n".join(fpath.read_text(encoding="utf-8", errors="replace").splitlines()[:20])
        if "GPL-3.0-or-later" not in head:
            violations.append(f"{fname}: missing GPL-3.0-or-later header")
        if "xmz28/CarWithin" not in head and "xmz28/ninebot_pro" not in head:
            violations.append(f"{fname}: missing upstream xmz28/CarWithin or xmz28/ninebot_pro attribution")
        if "MIT-compatible" in head:
            violations.append(f"{fname}: forbidden 'MIT-compatible' claim present")

    gitignore = repo_root / ".gitignore"
    if not gitignore.is_file():
        violations.append("Missing .gitignore")
    else:
        gi_lines = {line.strip() for line in gitignore.read_text(encoding="utf-8", errors="replace").splitlines()}
        required_ignores = ["ref/", "reverse/", "build/", "Config/Local.xcconfig", ".DS_Store", "*.ipa", "*.apk", "xcuserdata/"]
        for entry in required_ignores:
            if entry not in gi_lines:
                violations.append(f".gitignore missing '{entry}'")

    if not (repo_root / "Config" / "Local.xcconfig.example").is_file():
        violations.append("Missing Config/Local.xcconfig.example")

    readme = repo_root / "README.md"
    if not readme.is_file():
        violations.append("Missing README.md")
    else:
        rm = readme.read_text(encoding="utf-8", errors="replace")
        if "ERideKitDashBoard" not in rm and "ERideDash" not in rm:
            violations.append("README.md does not document ERideKitDashBoard / ERideDash")
        if "0x5C" not in rm and "0x5c" not in rm:
            violations.append("README.md does not document 0x5C pairing isolation")

    # Strict isolation: check ONLY directory existence on disk (never list or read!)
    for untouched in ("ref", "reverse", "build"):
        if not os.path.isdir(repo_root / untouched):
            violations.append(f"Expected untouched directory '{untouched}/' missing on disk")

    passed = len(violations) == 0
    return CheckResult("F4_Clean_Room_License_Hygiene", ["F4"], "A", passed, "GPL-3.0/MIT headers, .gitignore, README, Local.xcconfig.example & untouched dirs verified" if passed else "; ".join(violations), time.monotonic() - t0, violations)


def check_f5_legacy_cleanup(repo_root: pathlib.Path) -> CheckResult:
    t0 = time.monotonic()
    violations = [f"Legacy path still exists: {rel}" for rel in LEGACY_REMOVED_PATHS if (repo_root / rel).exists()]
    passed = len(violations) == 0
    return CheckResult("F5_Legacy_Cleanup", ["F5"], "A", passed, "All legacy LingboDashBoard paths removed" if passed else "; ".join(violations), time.monotonic() - t0, violations)


def check_f34_to_f38_app_shell(repo_root: pathlib.Path) -> CheckResult:
    t0 = time.monotonic()
    violations: List[str] = []
    app_dir = repo_root / "App"

    # F34: Info.plist, entitlements, App entry
    info_plist = app_dir / "Info.plist"
    if not info_plist.is_file():
        violations.append("Missing App/Info.plist")
    else:
        try:
            plist = plistlib.loads(info_plist.read_bytes())
            if plist.get("CFBundleDisplayName") != "ERideDash":
                violations.append(f"CFBundleDisplayName expected 'ERideDash', got {plist.get('CFBundleDisplayName')!r}")
            bg_modes = set(plist.get("UIBackgroundModes", []))
            for mode in ("audio", "location", "bluetooth-central"):
                if mode not in bg_modes:
                    violations.append(f"Info.plist UIBackgroundModes missing '{mode}'")
            ats = plist.get("NSAppTransportSecurity", {})
            if ats.get("NSAllowsLocalNetworking") is not True:
                violations.append("Info.plist NSAppTransportSecurity.NSAllowsLocalNetworking != True")
            brand_re = re.compile(r"(凌博|九号|lingbo|ninebot)", re.IGNORECASE)
            required_privacy_keys = (
                "NSBluetoothAlwaysUsageDescription",
                "NSLocalNetworkUsageDescription",
                "NSLocationWhenInUseUsageDescription",
            )
            for key in required_privacy_keys:
                val = plist.get(key)
                if not isinstance(val, str) or not val.strip():
                    violations.append(f"Info.plist missing or empty privacy string {key}")
                elif brand_re.search(val):
                    violations.append(f"Info.plist privacy string {key} is not brand-neutral")
            for key in ("NSLocationAlwaysAndWhenInUseUsageDescription", "NSMotionUsageDescription"):
                if key in plist:
                    val = plist.get(key)
                    if not isinstance(val, str) or not val.strip():
                        violations.append(f"Info.plist privacy string {key} is empty")
                    elif brand_re.search(val):
                        violations.append(f"Info.plist privacy string {key} is not brand-neutral")
        except Exception as exc:
            violations.append(f"Failed to parse App/Info.plist: {exc}")

    ent_path = app_dir / "ERideKitDashBoard.entitlements"
    if not ent_path.is_file():
        violations.append("Missing App/ERideKitDashBoard.entitlements")
    else:
        try:
            ent = plistlib.loads(ent_path.read_bytes())
            if not isinstance(ent, dict) or len(ent) != 0:
                violations.append(f"ERideKitDashBoard.entitlements must be empty dict, got {ent}")
        except Exception as exc:
            violations.append(f"Failed to parse entitlements: {exc}")

    if not (app_dir / "ERideKitDashBoardApp.swift").is_file():
        violations.append("Missing App/ERideKitDashBoardApp.swift")

    # F35: Composition Root
    for rel in ("Composition/AppContainer.swift", "Composition/PluginRegistry.swift"):
        if not (app_dir / rel).is_file():
            violations.append(f"Missing App/{rel}")

    # F36: Platform Adapters
    for rel in ("Platform/BackgroundKeepAlive.swift", "Platform/LocationMotionProvider.swift", "Platform/RideNotificationService.swift"):
        if not (app_dir / rel).is_file():
            violations.append(f"Missing App/{rel}")

    # F37: 6 ViewModels
    vm_dir = app_dir / "ViewModels"
    expected_vms = [
        "SessionViewModel.swift",
        "TelemetryViewModel.swift",
        "GarageViewModel.swift",
        "CalibrationViewModel.swift",
        "NavigationViewModel.swift",
        "HistoryViewModel.swift",
    ]
    for vm in expected_vms:
        if not (vm_dir / vm).is_file():
            violations.append(f"Missing App/ViewModels/{vm}")

    # F38: 5-Tab SwiftUI UI + Garage + PluginSheets + #if DEBUG gating
    root_tab = app_dir / "UI" / "RootTabView.swift"
    if not root_tab.is_file():
        violations.append("Missing App/UI/RootTabView.swift")
    else:
        rt_txt = root_tab.read_text(encoding="utf-8", errors="replace")
        for tab in ("仪表", "车库", "行程", "导航", "设置"):
            if tab not in rt_txt:
                violations.append(f"RootTabView.swift missing tab '{tab}'")

    for rel in (
        "UI/MainDashboardView.swift",
        "UI/FullscreenDashboardView.swift",
        "UI/ThemeGallerySheet.swift",
        "UI/BLEScannerSheetView.swift",
        "UI/CalibrationSheetView.swift",
        "UI/NavigationSheetView.swift",
        "UI/RideHistorySheetView.swift",
        "UI/RideDetailView.swift",
        "UI/SettingsSheetView.swift",
        "UI/Garage/GarageView.swift",
        "UI/Garage/VehicleBuilderSheetView.swift",
        "UI/Garage/DataSourceWaterfallView.swift",
        "UI/Garage/AdvancedRoutingSheetView.swift",
        "UI/Garage/BatterySlotSheetView.swift",
        "UI/PluginSheets/NinebotVehicleSheetView.swift",
        "UI/PluginSheets/LingboControllerSheetView.swift",
        "UI/PluginSheets/NinebotDisplaySheetView.swift",
    ):
        if not (app_dir / rel).is_file():
            violations.append(f"Missing App/{rel}")

    nb_sheet = app_dir / "UI" / "PluginSheets" / "NinebotVehicleSheetView.swift"
    if nb_sheet.is_file():
        nb_txt = nb_sheet.read_text(encoding="utf-8", errors="replace")
        if "#if DEBUG" not in nb_txt:
            violations.append("NinebotVehicleSheetView.swift missing #if DEBUG gating for debug probe UI")

    plugin_registry = app_dir / "Composition" / "PluginRegistry.swift"
    if plugin_registry.is_file():
        reg_txt = strip_swift_comments(plugin_registry.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        slot1_descriptors = [
            "NinebotTelemetrySession.settingsDescriptor",
            "M365VehicleHeadPlugin.settingsDescriptor",
            "OpenCANVehicleHeadPlugin.settingsDescriptor",
        ]
        all_desc_match = re.search(
            r"static\s+let\s+allDescriptors\s*:\s*\[PluginSettingsDescriptor\]\s*=\s*\[(?P<body>.*?)\]",
            reg_txt,
            re.DOTALL,
        )
        if not all_desc_match:
            violations.append("PluginRegistry.swift missing allDescriptors array")
        else:
            body = all_desc_match.group("body")
            positions = [body.find(sym) for sym in slot1_descriptors]
            if any(pos < 0 for pos in positions):
                violations.append("PluginRegistry.swift allDescriptors missing required Slot 1 descriptor(s)")
            elif not (positions[0] < positions[1] < positions[2]):
                violations.append("PluginRegistry.swift allDescriptors must order Slot 1 Ninebot -> M365 -> OpenCAN last")

        rank_match = re.search(
            r"static\s+func\s+descriptors\(for\s+slot:\s*PluginSlotKind\).*?switch\s+pluginID\s*\{(?P<body>.*?)\}",
            reg_txt,
            re.DOTALL,
        )
        if not rank_match:
            violations.append("PluginRegistry.swift missing descriptors(for:) Slot 1 rank switch")
        else:
            rank_body = rank_match.group("body")

            def _extract_rank(pattern: str) -> Optional[int]:
                m = re.search(pattern, rank_body)
                return int(m.group(1)) if m else None

            r_nb = _extract_rank(r"case\s+NinebotTelemetrySession\.pluginID\s*:\s*return\s+(\d+)")
            r_m365 = _extract_rank(r"case\s+M365VehicleHeadPlugin\.pluginID\s*:\s*return\s+(\d+)")
            r_can = _extract_rank(r"case\s+(?:OpenCANVehicleHeadPlugin\.pluginID|\"vehicle\.open_can\")\s*:\s*return\s+(\d+)")
            r_def = _extract_rank(r"default\s*:\s*return\s+(\d+)")
            if None in (r_nb, r_m365, r_can, r_def):
                violations.append("PluginRegistry.swift descriptors(for:) Slot 1 rank switch incomplete")
            elif not (r_nb < r_m365 < r_can and r_def < r_can):
                violations.append(
                    f"PluginRegistry.swift Slot 1 rank must keep OpenCAN strictly last (nb={r_nb}, m365={r_m365}, default={r_def}, opencan={r_can})"
                )

    builder_view = app_dir / "UI" / "Garage" / "VehicleBuilderSheetView.swift"
    if builder_view.is_file():
        builder_txt = strip_swift_comments(builder_view.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        if "PluginRegistry.descriptors(for: .vehicleHead)" not in builder_txt:
            violations.append("VehicleBuilderSheetView.swift must bind Slot 1 picker to PluginRegistry.descriptors(for: .vehicleHead)")

    passed = len(violations) == 0
    return CheckResult("F34_F38_App_Shell_Structure", ["F34", "F35", "F36", "F37", "F38"], "A", passed, "App Info.plist, entitlements, Composition, Platform, 6 ViewModels & 5-tab UI verified" if passed else "; ".join(violations), time.monotonic() - t0, violations)


def _copy_if_exists(src: pathlib.Path, dst: pathlib.Path, ignore_names: Sequence[str] = ()) -> None:
    if not src.exists():
        return
    if src.is_file():
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
        return
    ignore_fn = shutil.ignore_patterns(*ignore_names) if ignore_names else None
    shutil.copytree(src, dst, dirs_exist_ok=True, ignore=ignore_fn)


def check_t2_a1_tool_negative_gates(repo_root: pathlib.Path) -> CheckResult:
    """E2E_T2_A1_01..03, 05 & E2E_T2_F43_01..05: isolated negative tests for Tools/arch_guard.py and Tools/generate_project.py --check."""
    t0 = time.monotonic()
    arch_guard = repo_root / "Tools" / "arch_guard.py"
    gen_project = repo_root / "Tools" / "generate_project.py"
    violations: List[str] = []

    if not arch_guard.is_file():
        violations.append(f"Missing {arch_guard}")
    if not gen_project.is_file():
        violations.append(f"Missing {gen_project}")
    if violations:
        return CheckResult(
            "E2E_T2_A1_Tool_Negative_Gates",
            ["F1", "F2", "F3", "F32", "F43"],
            "A",
            False,
            "; ".join(violations),
            time.monotonic() - t0,
            violations,
        )

    phase2_plugins = (
        "PluginVehicleM365",
        "PluginVehicleOpenCAN",
        "PluginDisplayZeeho",
        "PluginDisplayOpenCast",
        "PluginControllerFarDriver",
        "PluginBatteryJKBMS",
        "PluginBatteryANTBMS",
        "PluginBatteryDalyBMS",
    )

    with tempfile.TemporaryDirectory() as tmp:
        tmp_root = pathlib.Path(tmp)
        tmp_tools = tmp_root / "Tools"
        tmp_tools.mkdir(parents=True, exist_ok=True)
        tmp_arch = tmp_tools / "arch_guard.py"
        tmp_gen = tmp_tools / "generate_project.py"
        shutil.copy2(arch_guard, tmp_arch)
        shutil.copy2(gen_project, tmp_gen)

        _copy_if_exists(repo_root / "Packages" / "ERideKit" / "Package.swift", tmp_root / "Packages" / "ERideKit" / "Package.swift")
        _copy_if_exists(repo_root / "Packages" / "ERideKit" / "Sources", tmp_root / "Packages" / "ERideKit" / "Sources")
        _copy_if_exists(repo_root / "Packages" / "ERideKit" / "Tests", tmp_root / "Packages" / "ERideKit" / "Tests")
        _copy_if_exists(repo_root / "App", tmp_root / "App")
        _copy_if_exists(repo_root / "Config", tmp_root / "Config", ignore_names=("Local.xcconfig",))
        _copy_if_exists(repo_root / "ERideKitDashBoard.xcodeproj", tmp_root / "ERideKitDashBoard.xcodeproj", ignore_names=("xcuserdata",))
        _copy_if_exists(repo_root / "Tests" / "ERideKitE2ETests" / "Package.swift", tmp_root / "Tests" / "ERideKitE2ETests" / "Package.swift")
        _copy_if_exists(repo_root / "Tests" / "ERideKitE2ETests" / "Sources", tmp_root / "Tests" / "ERideKitE2ETests" / "Sources")
        _copy_if_exists(repo_root / "Tests" / "ERideKitE2ETests" / "Tests", tmp_root / "Tests" / "ERideKitE2ETests" / "Tests")

        rc_base, out_base = run_cmd([sys.executable, str(tmp_arch)], tmp_root)
        if rc_base != 0:
            violations.append(f"Baseline Tools/arch_guard.py failed in isolated temp repo (exit {rc_base}): {out_base[:400]}")
        else:
            # E2E_T2_A1_01: kernel vendor name
            eride_core_dir = tmp_root / "Packages" / "ERideKit" / "Sources" / "ERideCore"
            eride_core_dir.mkdir(parents=True, exist_ok=True)
            vendor_probe = eride_core_dir / "_E2ENegVendorProbe.swift"
            vendor_probe.write_text('public let _e2eNegVendor = "Ninebot"\n', encoding="utf-8")
            try:
                rc_v, _ = run_cmd([sys.executable, str(tmp_arch)], tmp_root)
                if rc_v == 0:
                    violations.append("E2E_T2_A1_01: Tools/arch_guard.py failed to catch vendor name in kernel (ERideCore)")
            finally:
                vendor_probe.unlink(missing_ok=True)

            # E2E_T2_F43_01: Phase 2 vendor names in kernel (ERideCore)
            for idx_tok, token in enumerate(("Zeeho", "FarDriver", "Yadea", "Niu")):
                p2_vendor_probe = eride_core_dir / f"_E2ENegPhase2Vendor_{idx_tok}.swift"
                p2_vendor_probe.write_text(f'public let _e2eNegP2Vendor = "{token}"\n', encoding="utf-8")
                try:
                    rc_p2v, _ = run_cmd([sys.executable, str(tmp_arch)], tmp_root)
                    if rc_p2v == 0:
                        violations.append(
                            f"E2E_T2_F43_01: Tools/arch_guard.py failed to catch Phase 2 vendor '{token}' in kernel (ERideCore)"
                        )
                finally:
                    p2_vendor_probe.unlink(missing_ok=True)

            # E2E_T2_A1_02: plugin Data subscript (Phase 1)
            lingbo_dir = tmp_root / "Packages" / "ERideKit" / "Sources" / "PluginControllerLingbo"
            lingbo_dir.mkdir(parents=True, exist_ok=True)
            sub_probe = lingbo_dir / "_E2ENegDataSubscriptProbe.swift"
            sub_probe.write_text(
                "import Foundation\npublic func _e2eNegSubscript(_ frame: Data) -> UInt8 { return frame[0] }\n",
                encoding="utf-8",
            )
            try:
                rc_s, _ = run_cmd([sys.executable, str(tmp_arch)], tmp_root)
                if rc_s == 0:
                    violations.append("E2E_T2_A1_02: Tools/arch_guard.py failed to catch Data subscripting in PluginControllerLingbo")
            finally:
                sub_probe.unlink(missing_ok=True)

            # E2E_T2_F43_02: plugin Data subscript across all 8 Phase 2 plugins
            for plugin_name in phase2_plugins:
                p2_dir = tmp_root / "Packages" / "ERideKit" / "Sources" / plugin_name
                p2_dir.mkdir(parents=True, exist_ok=True)
                p2_sub_probe = p2_dir / "_E2ENegPhase2DataSubscriptProbe.swift"
                p2_sub_probe.write_text(
                    "import Foundation\npublic func _e2eNegP2Subscript(_ frame: Data) -> UInt8 { return frame[0] }\n",
                    encoding="utf-8",
                )
                try:
                    rc_p2s, _ = run_cmd([sys.executable, str(tmp_arch)], tmp_root)
                    if rc_p2s == 0:
                        violations.append(
                            f"E2E_T2_F43_02: Tools/arch_guard.py failed to catch Data subscripting in {plugin_name}"
                        )
                finally:
                    p2_sub_probe.unlink(missing_ok=True)

            # E2E_T2_A1_03: sendRawHex outside #if DEBUG
            ninebot_dir = tmp_root / "Packages" / "ERideKit" / "Sources" / "PluginVehicleNinebot"
            ninebot_dir.mkdir(parents=True, exist_ok=True)
            raw_probe = ninebot_dir / "_E2ENegSendRawHexProbe.swift"
            raw_probe.write_text(
                "public func _e2eNegSendRawHex(_ s: String) { sendRawHex(s) }\n",
                encoding="utf-8",
            )
            try:
                rc_r, _ = run_cmd([sys.executable, str(tmp_arch)], tmp_root)
                if rc_r == 0:
                    violations.append("E2E_T2_A1_03: Tools/arch_guard.py failed to catch sendRawHex outside #if DEBUG")
            finally:
                raw_probe.unlink(missing_ok=True)

            # E2E_T2_F43_03: UIKit import & CBCentralManager leak in Phase 2 plugins
            opencast_dir = tmp_root / "Packages" / "ERideKit" / "Sources" / "PluginDisplayOpenCast"
            opencast_dir.mkdir(parents=True, exist_ok=True)
            ui_probe = opencast_dir / "_E2ENegUIKitProbe.swift"
            ui_probe.write_text("import UIKit\npublic struct _E2ENegUIKitProbe {}\n", encoding="utf-8")
            try:
                rc_ui, _ = run_cmd([sys.executable, str(tmp_arch)], tmp_root)
                if rc_ui == 0:
                    violations.append("E2E_T2_F43_03: Tools/arch_guard.py failed to catch 'import UIKit' in PluginDisplayOpenCast")
            finally:
                ui_probe.unlink(missing_ok=True)

            opencan_dir = tmp_root / "Packages" / "ERideKit" / "Sources" / "PluginVehicleOpenCAN"
            opencan_dir.mkdir(parents=True, exist_ok=True)
            cb_probe = opencan_dir / "_E2ENegCBProbe.swift"
            cb_probe.write_text("import CoreBluetooth\npublic let _e2eNegCB: CBCentralManager? = nil\n", encoding="utf-8")
            try:
                rc_cb, _ = run_cmd([sys.executable, str(tmp_arch)], tmp_root)
                if rc_cb == 0:
                    violations.append("E2E_T2_F43_03: Tools/arch_guard.py failed to catch CBCentralManager in PluginVehicleOpenCAN")
            finally:
                cb_probe.unlink(missing_ok=True)

            # E2E_T2_F43_04: Cross-plugin dependency in Package.swift & missing plugin from NO_UI_MODULES fallback
            tmp_pkg_swift = tmp_root / "Packages" / "ERideKit" / "Package.swift"
            if not tmp_pkg_swift.is_file():
                violations.append("E2E_T2_F43_04: Missing Packages/ERideKit/Package.swift")
            else:
                orig_pkg = tmp_pkg_swift.read_text(encoding="utf-8", errors="replace")
                mutated_pkg, pkg_sub_count = re.subn(
                    r'(\.target\s*\(\s*name:\s*"PluginBatteryJKBMS"\s*,\s*dependencies:\s*\[\s*"ERideDomain"\s*)(\])',
                    r'\1, "PluginBatteryANTBMS"\2',
                    orig_pkg,
                    count=1,
                    flags=re.DOTALL,
                )
                if pkg_sub_count == 0:
                    violations.append("E2E_T2_F43_04: Unable to inject cross-plugin dependency into PluginBatteryJKBMS in Package.swift")
                else:
                    try:
                        tmp_pkg_swift.write_text(mutated_pkg, encoding="utf-8")
                        cross_res = check_f1_swiftpm_topology(tmp_root)
                        if cross_res.passed:
                            violations.append(
                                "E2E_T2_F43_04: check_f1_swiftpm_topology failed to reject cross-plugin dependency PluginBatteryJKBMS -> PluginBatteryANTBMS"
                            )
                    finally:
                        tmp_pkg_swift.write_text(orig_pkg, encoding="utf-8")

            orig_arch = tmp_arch.read_text(encoding="utf-8", errors="replace")
            if "NO_UI_MODULES" not in orig_arch or not re.search(r"""["']PluginDisplayZeeho["']""", orig_arch):
                violations.append("E2E_T2_F43_04: Tools/arch_guard.py missing NO_UI_MODULES entry for PluginDisplayZeeho")
            else:
                mutated_arch, arch_sub_count = re.subn(
                    r'["\']PluginDisplayZeeho["\']\s*,?\s*',
                    "",
                    orig_arch,
                    count=1,
                )
                if arch_sub_count == 0:
                    violations.append("E2E_T2_F43_04: Unable to remove PluginDisplayZeeho from NO_UI_MODULES in Tools/arch_guard.py")
                else:
                    zeeho_dir = tmp_root / "Packages" / "ERideKit" / "Sources" / "PluginDisplayZeeho"
                    zeeho_dir.mkdir(parents=True, exist_ok=True)
                    zeeho_ui_probe = zeeho_dir / "_E2ENegNoUIModuleProbe.swift"
                    try:
                        tmp_arch.write_text(mutated_arch, encoding="utf-8")
                        zeeho_ui_probe.write_text("import UIKit\npublic struct _E2ENegNoUIProbe {}\n", encoding="utf-8")
                        parity_ui_violations = check_core_domain_no_ui_ble(tmp_root)
                        if not any("PluginDisplayZeeho" in v and "UIKit" in v for v in parity_ui_violations):
                            violations.append(
                                "E2E_T2_F43_04: check_core_domain_no_ui_ble dynamic Plugin* glob failed to catch UIKit leak when PluginDisplayZeeho omitted from NO_UI_MODULES"
                            )
                    finally:
                        zeeho_ui_probe.unlink(missing_ok=True)
                        tmp_arch.write_text(orig_arch, encoding="utf-8")

        # E2E_T2_A1_05 & E2E_T2_F43_05: generate_project.py --check pbxproj drift, DEVELOPMENT_TEAM, & missing Phase 2 product
        tmp_pbx = tmp_root / "ERideKitDashBoard.xcodeproj" / "project.pbxproj"
        if not tmp_pbx.is_file():
            violations.append("E2E_T2_A1_05: Missing ERideKitDashBoard.xcodeproj/project.pbxproj")
        else:
            rc_gen_base, out_gen_base = run_cmd([sys.executable, str(tmp_gen), "--check"], tmp_root)
            if rc_gen_base != 0:
                violations.append(f"E2E_T2_A1_05: Baseline Tools/generate_project.py --check failed (exit {rc_gen_base}): {out_gen_base[:400]}")
            else:
                orig_pbx = tmp_pbx.read_text(encoding="utf-8", errors="replace")
                try:
                    tmp_pbx.write_text(orig_pbx + "\n// _e2e_pbxproj_drift_marker\n", encoding="utf-8")
                    rc_drift, _ = run_cmd([sys.executable, str(tmp_gen), "--check"], tmp_root)
                    if rc_drift == 0:
                        violations.append("E2E_T2_A1_05: Tools/generate_project.py --check failed to detect modified project.pbxproj drift")

                    mutated_pbx, count = re.subn(
                        r'("?DEVELOPMENT_TEAM"?\s*=\s*)"[^"]*"\s*;',
                        r'\1"ABCDE12345";',
                        orig_pbx,
                    )
                    if count == 0:
                        mutated_pbx = orig_pbx.replace(
                            "buildSettings = {",
                            'buildSettings = { DEVELOPMENT_TEAM = "ABCDE12345";',
                            1,
                        )
                    if mutated_pbx == orig_pbx:
                        violations.append("E2E_T2_A1_05: Unable to inject synthetic DEVELOPMENT_TEAM into project.pbxproj")
                    else:
                        tmp_pbx.write_text(mutated_pbx, encoding="utf-8")
                        rc_team_gen, _ = run_cmd([sys.executable, str(tmp_gen), "--check"], tmp_root)
                        if rc_team_gen == 0:
                            violations.append("E2E_T2_A1_05: Tools/generate_project.py --check failed to detect non-empty DEVELOPMENT_TEAM")
                        rc_team_arch, _ = run_cmd([sys.executable, str(tmp_arch)], tmp_root)
                        if rc_team_arch == 0:
                            violations.append("E2E_T2_A1_05: Tools/arch_guard.py failed to reject non-empty DEVELOPMENT_TEAM")
                finally:
                    tmp_pbx.write_text(orig_pbx, encoding="utf-8")

                # E2E_T2_F43_05: Remove PluginDisplayZeeho from Tools/generate_project.py ERIDEKIT_PRODUCTS -> --check must fail
                orig_gen = tmp_gen.read_text(encoding="utf-8", errors="replace")
                mutated_gen, gen_sub_count = re.subn(
                    r'["\']PluginDisplayZeeho["\']\s*,?\s*',
                    "",
                    orig_gen,
                    count=1,
                )
                if gen_sub_count == 0:
                    violations.append("E2E_T2_F43_05: Unable to remove PluginDisplayZeeho from Tools/generate_project.py ERIDEKIT_PRODUCTS")
                else:
                    try:
                        tmp_gen.write_text(mutated_gen, encoding="utf-8")
                        rc_p2_gen, _ = run_cmd([sys.executable, str(tmp_gen), "--check"], tmp_root)
                        if rc_p2_gen == 0:
                            violations.append("E2E_T2_F43_05: Tools/generate_project.py --check failed to detect missing PluginDisplayZeeho product")
                    finally:
                        tmp_gen.write_text(orig_gen, encoding="utf-8")

    passed = len(violations) == 0
    return CheckResult(
        "E2E_T2_A1_Tool_Negative_Gates",
        ["F1", "F2", "F3", "F32", "F43"],
        "A",
        passed,
        "arch_guard.py & generate_project.py --check Phase 1+2 negative gates (E2E_T2_A1_01..05, E2E_T2_F43_01..05) verified" if passed else "; ".join(violations),
        time.monotonic() - t0,
        violations,
    )


def _extract_balanced_brace_block(text: str, anchor_pattern: str) -> Optional[str]:
    """Find anchor_pattern and return the substring from its first '{' through its matching '}'."""
    m = re.search(anchor_pattern, text, re.DOTALL)
    if not m:
        return None
    brace_start = text.find("{", m.start())
    if brace_start < 0:
        return None
    depth = 0
    for idx in range(brace_start, len(text)):
        ch = text[idx]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return text[brace_start : idx + 1]
    return None


def check_a9_phase2_host_shell(repo_root: pathlib.Path) -> CheckResult:
    """Channel A structural invariants for Area A9 (F39-F43): Phase 2A host generalization & UI routing."""
    t0 = time.monotonic()
    violations: List[str] = []
    app_dir = repo_root / "App"

    slot_bindings_path = app_dir / "Composition" / "SlotPeripheralBindings.swift"
    generic_sheet_path = app_dir / "UI" / "PluginSheets" / "GenericPluginConfigSheetView.swift"
    registry_path = app_dir / "Composition" / "PluginRegistry.swift"
    container_path = app_dir / "Composition" / "AppContainer.swift"
    garage_vm_path = app_dir / "ViewModels" / "GarageViewModel.swift"
    builder_path = app_dir / "UI" / "Garage" / "VehicleBuilderSheetView.swift"
    garage_view_path = app_dir / "UI" / "Garage" / "GarageView.swift"
    battery_sheet_path = app_dir / "UI" / "Garage" / "BatterySlotSheetView.swift"

    for p in (
        slot_bindings_path,
        generic_sheet_path,
        registry_path,
        container_path,
        garage_vm_path,
        builder_path,
        garage_view_path,
        battery_sheet_path,
    ):
        if not p.is_file():
            violations.append(f"Missing Phase 2A host file: {p.relative_to(repo_root)}")

    # 1. SlotPeripheralBindings.swift
    if slot_bindings_path.is_file():
        sb_txt = strip_swift_comments(slot_bindings_path.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        for sym in (
            "SlotPeripheralBindings",
            '"app.slot_bindings"',
            "vehicleHeadPeripheralID",
            "controllerPeripheralID",
            "batteryBMSPeripheralID",
        ):
            if sym not in sb_txt:
                violations.append(f"SlotPeripheralBindings.swift missing '{sym}'")

    # 2. PluginRegistry.swift: 11 descriptors, all 4 factories, display config helpers
    if registry_path.is_file():
        reg_txt = strip_swift_comments(registry_path.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        all_desc_match = re.search(
            r"static\s+let\s+allDescriptors\s*:\s*\[PluginSettingsDescriptor\]\s*=\s*\[(?P<body>.*?)\]",
            reg_txt,
            re.DOTALL,
        )
        if not all_desc_match:
            violations.append("PluginRegistry.swift missing allDescriptors array")
        else:
            desc_body = all_desc_match.group("body")
            required_descriptors = [
                "NinebotTelemetrySession.settingsDescriptor",
                "M365VehicleHeadPlugin.settingsDescriptor",
                "OpenCANVehicleHeadPlugin.settingsDescriptor",
                "NinebotDisplayPlugin.settingsDescriptor",
                "ZeehoDisplayPlugin.settingsDescriptor",
                "OpenCastDisplayPlugin.settingsDescriptor",
                "LingboControllerDriver.settingsDescriptor",
                "FarDriverControllerDriver.settingsDescriptor",
                "JKBMSDriver.settingsDescriptor",
                "ANTBMSDriver.settingsDescriptor",
                "DalyBMSDriver.settingsDescriptor",
            ]
            for sym in required_descriptors:
                if sym not in desc_body:
                    violations.append(f"PluginRegistry.swift allDescriptors missing '{sym}'")

        desc_block = _extract_balanced_brace_block(reg_txt, r"static\s+func\s+descriptor\s*\(")
        if not desc_block:
            violations.append("PluginRegistry.swift missing descriptor(for:)")
        else:
            has_desc_default_nil = bool(re.search(r"\bdefault\s*:\s*return\s+nil\b", desc_block))
            has_desc_first_nil = (
                bool(re.search(r"guard\s+let\s+pluginID\b.*?return\s+nil\b", desc_block, re.DOTALL))
                and bool(re.search(r"return\s+allDescriptors\.first\s*\{", desc_block))
                and "??" not in desc_block
            )
            if not (has_desc_default_nil or has_desc_first_nil):
                violations.append("PluginRegistry.swift descriptor(for:) missing nil fallback for unknown/nil pluginID")

        vh_block = _extract_balanced_brace_block(reg_txt, r"static\s+func\s+makeVehicleHead\s*\(")
        if not vh_block or "M365VehicleHeadPlugin.pluginID" not in vh_block or "OpenCANVehicleHeadPlugin.pluginID" not in vh_block:
            violations.append("PluginRegistry.swift makeVehicleHead(for:) missing M365/OpenCAN cases")
        elif not re.search(r"\bdefault\s*:\s*return\s+nil\b", vh_block):
            violations.append("PluginRegistry.swift makeVehicleHead(for:) missing 'default: return nil' fallback")

        disp_block = _extract_balanced_brace_block(reg_txt, r"static\s+func\s+makeDisplayOutput\s*\(")
        if not disp_block or "ZeehoDisplayPlugin.pluginID" not in disp_block or "OpenCastDisplayPlugin.pluginID" not in disp_block:
            violations.append("PluginRegistry.swift makeDisplayOutput(for:) missing Zeeho/OpenCast cases")
        elif not re.search(r"\bdefault\s*:\s*return\s+nil\b", disp_block):
            violations.append("PluginRegistry.swift makeDisplayOutput(for:) missing 'default: return nil' fallback")

        ctrl_block = _extract_balanced_brace_block(reg_txt, r"static\s+func\s+makeControllerDriver\s*\(")
        if not ctrl_block or "FarDriverControllerDriver.pluginID" not in ctrl_block:
            violations.append("PluginRegistry.swift makeControllerDriver(for:) missing FarDriver case")
        elif not re.search(r"\bdefault\s*:\s*return\s+nil\b", ctrl_block):
            violations.append("PluginRegistry.swift makeControllerDriver(for:) missing 'default: return nil' fallback")

        bat_block = _extract_balanced_brace_block(reg_txt, r"static\s+func\s+makeBatteryDriver\s*\(")
        if not bat_block:
            violations.append("PluginRegistry.swift missing makeBatteryDriver(for:)")
        else:
            for sym in ("JKBMSDriver.pluginID", "ANTBMSDriver.pluginID", "DalyBMSDriver.pluginID"):
                if sym not in bat_block:
                    violations.append(f"PluginRegistry.swift makeBatteryDriver(for:) missing '{sym}'")
            if not re.search(r"\bdefault\s*:\s*return\s+nil\b", bat_block):
                violations.append("PluginRegistry.swift makeBatteryDriver(for:) missing 'default: return nil' fallback")

        for helper in ("func resolveDisplaySettings(", "func makeDisplayStartConfig("):
            if helper not in reg_txt:
                violations.append(f"PluginRegistry.swift missing '{helper}'")

    # 3. AppContainer.swift: .pullDriven wiring, display generalization, logging-only AutoParamSync
    if container_path.is_file():
        ac_txt = strip_swift_comments(container_path.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        if "NinebotDisplayConfig" in ac_txt:
            violations.append("AppContainer.swift must not reference hardcoded NinebotDisplayConfig")
        if "cachedDisplaySettings: PluginRegistry.DisplayRuntimeSettings?" not in ac_txt:
            violations.append("AppContainer.swift missing generalized cachedDisplaySettings")

        bind_block = _extract_balanced_brace_block(ac_txt, r"func\s+bindDisplayCallbacks\s*\(")
        if not bind_block or "onPullFrameRequested" not in bind_block or "onDemandChanged" not in bind_block:
            violations.append("AppContainer.swift bindDisplayCallbacks must wire onPullFrameRequested and onDemandChanged")

        teardown_block = _extract_balanced_brace_block(ac_txt, r"func\s+teardownActivePlugins\s*\(")
        if not teardown_block or "onDemandChanged = nil" not in teardown_block or "onPullFrameRequested = nil" not in teardown_block:
            violations.append("AppContainer.swift teardownActivePlugins must clear onDemandChanged and onPullFrameRequested")

        if "case .pushDriven = state.deliveryMode" not in ac_txt:
            violations.append("AppContainer.swift startRenderPumpTimer must gate push frames with 'case .pushDriven = state.deliveryMode'")
        if "renderBox.isDisplayDemandActive()" not in ac_txt:
            violations.append("AppContainer.swift needsHighFrequencyUITick must consult renderBox.isDisplayDemandActive()")
        if "PluginRegistry.resolveDisplaySettings(for:" not in ac_txt or "PluginRegistry.makeDisplayStartConfig(" not in ac_txt:
            violations.append("AppContainer.swift must build display configs generically via PluginRegistry")

        cred_block = _extract_balanced_brace_block(ac_txt, r"func\s+refreshCredentialSummary\s*\(")
        if not cred_block or "SlotPeripheralBindings.decode" not in cred_block or "PluginRegistry.descriptor" not in cred_block:
            violations.append("AppContainer.swift refreshCredentialSummary must generalize non-Ninebot Slot 1 plugins via SlotPeripheralBindings")

        auto_param_block = _extract_balanced_brace_block(ac_txt, r"capabilityRouter\.onAutoParamsDiscovered\s*=")
        if not auto_param_block:
            violations.append("AppContainer.swift missing capabilityRouter.onAutoParamsDiscovered handler")
        else:
            if "logger.log" not in auto_param_block:
                violations.append("AppContainer.swift onAutoParamsDiscovered must log discovered parameters")
            for forbidden_mut in ("saveProfile", "updateActiveVehicleCircumference", ".calibration"):
                if forbidden_mut in auto_param_block:
                    violations.append(f"AppContainer.swift onAutoParamsDiscovered must stay logging-only (found '{forbidden_mut}')")

    # 4. GarageViewModel.swift
    if garage_vm_path.is_file():
        vm_txt = strip_swift_comments(garage_vm_path.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        for sym in (
            "func pluginConfigJSONText(",
            "func validatePluginConfigJSON(",
            "func savePluginConfigJSON(",
            "func resetPluginConfigToDefault(",
            "SlotPeripheralBindings.decode",
        ):
            if sym not in vm_txt:
                violations.append(f"GarageViewModel.swift missing '{sym}'")

    # 5. VehicleBuilderSheetView.swift
    if builder_path.is_file():
        vb_txt = strip_swift_comments(builder_path.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        if "PluginRegistry.descriptors(for: .batteryAndRange)" not in vb_txt:
            violations.append("VehicleBuilderSheetView.swift missing Slot 4 PluginRegistry.descriptors(for: .batteryAndRange) picker")
        if "draft.batteryPluginID" not in vb_txt:
            violations.append("VehicleBuilderSheetView.swift missing draft.batteryPluginID binding")
        auth_block = _extract_balanced_brace_block(vb_txt, r"func\s+recomputeDefaultAuthorityIfNeeded\s*\(")
        if not auth_block or ".batteryBMS" not in auth_block:
            violations.append("VehicleBuilderSheetView.swift recomputeDefaultAuthorityIfNeeded must handle .batteryBMS")

    # 6. GarageView.swift, BatterySlotSheetView.swift, GenericPluginConfigSheetView.swift
    if garage_view_path.is_file():
        gv_txt = strip_swift_comments(garage_view_path.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        if "func routeForPlugin(pluginID:" not in gv_txt or ".genericPlugin(pluginID:" not in gv_txt:
            violations.append("GarageView.swift missing dynamic routeForPlugin(pluginID:slotKind:) -> .genericPlugin routing")
        if "GenericPluginConfigSheetView(" not in gv_txt:
            violations.append("GarageView.swift missing GenericPluginConfigSheetView sheet")
        if "telemetryVM.displayStats.portConflictDetected" not in gv_txt:
            violations.append("GarageView.swift missing telemetryVM.displayStats.portConflictDetected indicator")
        if ".bleScanner(slot: .batteryBMS)" not in gv_txt or "slotKind: .batteryAndRange" not in gv_txt:
            violations.append("GarageView.swift missing Slot 4 BMS scan/bind or BMS config action")

    if battery_sheet_path.is_file():
        bs_txt = strip_swift_comments(battery_sheet_path.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        if "BLEScannerSheetView(" not in bs_txt or ".batteryBMS" not in bs_txt or "GenericPluginConfigSheetView(" not in bs_txt:
            violations.append("BatterySlotSheetView.swift missing Smart BMS scanner/config navigation links")

    if generic_sheet_path.is_file():
        gs_txt = strip_swift_comments(generic_sheet_path.read_text(encoding="utf-8", errors="replace"), strip_strings=False)
        for sym in ("portConflictDetected", "savePluginConfigJSON", "resetPluginConfigToDefault", "CFBooleanGetTypeID"):
            if sym not in gs_txt:
                violations.append(f"GenericPluginConfigSheetView.swift missing '{sym}'")

    passed = len(violations) == 0
    return CheckResult(
        "A9_Phase2_Host_Structure",
        ["F39", "F40", "F41", "F42", "F43"],
        "A",
        passed,
        "Phase 2A host generalization, .pullDriven wiring, Slot 4 BMS picker & dynamic sheet routing verified" if passed else "; ".join(violations),
        time.monotonic() - t0,
        violations,
    )


def run_infra_mode(repo_root: pathlib.Path, e2e_root: pathlib.Path) -> List[CheckResult]:
    return [
        check_f1_swiftpm_topology(repo_root),
        check_f2_xcode_project(repo_root),
        check_f3_static_arch_guard(repo_root, e2e_root),
        check_t2_a1_tool_negative_gates(repo_root),
        check_f4_clean_room_compliance(repo_root),
        check_f5_legacy_cleanup(repo_root),
        check_f34_to_f38_app_shell(repo_root),
        check_a9_phase2_host_shell(repo_root),
    ]


# ---------------------------------------------------------------------------
# Channel B: SwiftPM E2E Mode
# ---------------------------------------------------------------------------

CHANNEL_B_MATRIX_CHANNELS = ("B", "B+A", "A+B+C")

CHECK_MATRIX_TEST_MAP: Dict[str, List[str]] = {
    "F1_SwiftPM_Topology": [
        "E2E_T1_A1_01_SwiftPMPackageTopology",
        "E2E_T1_F43_01_SwiftPM18LibsAnd17TestTargetsDependencyWall",
    ],
    "F2_Xcode_Project_Generator": [
        "E2E_T1_A1_02_XcodeProjectGeneratorCheck",
        "E2E_T1_F43_03_GenerateProject18ProductsSyncAndZeroTeam",
    ],
    "F3_Static_Arch_Guard": [
        "E2E_T1_A1_03_StaticArchGuardPass",
        "E2E_T1_F43_02_ArchGuardAll8PluginsInNoUIModulesPass",
        "E2E_T2_F39_04_ArchGuardRule5ZeroDispatchQueueSyncInAppAndPackages",
    ],
    "F4_Clean_Room_License_Hygiene": [
        "E2E_T1_A1_04_LicenseAndAttributionCompliance",
        "E2E_T2_A1_06_LegacyPathsAndLicenseCleanRoomBoundary",
    ],
    "F5_Legacy_Cleanup": [
        "E2E_T1_A1_05_LegacyCleanupVerified",
        "E2E_T2_A1_06_LegacyPathsAndLicenseCleanRoomBoundary",
    ],
    "E2E_T2_A1_Tool_Negative_Gates": [
        "E2E_T2_A1_01_ArchGuardCatchesVendorNameInKernel",
        "E2E_T2_A1_02_ArchGuardCatchesDataSubscriptInPlugin",
        "E2E_T2_A1_03_ArchGuardCatchesSendRawHexOutsideDebug",
        "E2E_T2_A1_05_GenerateProjectDriftAndTeamLeakCheck",
        "E2E_T2_F43_01_ArchGuardCatchesVendorIdentifiersForAll8Phase2VendorsInKernel",
        "E2E_T2_F43_02_ArchGuardCatchesDataSubscriptInAll8Phase2Plugins",
        "E2E_T2_F43_03_ArchGuardCatchesUIKitOrCoreBluetoothImportInPhase2Plugins",
        "E2E_T2_F43_04_ArchGuardCatchesMissingPluginFromNoUIModulesAndCrossPluginImport",
        "E2E_T2_F43_05_GenerateProjectDetectsMissingPhase2ProductAndTeamLeak",
    ],
    "F34_F38_App_Shell_Structure": [
        "E2E_T1_A1_06_HostAppEntryAndMetadata",
        "E2E_T1_A8_05_CompositionRootAndPlatformAdapters",
        "E2E_T1_A8_06_SixViewModelsAndFiveTabUIWiring",
        "E2E_T2_A1_06_LegacyPathsAndLicenseCleanRoomBoundary",
    ],
    "A9_Phase2_Host_Structure": [
        "E2E_T1_F39_01_DisplayOutputPortPullDrivenContractWiring",
        "E2E_T1_F39_02_PullDrivenRenderPathTriggersSyncWithoutDeadlock",
        "E2E_T1_F39_03_OnDemandChangedTogglesHighFreqRenderReadiness",
        "E2E_T1_F39_04_PushDrivenRegressionPreservedAlongsidePullPath",
        "E2E_T1_F39_05_PullDrivenScreenProfileRescalePropagation",
        "E2E_T1_F40_01_GenericDisplayConfigDecodingAcrossAllThreeDisplays",
        "E2E_T1_F40_02_ActivateAndReloadProfileForPhase2Displays",
        "E2E_T1_F40_03_GeneralizedDisplayReachabilityProbeDispatch",
        "E2E_T1_F40_04_GeneralizedStartStreamingLifecycle",
        "E2E_T1_F40_05_GarageViewModelActiveDisplayModelNameGeneric",
        "E2E_T1_F41_01_GeneralizedCredentialSummaryForNonNinebotSlot1",
        "E2E_T1_F41_02_SlotPeripheralBindingsRoundTripSlot1And3And4",
        "E2E_T1_F41_03_GeneralizedSlotScanAndMatchConfidencePartitioning",
        "E2E_T1_F41_04_AutoParamSyncCapabilityRemainsLoggingOnly",
        "E2E_T1_F41_05_GenericBatteryClientFirstWriteCharAndIneligiblePower",
        "E2E_T1_F42_01_PluginRegistrySlot1OrderingAndAll11Descriptors",
        "E2E_T1_F42_02_PluginRegistrySlot4PickerAndMakeBatteryDriver",
        "E2E_T1_F42_03_VehicleBuilderSlot4BatteryPickerAndAuthorityRecompute",
        "E2E_T1_F42_04_GarageViewSlot4BMSScanBindAndDynamicSheetRouting",
        "E2E_T1_F42_05_GenericPluginConfigSheetJSONPersistence",
        "E2E_T1_F43_05_E2EMatrixAndRunnerPhase2Sync",
        "E2E_T2_F40_05_ZeroHardcodedNinebotDisplayPluginChecksInLifecycleMethods",
        "E2E_T2_F41_03_AutoParamSyncExtremeValuesNeverMutateVehicleCalibration",
        "E2E_T2_F42_01_PluginRegistrySlot1OpenCANStrictlyLastInvariant",
        "E2E_T2_F42_02_PluginRegistryUnknownIDReturnsNilFactoriesAndDescriptor",
        "E2E_T2_F42_03_VehicleBuilderAuthorityRecomputeWithAllFourSlotsEmptyOrBMSOnly",
        "E2E_T2_F42_04_GarageViewMissingPluginConfigOpensGenericSheetWithDefaults",
        "E2E_T2_F42_05_Slot4PickerToggleNilToJKToDalyClearsStaleDriverState",
        "E2E_T3_40_Phase2FullToolchain_ArchGuard_XcodeGen_ZeroTestableImport",
        "E2E_T4_17_Phase2HostGeneralization_BuilderToGarageToDashboardE2E",
    ],
    "Xcode_Release_Strip_Debug_Symbols": [
        "E2E_T2_A1_04_ReleaseBuildStripsSendRawHexAndDebugProbe",
    ],
}


def swift_matrix_tests_for_tier(matrix: Dict[str, Any], tier: str) -> List[Dict[str, Any]]:
    tests = matrix.get("tests", [])
    return [
        t
        for t in tests
        if t.get("channel") in CHANNEL_B_MATRIX_CHANNELS
        and (tier == "all" or str(t.get("tier")) == tier)
    ]


def swift_features_for_tier(tier: str, matrix: Optional[Dict[str, Any]] = None) -> List[str]:
    if matrix is None:
        try:
            matrix = load_feature_matrix()
        except Exception:
            return [f"F{i}" for i in list(range(6, 34)) + list(range(39, 52))]
    feats: set[str] = set()
    for t in swift_matrix_tests_for_tier(matrix, tier):
        feats.update(t.get("features", []))
    return sorted(feats, key=lambda x: int(x[1:]))


SWIFT_FAILURE_LINE_PATTERNS = [
    re.compile(r"Test Case .* failed"),
    re.compile(r"Test Suite .* failed"),
    re.compile(r":\s*error:\s*"),
    re.compile(r"Executed \d+ tests?, with [1-9]\d* failure"),
    re.compile(r"✘ Test "),
]


def extract_swift_test_failure_details(out: str, tail_chars: int = 1200, max_lines: int = 50) -> str:
    seen: set[str] = set()
    failure_lines: List[str] = []
    for raw_line in out.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if any(pat.search(line) for pat in SWIFT_FAILURE_LINE_PATTERNS):
            if line not in seen:
                seen.add(line)
                failure_lines.append(line)
                if len(failure_lines) >= max_lines:
                    break
    tail = out[-tail_chars:]
    if failure_lines:
        return "Failures:\n" + "\n".join(failure_lines) + f"\n--- Tail ({tail_chars} chars) ---\n" + tail
    return tail


def run_swift_mode(repo_root: pathlib.Path, e2e_root: pathlib.Path, tier: str) -> List[CheckResult]:
    t0 = time.monotonic()
    testable_violations = check_e2e_zero_testable_import(e2e_root)
    if testable_violations:
        return [
            CheckResult(
                "SwiftPM_Zero_Testable_Import_Guard",
                ["F3"],
                "B",
                False,
                "@testable import forbidden in Tests/ERideKitE2ETests/",
                time.monotonic() - t0,
                testable_violations,
            )
        ]

    tier_features = swift_features_for_tier(tier)
    pkg_manifest = repo_root / "Packages" / "ERideKit" / "Package.swift"
    if not pkg_manifest.is_file():
        return [
            CheckResult(
                "SwiftPM_E2E_Suite",
                tier_features,
                "B",
                False,
                f"Packages/ERideKit/Package.swift not found at {pkg_manifest}",
                time.monotonic() - t0,
                [f"Missing {pkg_manifest}"],
            )
        ]

    cmd = ["swift", "test", "--package-path", str(e2e_root)]
    tier_map = {
        "1": "Tier1FeatureCoverageTests",
        "2": "Tier2BoundaryAndErrorTests",
        "3": "Tier3PairwiseIntegrationTests",
        "4": "Tier4RealWorldScenariosTests",
    }
    if tier in tier_map:
        cmd.extend(["--filter", tier_map[tier]])

    rc, out = run_cmd(cmd, repo_root)
    warnings = check_xcodebuild_zero_warnings(out)
    passed = rc == 0 and len(warnings) == 0
    violations: List[str] = []
    if rc != 0:
        violations.append(f"swift test failed (exit {rc}): {extract_swift_test_failure_details(out)}")
    violations.extend(warnings)
    return [
        CheckResult(
            f"SwiftPM_E2E_Tier_{tier}",
            tier_features,
            "B",
            passed,
            f"swift test --filter {tier_map.get(tier, 'ALL')} passed with 0 warnings" if passed else "; ".join(violations),
            time.monotonic() - t0,
            violations,
        )
    ]


# ---------------------------------------------------------------------------
# Channel C: Xcode Debug & Release Builds + Release Symbol Exclusion
# ---------------------------------------------------------------------------

def run_xcode_mode(repo_root: pathlib.Path) -> List[CheckResult]:
    results: List[CheckResult] = []
    xcodeproj = repo_root / "ERideKitDashBoard.xcodeproj"
    if not xcodeproj.is_dir():
        return [
            CheckResult(
                "Xcode_Project_Exists",
                ["F2", "F34", "F35", "F36", "F37", "F38"],
                "C",
                False,
                f"Missing {xcodeproj}",
                0.0,
                [f"Missing {xcodeproj}"],
            )
        ]

    for config in ("Debug", "Release"):
        t0 = time.monotonic()
        cmd = [
            "xcodebuild",
            "build",
            "-project",
            str(xcodeproj),
            "-scheme",
            "ERideKitDashBoard",
            "-configuration",
            config,
            "-destination",
            "generic/platform=iOS Simulator",
            "CODE_SIGNING_ALLOWED=NO",
        ]
        rc, out = run_cmd(cmd, repo_root)
        warnings = check_xcodebuild_zero_warnings(out)
        violations: List[str] = []
        if rc != 0:
            violations.append(f"xcodebuild {config} failed (exit {rc}): {out[-1500:]}")
        violations.extend(warnings)
        passed = rc == 0 and len(warnings) == 0
        results.append(
            CheckResult(
                f"Xcode_iOS_Build_{config}",
                ["F34", "F35", "F36", "F37", "F38", "F43"],
                "C",
                passed,
                f"xcodebuild {config} succeeded with 0 compiler warnings" if passed else f"{len(violations)} failure/warning(s)",
                time.monotonic() - t0,
                violations,
            )
        )

    # Release binary symbol exclusion check
    t0 = time.monotonic()
    sym_violations: List[str] = []
    bs_cmd = [
        "xcodebuild",
        "-showBuildSettings",
        "-project",
        str(xcodeproj),
        "-scheme",
        "ERideKitDashBoard",
        "-configuration",
        "Release",
        "-destination",
        "generic/platform=iOS Simulator",
        "CODE_SIGNING_ALLOWED=NO",
    ]
    rc_bs, bs_out = run_cmd(bs_cmd, repo_root)
    if rc_bs != 0:
        sym_violations.append(f"-showBuildSettings failed (exit {rc_bs})")
    else:
        target_build_dir = None
        executable_path = None
        for line in bs_out.splitlines():
            m = re.match(r"^\s*([A-Z0-9_]+)\s*=\s*(.+)$", line)
            if not m:
                continue
            k, v = m.group(1), m.group(2).strip()
            if k == "TARGET_BUILD_DIR":
                target_build_dir = pathlib.Path(v)
            elif k == "EXECUTABLE_PATH":
                executable_path = v
        if not target_build_dir or not executable_path:
            sym_violations.append("Could not resolve TARGET_BUILD_DIR / EXECUTABLE_PATH from Release build settings")
        else:
            binary_path = target_build_dir / executable_path
            if not binary_path.is_file():
                sym_violations.append(f"Release binary not found at {binary_path}")
            else:
                for tool in (["nm", "-gU", str(binary_path)], ["strings", str(binary_path)]):
                    rc_t, t_out = run_cmd(tool, repo_root)
                    if rc_t != 0:
                        sym_violations.append(f"{tool[0]} failed on {binary_path}: {t_out[:200]}")
                        continue
                    for forbidden in ("sendRawHex", "NinebotDebugProbe"):
                        if forbidden in t_out:
                            sym_violations.append(f"Release binary contains forbidden debug symbol/string '{forbidden}' via {tool[0]}")

    sym_passed = len(sym_violations) == 0
    results.append(
        CheckResult(
            "Xcode_Release_Strip_Debug_Symbols",
            ["F32", "F34", "F43"],
            "C",
            sym_passed,
            "Release binary excludes sendRawHex and NinebotDebugProbe" if sym_passed else "; ".join(sym_violations),
            time.monotonic() - t0,
            sym_violations,
        )
    )
    return results


# ---------------------------------------------------------------------------
# Report Generation (--json-out / --md-out)
# ---------------------------------------------------------------------------

def build_report(results: List[CheckResult], matrix: Dict[str, Any], mode: str, tier: str) -> Dict[str, Any]:
    features = matrix.get("features", {})
    matrix_tests = matrix.get("tests", [])
    test_by_id = {t["id"]: t for t in matrix_tests if "id" in t}

    feature_checks: Dict[str, List[CheckResult]] = {fid: [] for fid in features}
    feature_tests: Dict[str, List[str]] = {fid: [] for fid in features}
    executed_test_ids: set[str] = set()

    def _add_feature_check(fid: str, res: CheckResult) -> None:
        if fid in feature_checks and res not in feature_checks[fid]:
            feature_checks[fid].append(res)

    def _add_feature_test(fid: str, tid: str) -> None:
        executed_test_ids.add(tid)
        if fid in feature_tests and tid not in feature_tests[fid]:
            feature_tests[fid].append(tid)

    for res in results:
        if res.check_id.startswith("SwiftPM_E2E_Tier_") or res.check_id == "SwiftPM_E2E_Suite":
            active_tier = res.check_id[len("SwiftPM_E2E_Tier_"):] if res.check_id.startswith("SwiftPM_E2E_Tier_") else tier
            if mode == "swift" and tier != "all":
                active_tier = tier
            matched_tests = swift_matrix_tests_for_tier(matrix, active_tier)
            for t_entry in matched_tests:
                tid = t_entry["id"]
                for fid in t_entry.get("features", []):
                    _add_feature_check(fid, res)
                    _add_feature_test(fid, tid)
        elif res.check_id in CHECK_MATRIX_TEST_MAP:
            for tid in CHECK_MATRIX_TEST_MAP[res.check_id]:
                t_entry = test_by_id.get(tid)
                if not t_entry:
                    continue
                for fid in t_entry.get("features", []):
                    if fid in res.features:
                        _add_feature_check(fid, res)
                        _add_feature_test(fid, tid)
            for fid in res.features:
                _add_feature_check(fid, res)
        else:
            for fid in res.features:
                _add_feature_check(fid, res)

    # E2E_T1_F43_04 spans all 3 Xcode checks
    check_ids_present = {r.check_id for r in results}
    xcode_required = {
        "Xcode_iOS_Build_Debug",
        "Xcode_iOS_Build_Release",
        "Xcode_Release_Strip_Debug_Symbols",
    }
    if xcode_required.issubset(check_ids_present):
        t1_f43_04 = test_by_id.get("E2E_T1_F43_04_DualXcodeBuildZeroWarningsAndDebugSymbolStrip")
        if t1_f43_04:
            for fid in t1_f43_04.get("features", []):
                if feature_checks.get(fid):
                    _add_feature_test(fid, t1_f43_04["id"])

    # E2E_T4_10 and E2E_T4_18 span infra + swift + xcode in full mode (--tier all)
    if mode == "full" and tier == "all":
        t4_10_required = {
            "F1_SwiftPM_Topology",
            "F2_Xcode_Project_Generator",
            "F3_Static_Arch_Guard",
            "F4_Clean_Room_License_Hygiene",
            "F5_Legacy_Cleanup",
            "F34_F38_App_Shell_Structure",
            "Xcode_iOS_Build_Debug",
            "Xcode_iOS_Build_Release",
            "Xcode_Release_Strip_Debug_Symbols",
        }
        t4_10 = test_by_id.get("E2E_T4_10_FullToolchainReleaseAndCleanRoomCompliancePipeline")
        if t4_10 and t4_10_required.issubset(check_ids_present):
            for fid in t4_10.get("features", []):
                if feature_checks.get(fid):
                    _add_feature_test(fid, t4_10["id"])

        t4_18_required = t4_10_required | {"A9_Phase2_Host_Structure", "SwiftPM_E2E_Tier_all"}
        t4_18 = test_by_id.get("E2E_T4_18_Phase2FullReleaseComplianceAndCleanRoomGate")
        if t4_18 and t4_18_required.issubset(check_ids_present):
            for fid in t4_18.get("features", []):
                if feature_checks.get(fid):
                    _add_feature_test(fid, t4_18["id"])

    feature_status: Dict[str, Dict[str, Any]] = {}
    for fid in sorted(features.keys(), key=lambda x: int(x[1:])):
        relevant = feature_checks.get(fid, [])
        if not relevant:
            status = "NOT_RUN"
        elif all(r.passed for r in relevant):
            status = "PASS"
        else:
            status = "FAIL"
        feature_status[fid] = {
            "name": features[fid]["name"],
            "area": features[fid]["area"],
            "channels": features[fid]["channels"],
            "status": status,
            "checks": [r.check_id for r in relevant],
            "tests": feature_tests.get(fid, []),
        }

    overall_passed = all(r.passed for r in results) and len(results) > 0
    return {
        "generated_at_utc": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "mode": mode,
        "tier": tier,
        "overall_status": "PASS" if overall_passed else "FAIL",
        "summary": {
            "total_checks": len(results),
            "passed": sum(1 for r in results if r.passed),
            "failed": sum(1 for r in results if not r.passed),
            "matrix_total_tests": len(matrix_tests),
            "executed_matrix_tests": len(executed_test_ids),
        },
        "checks": [dataclasses.asdict(r) for r in results],
        "feature_traceability": feature_status,
    }


def render_markdown_report(report: Dict[str, Any]) -> str:
    lines = [
        f"# ERideKitDashBoard E2E Report ({report['overall_status']})",
        "",
        f"- **Generated (UTC)**: `{report['generated_at_utc']}`",
        f"- **Mode**: `{report['mode']}` | **Tier**: `{report['tier']}`",
        f"- **Checks**: `{report['summary']['passed']}/{report['summary']['total_checks']}` passed (`{report['summary'].get('executed_matrix_tests', 0)}/{report['summary']['matrix_total_tests']}` matrix tests executed)",
        "",
        "## Check Results",
        "| Check | Channel | Status | Duration (s) | Details |",
        "|---|---|---|---|---|",
    ]
    for c in report["checks"]:
        st = "PASS" if c["passed"] else "FAIL"
        lines.append(f"| `{c['check_id']}` | {c['channel']} | **{st}** | {c['duration_sec']:.2f} | {c['details']} |")
        for v in c.get("violations", [])[:10]:
            lines.append(f"  - Violation: `{v}`")

    lines.extend([
        "",
        f"## Feature Traceability (F1–F{len(report['feature_traceability'])})",
        "| Feature | Area | Channels | Status | Checks | Matrix Tests |",
        "|---|---|---|---|---|---|",
    ])
    for fid, info in report["feature_traceability"].items():
        checks_str = ", ".join(info["checks"]) if info["checks"] else "—"
        tests_count = len(info.get("tests", []))
        tests_str = str(tests_count) if tests_count else "—"
        lines.append(f"| {fid} ({info['name']}) | {info['area']} | {','.join(info['channels'])} | {info['status']} | {checks_str} | {tests_str} |")
    lines.append("")
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Self-Test Suite (--self-test)
# ---------------------------------------------------------------------------

class RunnerSelfTests(unittest.TestCase):
    def test_feature_matrix_completeness_and_thresholds(self) -> None:
        matrix = load_feature_matrix(FIXTURES_DIR / "feature_matrix.json")
        errors = validate_feature_matrix(matrix)
        self.assertEqual(errors, [], f"feature_matrix.json errors: {errors}")

    def test_fixtures_valid_json_and_required_fields(self) -> None:
        hist = json.loads((FIXTURES_DIR / "legacy_lingbo_ride_history.json").read_text(encoding="utf-8"))
        self.assertIsInstance(hist, list)
        self.assertGreaterEqual(len(hist), 2)
        lingbo_recs = [r for r in hist if r.get("primarySource") == "lingbo_ble"]
        gps_recs = [r for r in hist if r.get("primarySource") == "gps_imu"]
        self.assertTrue(lingbo_recs, "Expected .lingboBLE record")
        self.assertTrue(gps_recs, "Expected .gpsIMU record")
        self.assertEqual(lingbo_recs[0]["startedAt"], 750000000)
        for absent in ("schemaVersion", "vehicleProfileID", "vehicleNameSnapshot"):
            self.assertNotIn(absent, lingbo_recs[0])
        self.assertEqual(gps_recs[0]["peakPowerWatts"], 950.0)
        self.assertEqual(gps_recs[0]["netEnergyWh"], 12.5)

        cred = json.loads((FIXTURES_DIR / "legacy_ninebot_credential.json").read_text(encoding="utf-8"))
        for key in ("sn", "pwd", "bt_name", "auth_param", "adv_version", "model", "ident", "nus_channel", "ble_board", "created_at", "tool"):
            self.assertIn(key, cred)
        self.assertEqual(cred["nus_channel"], "nordic")
        self.assertEqual(cred["ble_board"], 4)
        self.assertEqual(cred["tool"], "LingboDashBoard-Enc2")
        self.assertEqual(len(cred["pwd"]), 32)
        self.assertEqual(len(cred["auth_param"]), 32)

        unk = json.loads((FIXTURES_DIR / "legacy_ninebot_unknown_nus.json").read_text(encoding="utf-8"))
        self.assertEqual(unk["nus_channel"], "future_channel_v9")
        self.assertEqual(len(unk["pwd"]), 32)

        frames = json.loads((FIXTURES_DIR / "lingbo_real_frames.json").read_text(encoding="utf-8"))
        self.assertEqual(len(bytes.fromhex(frames["realFrame1Hex"])), 41)
        self.assertEqual(len(bytes.fromhex(frames["realFrame2Hex"])), 41)
        self.assertEqual(len(bytes.fromhex(frames["realCoeffHex"])), 16)
        self.assertEqual(set(frames["readOnlyCommands"].keys()), {"0x22", "0x01", "0x20"})

        # Phase 2 fixtures (8 files)
        m365 = json.loads((FIXTURES_DIR / "m365_frames.json").read_text(encoding="utf-8"))
        self.assertEqual(len(bytes.fromhex(m365["validFrames"]["classic55AA_escB0"]["hex"])), 40)
        self.assertEqual(len(bytes.fromhex(m365["validFrames"]["classic55AA_bms34_voltage"]["hex"])), 10)
        self.assertEqual(
            set(m365["readOnlyCommands"].keys()),
            {"escMotorInfo_0xB0", "escSpeed_0x26", "bmsPercent_0x32", "bmsVoltage_0x34"},
        )

        opencan = json.loads((FIXTURES_DIR / "opencan_frames.json").read_text(encoding="utf-8"))
        self.assertTrue(opencan["slcan"]["ignition100"].startswith("t100"))
        self.assertEqual(len(bytes.fromhex(opencan["gvret"]["timestampedSpeed101Hex"])), 18)
        self.assertEqual(len(bytes.fromhex(opencan["gvret"]["compactBattery102Hex"])), 13)

        zeeho = json.loads((FIXTURES_DIR / "zeeho_pxc_frames.json").read_text(encoding="utf-8"))
        self.assertGreater(len(bytes.fromhex(zeeho["probeRequestHex"])), 14)
        self.assertGreater(len(bytes.fromhex(zeeho["probeReplyHex"])), 14)
        self.assertGreater(len(bytes.fromhex(zeeho["framePullResponseHex"])), 14)

        opencast = json.loads((FIXTURES_DIR / "opencast_vectors.json").read_text(encoding="utf-8"))
        self.assertEqual(opencast["defaultPort"], 8848)
        self.assertEqual(opencast["previewServerPort"], 8080)
        self.assertEqual(opencast["websocketKeyPairs"][0]["key"], "dGhlIHNhbXBsZSBub25jZQ==")
        self.assertEqual(opencast["websocketKeyPairs"][0]["expectedAccept"], "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

        fardriver = json.loads((FIXTURES_DIR / "fardriver_frames.json").read_text(encoding="utf-8"))
        for k in ("e2SpeedGearHex", "e8VoltageCurrentHex", "eePhaseCurrentHex", "d6ControllerTempHex", "f4MotorTempSocHex"):
            self.assertEqual(len(bytes.fromhex(fardriver["telemetryFrames"][k])), 16)
        self.assertEqual(len(bytes.fromhex(fardriver["keepaliveCommandHex"])), 8)

        jkbms = json.loads((FIXTURES_DIR / "jkbms_frames.json").read_text(encoding="utf-8"))
        self.assertEqual(len(bytes.fromhex(jkbms["cellInfo24SHex"])), 300)
        self.assertEqual(len(bytes.fromhex(jkbms["cellInfo32SHex"])), 300)
        self.assertGreaterEqual(len(jkbms["cellInfo24SMTUChunksHex"]), 10)
        self.assertEqual(set(jkbms["readCommands"].keys()), {"queryCellInfo0x96Hex", "queryDeviceInfo0x97Hex"})

        antbms = json.loads((FIXTURES_DIR / "antbms_frames.json").read_text(encoding="utf-8"))
        self.assertEqual(len(bytes.fromhex(antbms["legacy140Hex"])), 140)
        self.assertTrue(bytes.fromhex(antbms["status7EA1Hex"]).startswith(b"\x7E\xA1"))

        daly = json.loads((FIXTURES_DIR / "dalybms_frames.json").read_text(encoding="utf-8"))
        for k in ("cmd0x90Hex", "cmd0x91Hex", "cmd0x92Hex", "cmd0x93Hex", "cmd0x94Hex", "cmd0x95Hex"):
            self.assertEqual(len(bytes.fromhex(daly["a5Responses"][k])), 13)
        self.assertTrue(bytes.fromhex(daly["modbusResponseHex"]).startswith(b"\xD2\x03"))

    def test_zero_testable_import_scanner(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            clean_file = root / "CleanTests.swift"
            clean_file.write_text("import XCTest\nimport ERideCore\n// @testable import ERideCore\n", encoding="utf-8")
            self.assertEqual(check_e2e_zero_testable_import(root), [])

            bad_file = root / "BadTests.swift"
            bad_file.write_text("import XCTest\n@testable import ERideCore\n", encoding="utf-8")
            violations = check_e2e_zero_testable_import(root)
            self.assertEqual(len(violations), 1)
            self.assertIn("@testable import", violations[0])

    def test_static_guard_catches_vendor_name_in_kernel(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pkg = pathlib.Path(tmp) / "Packages" / "ERideKit"
            for mod in KERNEL_MODULES:
                (pkg / "Sources" / mod).mkdir(parents=True, exist_ok=True)
            (pkg / "Sources" / "ERideCore" / "Clean.swift").write_text(
                "// No Ninebot or Lingbo or Zeeho or FarDriver dependency here\n"
                "func helper() { for _ in 0..<1 { continue } }\n"
                "public struct Clean {}\n",
                encoding="utf-8",
            )
            self.assertEqual(check_kernel_no_vendor_names(pkg), [])

            (pkg / "Sources" / "ERideCore" / "Bad.swift").write_text(
                'public let vendor = "Ninebot"\n'
                'public let v2 = "Zeeho"\n'
                'public let v3 = "FarDriver"\n'
                'public let v4 = "Yadea"\n'
                'public let v5 = "Niu"\n',
                encoding="utf-8",
            )
            violations = check_kernel_no_vendor_names(pkg)
            self.assertEqual(len(violations), 5)
            joined = "\n".join(violations)
            for token in ("Ninebot", "Zeeho", "FarDriver", "Yadea", "Niu"):
                self.assertIn(token, joined)

    def test_static_guard_catches_data_subscript_in_plugin(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pkg = pathlib.Path(tmp) / "Packages" / "ERideKit"
            for plugin_name in ("PluginControllerLingbo", "PluginBatteryJKBMS", "PluginControllerFarDriver"):
                plugin_dir = pkg / "Sources" / plugin_name
                plugin_dir.mkdir(parents=True, exist_ok=True)

                safe = plugin_dir / "Safe.swift"
                safe.write_text(
                    "import Foundation\nfunc parse(_ data: Data) -> UInt8? {\n  let bytes = [UInt8](data)\n  return bytes.isEmpty ? nil : bytes[0]\n}\n",
                    encoding="utf-8",
                )
            self.assertEqual(check_no_data_subscript_in_plugins(pkg), [])

            (pkg / "Sources" / "PluginControllerLingbo" / "Unsafe.swift").write_text(
                "import Foundation\nfunc bad(_ frame: Data) -> UInt8 {\n  return frame[2]\n}\n"
                "func badBytes(_ bytes: Data) -> UInt8 {\n  return bytes[0]\n}\n",
                encoding="utf-8",
            )
            (pkg / "Sources" / "PluginBatteryJKBMS" / "Unsafe.swift").write_text(
                "import Foundation\nfunc badJK(_ frame: Data) -> UInt8 {\n  return frame[0]\n}\n",
                encoding="utf-8",
            )
            (pkg / "Sources" / "PluginControllerFarDriver" / "Unsafe.swift").write_text(
                "import Foundation\nfunc badFD(_ frame: Data) -> UInt8 {\n  return frame[1]\n}\n",
                encoding="utf-8",
            )
            violations = check_no_data_subscript_in_plugins(pkg)
            self.assertEqual(len(violations), 4)
            joined = "\n".join(violations)
            self.assertIn("frame", joined)
            self.assertIn("bytes", joined)
            self.assertIn("PluginBatteryJKBMS", joined)
            self.assertIn("PluginControllerFarDriver", joined)

    def test_static_guard_catches_send_raw_hex_outside_debug(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            src = pathlib.Path(tmp) / "Sources"
            src.mkdir(parents=True, exist_ok=True)

            good = src / "GoodDebug.swift"
            good.write_text(
                "#if DEBUG\npublic func sendRawHex(_ s: String) {}\n#endif\n",
                encoding="utf-8",
            )
            self.assertEqual(check_send_raw_hex_debug_only([src]), [])

            bad_else = src / "BadElse.swift"
            bad_else.write_text(
                "#if DEBUG\nlet a = 1\n#else\npublic func sendRawHex(_ s: String) {}\n#endif\n",
                encoding="utf-8",
            )
            self.assertEqual(len(check_send_raw_hex_debug_only([src])), 1)

            bad_ios_else = src / "BadIOSElse.swift"
            bad_ios_else.write_text(
                "#if os(iOS)\nlet b = 1\n#else\npublic func sendRawHex(_ s: String) {}\n#endif\n",
                encoding="utf-8",
            )
            self.assertEqual(len(check_send_raw_hex_debug_only([src])), 2)

            bad_top = src / "BadTop.swift"
            bad_top.write_text("func call() { sendRawHex(\"AA\") }\n", encoding="utf-8")
            self.assertEqual(len(check_send_raw_hex_debug_only([src])), 3)

    def test_static_guard_catches_queue_sync_and_crash_ban(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            src = pathlib.Path(tmp) / "Sources"
            src.mkdir(parents=True, exist_ok=True)
            f = src / "Sample.swift"
            f.write_text(
                "func ok() {\n  precondition(true) // arch-guard:allow\n}\n"
                "func bad1() { precondition(false) }\n"
                "func bad2() { let _ = try! JSONDecoder().decode(Int.self, from: Data()) }\n"
                "func bad3() { queue.sync { } }\n",
                encoding="utf-8",
            )
            crash_v = check_no_crash_ban_in_sources([src])
            sync_v = check_no_queue_sync_in_sources([src])
            self.assertEqual(len(crash_v), 2)
            self.assertEqual(len(sync_v), 1)

    def test_xcodebuild_warning_parser(self) -> None:
        clean_out = "Build settings from command line:\n** BUILD SUCCEEDED **\n"
        self.assertEqual(check_xcodebuild_zero_warnings(clean_out), [])

        warn_out = (
            "/Users/x/CockpitThemeRenderer.swift:12:13: warning: immutable value 'fx' was never used\n"
            "/Users/My User/Path/File.swift:4:2: warning: unused result\n"
            "** BUILD SUCCEEDED **\n"
        )
        warnings = check_xcodebuild_zero_warnings(warn_out)
        self.assertEqual(len(warnings), 2)
        self.assertIn("warning:", warnings[0])
        self.assertIn("warning:", warnings[1])

    def test_report_generation_json_and_markdown(self) -> None:
        matrix = load_feature_matrix(FIXTURES_DIR / "feature_matrix.json")
        results = [
            CheckResult("F1_SwiftPM_Topology", ["F1"], "A", True, "ok", 0.1),
            CheckResult("Xcode_iOS_Build_Debug", ["F34"], "C", False, "1 warning", 1.2, ["warn"]),
        ]
        report = build_report(results, matrix, "full", "all")
        self.assertEqual(report["overall_status"], "FAIL")
        self.assertEqual(report["feature_traceability"]["F1"]["status"], "PASS")
        self.assertEqual(report["feature_traceability"]["F34"]["status"], "FAIL")
        self.assertEqual(report["feature_traceability"]["F6"]["status"], "NOT_RUN")
        md = render_markdown_report(report)
        self.assertIn("ERideKitDashBoard E2E Report (FAIL)", md)
        self.assertIn("F1 (SwiftPM Package Topology)", md)

    def test_real_e2e_package_zero_testable_and_manifest_valid(self) -> None:
        pkg_swift = (E2E_ROOT / "Package.swift").read_text(encoding="utf-8")
        self.assertIn("// swift-tools-version: 5.9", pkg_swift)
        self.assertIn(".macOS(.v13)", pkg_swift)
        self.assertIn(".iOS(.v16)", pkg_swift)
        for lib in EXPECTED_LIBS:
            self.assertIn(f'"{lib}"', pkg_swift)
        for t in ("Tier1FeatureCoverageTests", "Tier2BoundaryAndErrorTests", "Tier3PairwiseIntegrationTests", "Tier4RealWorldScenariosTests"):
            self.assertIn(f'"{t}"', pkg_swift)
        self.assertEqual(check_e2e_zero_testable_import(E2E_ROOT), [])

    def test_regression_xcodebuild_warning_parser_linker_clang_and_non_warnings(self) -> None:
        output = (
            "CompileSwift normal arm64 /Users/dev/warning_helper/File.swift\n"
            "/Users/a/Foo.swift:10:5: note: see warning handling in foo.swift\n"
            "note: warning: suppressed diagnostic note\n"
            "ld: warning: directory not found for option '-L/tmp/missing'\n"
            "clang: warning: argument unused during compilation: '-ObjC'\n"
            "xcodebuild: warning: Using the first of multiple matching destinations\n"
            "warning: Run script build phase 'Gen' will be run during every build\n"
            "/Users/a/Foo.swift:10:5: warning: unused variable 'x'\n"
        )
        warnings = check_xcodebuild_zero_warnings(output)
        self.assertEqual(len(warnings), 5, f"Expected 5 warnings, got: {warnings}")
        self.assertTrue(any(w.startswith("ld: warning:") for w in warnings))
        self.assertTrue(any(w.startswith("clang: warning:") for w in warnings))
        self.assertTrue(any(w.startswith("xcodebuild: warning:") for w in warnings))

    def test_regression_send_raw_hex_boolean_expressions(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            src = pathlib.Path(tmp) / "Sources"
            src.mkdir(parents=True, exist_ok=True)

            # Safe in Release (DEBUG=False)
            (src / "SafeAnd.swift").write_text(
                "#if DEBUG && os(iOS)\nfunc sendRawHex(_ s: String) {}\n#endif\n",
                encoding="utf-8",
            )
            (src / "SafeNegElse.swift").write_text(
                "#if !DEBUG\nlet a = 1\n#else\nfunc sendRawHex(_ s: String) {}\n#endif\n",
                encoding="utf-8",
            )
            self.assertEqual(check_send_raw_hex_debug_only([src]), [])

            # Violations (reachable when DEBUG=False)
            (src / "BadOr.swift").write_text(
                "#if os(iOS) || DEBUG\nfunc sendRawHex(_ s: String) {}\n#endif\n",
                encoding="utf-8",
            )
            v1 = check_send_raw_hex_debug_only([src])
            self.assertEqual(len(v1), 1, f"Expected #if os(iOS) || DEBUG to fail, got {v1}")

            (src / "BadNotParen.swift").write_text(
                "#if !(DEBUG)\nfunc sendRawHex(_ s: String) {}\n#endif\n",
                encoding="utf-8",
            )
            v2 = check_send_raw_hex_debug_only([src])
            self.assertEqual(len(v2), 2, f"Expected #if !(DEBUG) to fail, got {v2}")

            (src / "BadOrRelease.swift").write_text(
                "#if DEBUG || RELEASE\nfunc sendRawHex(_ s: String) {}\n#endif\n",
                encoding="utf-8",
            )
            v3 = check_send_raw_hex_debug_only([src])
            self.assertEqual(len(v3), 3, f"Expected #if DEBUG || RELEASE to fail, got {v3}")

            (src / "BadElseIf.swift").write_text(
                "#if DEBUG\nlet ok = 1\n#elseif os(iOS)\nfunc sendRawHex(_ s: String) {}\n#endif\n",
                encoding="utf-8",
            )
            v4 = check_send_raw_hex_debug_only([src])
            self.assertEqual(len(v4), 4, f"Expected #elseif os(iOS) to fail, got {v4}")

    def test_regression_strip_swift_comments_multiline_strings(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            src = pathlib.Path(tmp) / "Sources"
            src.mkdir(parents=True, exist_ok=True)
            sample = (
                'let doc = """\n'
                'has " inside multiline string\n'
                'and escaped \\"\\"\\" quotes\n'
                '"""\n'
                '// sendRawHex("AA")\n'
                '/* nested /* comment with " */ still comment\n'
                '   sendRawHex("BB")\n'
                '*/\n'
                'func ok() {}\n'
            )
            (src / "Multiline.swift").write_text(sample, encoding="utf-8")
            self.assertEqual(check_send_raw_hex_debug_only([src]), [])
            stripped = strip_swift_comments(sample)
            self.assertEqual(len(stripped.splitlines()), len(sample.splitlines()))
            self.assertNotIn("sendRawHex", stripped)

    def test_regression_data_subscript_multiline_stored_optional_and_uint8_slice(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pkg = pathlib.Path(tmp) / "Packages" / "ERideKit"
            plugin_dir = pkg / "Sources" / "PluginControllerLingbo"
            plugin_dir.mkdir(parents=True, exist_ok=True)

            # Safe [UInt8].dropFirst(2) and shadowed local [UInt8]
            (plugin_dir / "SafeSlice.swift").write_text(
                "import Foundation\n"
                "func f(_ raw: [UInt8]) -> UInt8 {\n"
                "    let tail = raw.dropFirst(2)\n"
                "    return tail[2]\n"
                "}\n"
                "struct ShadowSafe {\n"
                "    let payload: Data\n"
                "    func g() -> UInt8 {\n"
                "        let payload = [UInt8](self.payload)\n"
                "        return payload[0]\n"
                "    }\n"
                "}\n",
                encoding="utf-8",
            )
            self.assertEqual(check_no_data_subscript_in_plugins(pkg), [])

            # Multi-line Data param, stored Data property, optional Data? subscript, Data.dropFirst slice
            (plugin_dir / "BadCases.swift").write_text(
                "import Foundation\n"
                "func multi(\n"
                "    _ frame: Data,\n"
                "    flag: Bool\n"
                ") -> UInt8 {\n"
                "    return frame[0]\n"
                "}\n"
                "struct Holder {\n"
                "    let payload: Data\n"
                "    func read() -> UInt8 {\n"
                "        return payload[0]\n"
                "    }\n"
                "}\n"
                "func opt(_ frame: Data?) -> UInt8? {\n"
                "    return frame?[0]\n"
                "}\n"
                "func fDataSlice(_ raw: Foundation.Data) -> UInt8 {\n"
                "    let tail = raw.dropFirst(2)\n"
                "    return tail[2]\n"
                "}\n",
                encoding="utf-8",
            )
            violations = check_no_data_subscript_in_plugins(pkg)
            self.assertEqual(len(violations), 4, f"Expected 4 violations, got {violations}")
            self.assertIn("frame", violations[0])
            self.assertIn("payload", violations[1])
            self.assertIn("frame", violations[2])
            self.assertIn("tail", violations[3])

    def test_regression_queue_sync_multiline(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            src = pathlib.Path(tmp) / "Sources"
            src.mkdir(parents=True, exist_ok=True)
            (src / "MultiSync.swift").write_text(
                "import Foundation\n"
                "func bad1() {\n"
                "    DispatchQueue.main\n"
                "        .sync { }\n"
                "}\n"
                "func bad2(_ workQueue: DispatchQueue) {\n"
                "    workQueue\n"
                "        .sync {\n"
                "            _ = 1\n"
                "        }\n"
                "}\n"
                "func ok() {\n"
                '    let msg = "DispatchQueue.main.sync"\n'
                "    _ = msg\n"
                "}\n",
                encoding="utf-8",
            )
            sync_v = check_no_queue_sync_in_sources([src])
            self.assertEqual(len(sync_v), 2, f"Expected 2 multiline sync violations, got {sync_v}")

    def test_regression_f1_swiftpm_topology_all_targets_and_scratch_path(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pkg = root / "Packages" / "ERideKit"
            (pkg / "Sources" / "CKCP" / "include").mkdir(parents=True, exist_ok=True)
            (pkg / "Sources" / "CKCP" / "include" / "module.modulemap").write_text("module CKCP {}\n", encoding="utf-8")
            (pkg / "Sources" / "CKCP" / "ikcp.c").write_text("int kcp_stub(void) { return 0; }\n", encoding="utf-8")
            (pkg / "Sources" / "CKCP" / "KCP-LICENSE.txt").write_text("MIT\n", encoding="utf-8")
            for lib in EXPECTED_LIBS:
                if lib != "CKCP":
                    d = pkg / "Sources" / lib
                    d.mkdir(parents=True, exist_ok=True)
                    (d / f"{lib}.swift").write_text("public struct Stub {}\n", encoding="utf-8")
            for tt in EXPECTED_TEST_TARGETS:
                td = pkg / "Tests" / tt
                td.mkdir(parents=True, exist_ok=True)
                (td / f"{tt}.swift").write_text("import XCTest\n", encoding="utf-8")

            def write_manifest(core_deps: str) -> None:
                (pkg / "Package.swift").write_text(
                    f"""// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ERideKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "CKCP", targets: ["CKCP"]),
        .library(name: "ERideDomain", targets: ["ERideDomain"]),
        .library(name: "ERideRadio", targets: ["ERideRadio"]),
        .library(name: "ERideCore", targets: ["ERideCore"]),
        .library(name: "ERideRendering", targets: ["ERideRendering"]),
        .library(name: "ERideNavigation", targets: ["ERideNavigation"]),
        .library(name: "ERidePreviewServer", targets: ["ERidePreviewServer"]),
        .library(name: "PluginBatteryANTBMS", targets: ["PluginBatteryANTBMS"]),
        .library(name: "PluginBatteryDalyBMS", targets: ["PluginBatteryDalyBMS"]),
        .library(name: "PluginBatteryJKBMS", targets: ["PluginBatteryJKBMS"]),
        .library(name: "PluginControllerFarDriver", targets: ["PluginControllerFarDriver"]),
        .library(name: "PluginControllerLingbo", targets: ["PluginControllerLingbo"]),
        .library(name: "PluginVehicleNinebot", targets: ["PluginVehicleNinebot"]),
        .library(name: "PluginVehicleM365", targets: ["PluginVehicleM365"]),
        .library(name: "PluginVehicleOpenCAN", targets: ["PluginVehicleOpenCAN"]),
        .library(name: "PluginDisplayNinebot", targets: ["PluginDisplayNinebot"]),
        .library(name: "PluginDisplayZeeho", targets: ["PluginDisplayZeeho"]),
        .library(name: "PluginDisplayOpenCast", targets: ["PluginDisplayOpenCast"]),
    ],
    targets: [
        .target(name: "CKCP", path: "Sources/CKCP", resources: [.copy("KCP-LICENSE.txt")], publicHeadersPath: "include"),
        .target(name: "ERideDomain"),
        .target(name: "ERideRadio", dependencies: ["ERideDomain"]),
        .target(name: "ERideCore", dependencies: {core_deps}),
        .target(name: "ERideRendering", dependencies: ["ERideDomain"]),
        .target(name: "ERideNavigation", dependencies: ["ERideDomain"]),
        .target(name: "ERidePreviewServer", dependencies: ["ERideDomain"]),
        .target(name: "PluginBatteryANTBMS", dependencies: ["ERideDomain"]),
        .target(name: "PluginBatteryDalyBMS", dependencies: ["ERideDomain"]),
        .target(name: "PluginBatteryJKBMS", dependencies: ["ERideDomain"]),
        .target(name: "PluginControllerFarDriver", dependencies: ["ERideDomain"]),
        .target(name: "PluginControllerLingbo", dependencies: ["ERideDomain"]),
        .target(name: "PluginVehicleNinebot", dependencies: ["ERideDomain"]),
        .target(name: "PluginVehicleM365", dependencies: ["ERideDomain"]),
        .target(name: "PluginVehicleOpenCAN", dependencies: ["ERideDomain"]),
        .target(name: "PluginDisplayNinebot", dependencies: ["ERideDomain", "CKCP"]),
        .target(name: "PluginDisplayZeeho", dependencies: ["ERideDomain"]),
        .target(name: "PluginDisplayOpenCast", dependencies: ["ERideDomain"]),
        .testTarget(name: "ERideDomainTests", dependencies: ["ERideDomain"]),
        .testTarget(name: "ERideRadioTests", dependencies: ["ERideRadio", "ERideDomain"]),
        .testTarget(name: "ERideCoreTests", dependencies: ["ERideCore", "ERideDomain"]),
        .testTarget(name: "ERideRenderingTests", dependencies: ["ERideRendering", "ERideDomain"]),
        .testTarget(name: "ERideNavigationTests", dependencies: ["ERideNavigation", "ERideDomain"]),
        .testTarget(name: "ERidePreviewServerTests", dependencies: ["ERidePreviewServer", "ERideDomain"]),
        .testTarget(name: "PluginBatteryANTBMSTests", dependencies: ["PluginBatteryANTBMS", "ERideDomain"]),
        .testTarget(name: "PluginBatteryDalyBMSTests", dependencies: ["PluginBatteryDalyBMS", "ERideDomain"]),
        .testTarget(name: "PluginBatteryJKBMSTests", dependencies: ["PluginBatteryJKBMS", "ERideDomain"]),
        .testTarget(name: "PluginControllerFarDriverTests", dependencies: ["PluginControllerFarDriver", "ERideDomain"]),
        .testTarget(name: "PluginControllerLingboTests", dependencies: ["PluginControllerLingbo", "ERideDomain"]),
        .testTarget(name: "PluginVehicleNinebotTests", dependencies: ["PluginVehicleNinebot", "ERideDomain"]),
        .testTarget(name: "PluginVehicleM365Tests", dependencies: ["PluginVehicleM365", "ERideDomain"]),
        .testTarget(name: "PluginVehicleOpenCANTests", dependencies: ["PluginVehicleOpenCAN", "ERideDomain"]),
        .testTarget(name: "PluginDisplayNinebotTests", dependencies: ["PluginDisplayNinebot", "ERideDomain", "CKCP"]),
        .testTarget(name: "PluginDisplayZeehoTests", dependencies: ["PluginDisplayZeeho", "ERideDomain"]),
        .testTarget(name: "PluginDisplayOpenCastTests", dependencies: ["PluginDisplayOpenCast", "ERideDomain"]),
    ]
)
""",
                    encoding="utf-8",
                )

            write_manifest('["ERideDomain"]')
            ok_res = check_f1_swiftpm_topology(root)
            self.assertTrue(ok_res.passed, f"Expected valid topology to pass, got: {ok_res.violations}")
            self.assertFalse((pkg / ".build").exists(), "dump-package must use --scratch-path and not create .build")

            write_manifest('["ERideDomain", "PluginVehicleNinebot"]')
            bad_res = check_f1_swiftpm_topology(root)
            self.assertFalse(bad_res.passed, "Expected ERideCore -> PluginVehicleNinebot dependency to fail")
            self.assertTrue(any("ERideCore" in v for v in bad_res.violations), f"Expected ERideCore in violations: {bad_res.violations}")

    def test_regression_f34_to_f38_privacy_and_ui_completeness(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            app = root / "App"
            app.mkdir(parents=True, exist_ok=True)
            plist_data = {
                "CFBundleDisplayName": "ERideDash",
                "UIBackgroundModes": ["audio", "location", "bluetooth-central"],
                "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
                "NSBluetoothAlwaysUsageDescription": "",
                "NSLocalNetworkUsageDescription": "Local network preview",
                "NSLocationWhenInUseUsageDescription": "GPS fallback speed",
            }
            (app / "Info.plist").write_bytes(plistlib.dumps(plist_data))
            res = check_f34_to_f38_app_shell(root)
            self.assertFalse(res.passed)
            self.assertTrue(any("NSBluetoothAlwaysUsageDescription" in v for v in res.violations))
            self.assertTrue(any("UI/MainDashboardView.swift" in v for v in res.violations))

    def test_regression_slot1_opencan_ordering_check(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            comp = root / "App" / "Composition"
            comp.mkdir(parents=True, exist_ok=True)
            (comp / "PluginRegistry.swift").write_text(
                """enum PluginRegistry {
    static let allDescriptors: [PluginSettingsDescriptor] = [
        NinebotTelemetrySession.settingsDescriptor,
        OpenCANVehicleHeadPlugin.settingsDescriptor,
        M365VehicleHeadPlugin.settingsDescriptor,
    ]
    static func descriptors(for slot: PluginSlotKind) -> [PluginSettingsDescriptor] {
        let rank: (String) -> Int = { pluginID in
            switch pluginID {
            case NinebotTelemetrySession.pluginID: return 0
            case M365VehicleHeadPlugin.pluginID: return 1
            case OpenCANVehicleHeadPlugin.pluginID: return 1
            default: return 1
            }
        }
        return []
    }
}
""",
                encoding="utf-8",
            )
            res = check_f34_to_f38_app_shell(root)
            self.assertFalse(res.passed)
            self.assertTrue(any("Ninebot -> M365 -> OpenCAN last" in v for v in res.violations))
            self.assertTrue(any("OpenCAN strictly last" in v for v in res.violations))

    def test_regression_r3_data_subscript_comma_bindings_and_conditions(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pkg = pathlib.Path(tmp) / "Packages" / "ERideKit"
            plugin_dir = pkg / "Sources" / "PluginControllerLingbo"
            plugin_dir.mkdir(parents=True, exist_ok=True)

            (plugin_dir / "SafeComma.swift").write_text(
                "import Foundation\n"
                "func safeMulti(_ frame: Data) -> UInt8 {\n"
                "    let a: Data = frame, b: [UInt8] = [UInt8](frame)\n"
                "    return b[0]\n"
                "}\n"
                "func safeGuard(_ frame: Data?) -> UInt8 {\n"
                "    guard let f = frame else { return 0 }\n"
                "    let bytes = [UInt8](f)\n"
                "    if bytes.count > 0 { return bytes[0] }\n"
                "    return 0\n"
                "}\n",
                encoding="utf-8",
            )
            self.assertEqual(check_no_data_subscript_in_plugins(pkg), [])

            (plugin_dir / "BadComma.swift").write_text(
                "import Foundation\n"
                "func fIf(_ frame: Data?) -> UInt8? {\n"
                "    if let bytes = frame, bytes.count > 0 { return bytes[0] }\n"
                "    return nil\n"
                "}\n"
                "func fGuard(_ frame: Data?) -> UInt8 {\n"
                "    guard let bytes = frame, bytes.count > 0 else { return 0 }\n"
                "    return bytes[0]\n"
                "}\n"
                "func fGuardMulti(_ frame: Data?) -> UInt8 {\n"
                "    guard let bytes = frame,\n"
                "          bytes.count > 0 else { return 0 }\n"
                "    return bytes[0]\n"
                "}\n"
                "func fMultiDecl(_ frame: Data) -> UInt8 {\n"
                "    let a: Data = frame, b: Data = frame; return b[0]\n"
                "}\n",
                encoding="utf-8",
            )
            violations = check_no_data_subscript_in_plugins(pkg)
            self.assertEqual(len(violations), 4, f"Expected 4 violations, got {violations}")
            self.assertIn("bytes", violations[0])
            self.assertIn("bytes", violations[1])
            self.assertIn("bytes", violations[2])
            self.assertIn("b", violations[3])

    def test_regression_r3_data_subscript_chained_slices_nested_parens_and_multiline(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pkg = pathlib.Path(tmp) / "Packages" / "ERideKit"
            plugin_dir = pkg / "Sources" / "PluginVehicleNinebot"
            plugin_dir.mkdir(parents=True, exist_ok=True)

            (plugin_dir / "SafeChained.swift").write_text(
                "import Foundation\n"
                "func safeArr(_ raw: [UInt8]) -> UInt8 {\n"
                "    return raw.dropFirst(2).prefix(2)[0]\n"
                "}\n"
                "func safeLiteral(_ frame: Data) -> [Int] {\n"
                "    let _ = frame\n"
                "    return [0]\n"
                "}\n"
                "func safeTypeChain() -> UInt8 {\n"
                "    return [UInt8].dropFirst(2).prefix(2)[0]\n"
                "}\n",
                encoding="utf-8",
            )
            self.assertEqual(check_no_data_subscript_in_plugins(pkg), [])

            (plugin_dir / "BadChained.swift").write_text(
                "import Foundation\n"
                "func fChain(_ frame: Data) -> UInt8 {\n"
                "    return frame.dropFirst(2).prefix(4)[0]\n"
                "}\n"
                "func fNested(_ frame: Data) -> UInt8 {\n"
                "    return frame.dropFirst(Int(2))[0]\n"
                "}\n"
                "func fMultiLine(_ frame: Data) -> UInt8 {\n"
                "    return frame\n"
                "        [0]\n"
                "}\n",
                encoding="utf-8",
            )
            violations = check_no_data_subscript_in_plugins(pkg)
            self.assertEqual(len(violations), 3, f"Expected 3 violations, got {violations}")

    def test_regression_r3_swift_data_type_modifiers(self) -> None:
        self.assertTrue(_is_swift_data_type("@Sendable Data"))
        self.assertTrue(_is_swift_data_type("@escaping Data?"))
        self.assertTrue(_is_swift_data_type("@autoclosure Data!"))
        self.assertTrue(_is_swift_data_type("borrowing Data"))
        self.assertTrue(_is_swift_data_type("consuming Foundation.Data"))
        self.assertTrue(_is_swift_data_type("sending Data.SubSequence?"))
        self.assertFalse(_is_swift_data_type("@escaping (Data) -> Void"))
        self.assertFalse(_is_swift_data_type("@Sendable (Data) -> Void"))

        with tempfile.TemporaryDirectory() as tmp:
            pkg = pathlib.Path(tmp) / "Packages" / "ERideKit"
            plugin_dir = pkg / "Sources" / "PluginDisplayNinebot"
            plugin_dir.mkdir(parents=True, exist_ok=True)
            (plugin_dir / "Modifiers.swift").write_text(
                "import Foundation\n"
                "func f1(_ frame: @Sendable Data) -> UInt8 { return frame[0] }\n"
                "func f2(_ frame: borrowing Data) -> UInt8 { return frame[0] }\n"
                "func f3(_ cb: @escaping (Data) -> Void, _ arr: [Int]) -> Int { return arr[0] }\n",
                encoding="utf-8",
            )
            violations = check_no_data_subscript_in_plugins(pkg)
            self.assertEqual(len(violations), 2, f"Expected 2 violations, got {violations}")

    def test_regression_r3_send_raw_hex_string_if_and_multiline_cond(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            src = pathlib.Path(tmp) / "Sources"
            src.mkdir(parents=True, exist_ok=True)

            (src / "SafeMultiline.swift").write_text(
                "#if DEBUG &&\n"
                "    os(iOS)\n"
                "func sendRawHex(_ s: String) {}\n"
                "#endif\n"
                "#if DEBUG \\\n"
                "    && os(macOS)\n"
                "func sendRawHex2() { sendRawHex(\"00\") }\n"
                "#endif\n",
                encoding="utf-8",
            )
            self.assertEqual(check_send_raw_hex_debug_only([src]), [])

            (src / "StringSpoof.swift").write_text(
                'let doc = """\n'
                "#if DEBUG\n"
                '"""\n'
                "func sendRawHex(_ s: String) {}\n",
                encoding="utf-8",
            )
            v1 = check_send_raw_hex_debug_only([src])
            self.assertEqual(len(v1), 1, f"Expected string-literal #if DEBUG not to hide sendRawHex, got {v1}")

            (src / "BadMultilineOr.swift").write_text(
                "#if os(iOS) ||\n"
                "    DEBUG\n"
                "func sendRawHex(_ s: String) {}\n"
                "#endif\n",
                encoding="utf-8",
            )
            v2 = check_send_raw_hex_debug_only([src])
            self.assertEqual(len(v2), 2, f"Expected multi-line OR to fail, got {v2}")

    def test_regression_r3_low_edge_cases_queue_sync_imports_and_xcode_warnings(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            core_dir = root / "Packages" / "ERideKit" / "Sources" / "ERideCore"
            core_dir.mkdir(parents=True, exist_ok=True)
            (core_dir / "BadImportsAndSync.swift").write_text(
                "@_exported import UIKit\n"
                "@testable import SwiftUI\n"
                "import struct CoreBluetooth.CBUUID\n"
                'func nestedSync() { DispatchQueue(label: "a", target: DispatchQueue.global()).sync { } }\n',
                encoding="utf-8",
            )
            imp_v = check_core_domain_no_ui_ble(root)
            self.assertEqual(len(imp_v), 3, f"Expected 3 import violations, got {imp_v}")
            sync_v = check_no_queue_sync_in_sources([core_dir])
            self.assertEqual(len(sync_v), 1, f"Expected 1 nested DispatchQueue.sync violation, got {sync_v}")

        warnings = check_xcodebuild_zero_warnings(
            "/Users/My User/Package.swift: warning: deprecated manifest\n"
            "/Users/a/Foo.swift:10:5: note: warning: suppressed\n"
            "CompileSwift normal arm64 /Users/dev/warning_helper/File.swift\n"
            "error: warning: treated as error\n"
        )
        self.assertEqual(warnings, ["/Users/My User/Package.swift: warning: deprecated manifest"])

    def test_per_tier_feature_traceability_mapping(self) -> None:
        matrix = load_feature_matrix(FIXTURES_DIR / "feature_matrix.json")

        # Tier 1 swift mode: 36 Phase 1 + 20 A9 + 40 A8 = 96 Channel B tests (NOT F1..F5 or F34..F38 or F43)
        t1_res = [CheckResult("SwiftPM_E2E_Tier_1", swift_features_for_tier("1", matrix), "B", True, "ok", 1.0)]
        r1 = build_report(t1_res, matrix, "swift", "1")
        self.assertEqual(r1["summary"]["executed_matrix_tests"], 96)
        self.assertEqual(r1["feature_traceability"]["F1"]["status"], "NOT_RUN")
        self.assertEqual(r1["feature_traceability"]["F12"]["status"], "PASS")
        self.assertEqual(r1["feature_traceability"]["F30"]["tests"], ["E2E_T1_A7_05_HTTPPreviewServerTokenFlowAndMJPEG"])
        self.assertEqual(r1["feature_traceability"]["F34"]["status"], "NOT_RUN")
        self.assertEqual(r1["feature_traceability"]["F39"]["status"], "PASS")
        self.assertEqual(r1["feature_traceability"]["F43"]["status"], "NOT_RUN")
        self.assertEqual(r1["feature_traceability"]["F51"]["status"], "PASS")

        # Tier 3 swift mode: 18 Phase 1 + 22 Phase 2 = 40 tests (exercises F1 via E2E_T3_01 and F43 via E2E_T3_40; skips F12)
        t3_res = [CheckResult("SwiftPM_E2E_Tier_3", swift_features_for_tier("3", matrix), "B", True, "ok", 1.0)]
        r3 = build_report(t3_res, matrix, "swift", "3")
        self.assertEqual(r3["summary"]["executed_matrix_tests"], 40)
        self.assertEqual(r3["feature_traceability"]["F1"]["status"], "PASS")
        self.assertIn("E2E_T3_01_NinebotHead_LingboCtrl_5inDisplay_MixedPercentAndVoltage_AutoRide", r3["feature_traceability"]["F1"]["tests"])
        self.assertEqual(r3["feature_traceability"]["F43"]["status"], "PASS")
        self.assertIn("E2E_T3_40_Phase2FullToolchain_ArchGuard_XcodeGen_ZeroTestableImport", r3["feature_traceability"]["F43"]["tests"])
        self.assertEqual(r3["feature_traceability"]["F12"]["status"], "NOT_RUN")
        self.assertEqual(r3["feature_traceability"]["F12"]["tests"], [])

        # Tier 4 swift mode: 10 Phase 1 + 7 Phase 2 + E2E_T4_18 (A+B+C) = 17 tests
        t4_res = [CheckResult("SwiftPM_E2E_Tier_4", swift_features_for_tier("4", matrix), "B", True, "ok", 1.0)]
        r4 = build_report(t4_res, matrix, "swift", "4")
        self.assertEqual(r4["summary"]["executed_matrix_tests"], 17)
        self.assertIn("E2E_T4_18_Phase2FullReleaseComplianceAndCleanRoomGate", r4["feature_traceability"]["F43"]["tests"])

        # All-tier swift mode: maps all 251 Channel B tests including F1, F2/F3/F43 (via E2E_T3_40 B+A and E2E_T4_18 A+B+C), F6..F33, F39..F51
        all_res = [CheckResult("SwiftPM_E2E_Tier_all", swift_features_for_tier("all", matrix), "B", True, "ok", 2.0)]
        r_all = build_report(all_res, matrix, "swift", "all")
        self.assertEqual(r_all["summary"]["executed_matrix_tests"], 251)
        for fid in ("F1", "F2", "F3", "F43"):
            self.assertEqual(r_all["feature_traceability"][fid]["status"], "PASS")
        for i in range(6, 34):
            self.assertEqual(r_all["feature_traceability"][f"F{i}"]["status"], "PASS")
            self.assertTrue(r_all["feature_traceability"][f"F{i}"]["tests"])
        for i in range(39, 52):
            self.assertEqual(r_all["feature_traceability"][f"F{i}"]["status"], "PASS")
            self.assertTrue(r_all["feature_traceability"][f"F{i}"]["tests"])
        for fid in ("F4", "F5", "F34", "F35", "F36", "F37", "F38"):
            self.assertEqual(r_all["feature_traceability"][fid]["status"], "NOT_RUN")

        # Failure propagation on Tier 2
        t2_fail = [CheckResult("SwiftPM_E2E_Tier_2", swift_features_for_tier("2", matrix), "B", False, "fail", 0.5, ["boom"])]
        r2_fail = build_report(t2_fail, matrix, "swift", "2")
        self.assertEqual(r2_fail["summary"]["executed_matrix_tests"], 98)
        self.assertEqual(r2_fail["feature_traceability"]["F9"]["status"], "FAIL")
        self.assertEqual(r2_fail["feature_traceability"]["F44"]["status"], "FAIL")
        self.assertEqual(r2_fail["feature_traceability"]["F1"]["status"], "NOT_RUN")

    def test_t2_a1_tool_negative_gates_harness(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)

            # 1. Missing tools fail cleanly
            missing_res = check_t2_a1_tool_negative_gates(root)
            self.assertFalse(missing_res.passed)
            self.assertTrue(any("arch_guard.py" in v for v in missing_res.violations))
            self.assertTrue(any("generate_project.py" in v for v in missing_res.violations))

            # 2. Synthetic Phase 1 + Phase 2 repo + tools catching all 9 negative gates (E2E_T2_A1_01..05, E2E_T2_F43_01..05)
            tools_dir = root / "Tools"
            tools_dir.mkdir(parents=True, exist_ok=True)
            pkg = root / "Packages" / "ERideKit"
            (pkg / "Sources" / "CKCP" / "include").mkdir(parents=True, exist_ok=True)
            (pkg / "Sources" / "CKCP" / "include" / "module.modulemap").write_text("module CKCP {}\n", encoding="utf-8")
            (pkg / "Sources" / "CKCP" / "ikcp.c").write_text("int kcp_stub(void) { return 0; }\n", encoding="utf-8")
            (pkg / "Sources" / "CKCP" / "KCP-LICENSE.txt").write_text("MIT\n", encoding="utf-8")
            for lib in EXPECTED_LIBS:
                if lib != "CKCP":
                    d = pkg / "Sources" / lib
                    d.mkdir(parents=True, exist_ok=True)
                    (d / f"{lib}.swift").write_text("public struct Stub {}\n", encoding="utf-8")
            for tt in EXPECTED_TEST_TARGETS:
                td = pkg / "Tests" / tt
                td.mkdir(parents=True, exist_ok=True)
                (td / f"{tt}.swift").write_text("import XCTest\n", encoding="utf-8")

            (pkg / "Package.swift").write_text(
                """// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ERideKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "CKCP", targets: ["CKCP"]),
        .library(name: "ERideDomain", targets: ["ERideDomain"]),
        .library(name: "ERideRadio", targets: ["ERideRadio"]),
        .library(name: "ERideCore", targets: ["ERideCore"]),
        .library(name: "ERideRendering", targets: ["ERideRendering"]),
        .library(name: "ERideNavigation", targets: ["ERideNavigation"]),
        .library(name: "ERidePreviewServer", targets: ["ERidePreviewServer"]),
        .library(name: "PluginBatteryANTBMS", targets: ["PluginBatteryANTBMS"]),
        .library(name: "PluginBatteryDalyBMS", targets: ["PluginBatteryDalyBMS"]),
        .library(name: "PluginBatteryJKBMS", targets: ["PluginBatteryJKBMS"]),
        .library(name: "PluginControllerFarDriver", targets: ["PluginControllerFarDriver"]),
        .library(name: "PluginControllerLingbo", targets: ["PluginControllerLingbo"]),
        .library(name: "PluginVehicleNinebot", targets: ["PluginVehicleNinebot"]),
        .library(name: "PluginVehicleM365", targets: ["PluginVehicleM365"]),
        .library(name: "PluginVehicleOpenCAN", targets: ["PluginVehicleOpenCAN"]),
        .library(name: "PluginDisplayNinebot", targets: ["PluginDisplayNinebot"]),
        .library(name: "PluginDisplayZeeho", targets: ["PluginDisplayZeeho"]),
        .library(name: "PluginDisplayOpenCast", targets: ["PluginDisplayOpenCast"]),
    ],
    targets: [
        .target(name: "CKCP", path: "Sources/CKCP", resources: [.copy("KCP-LICENSE.txt")], publicHeadersPath: "include"),
        .target(name: "ERideDomain"),
        .target(name: "ERideRadio", dependencies: ["ERideDomain"]),
        .target(name: "ERideCore", dependencies: ["ERideDomain"]),
        .target(name: "ERideRendering", dependencies: ["ERideDomain"]),
        .target(name: "ERideNavigation", dependencies: ["ERideDomain"]),
        .target(name: "ERidePreviewServer", dependencies: ["ERideDomain"]),
        .target(name: "PluginBatteryANTBMS", dependencies: ["ERideDomain"]),
        .target(name: "PluginBatteryDalyBMS", dependencies: ["ERideDomain"]),
        .target(name: "PluginBatteryJKBMS", dependencies: ["ERideDomain"]),
        .target(name: "PluginControllerFarDriver", dependencies: ["ERideDomain"]),
        .target(name: "PluginControllerLingbo", dependencies: ["ERideDomain"]),
        .target(name: "PluginVehicleNinebot", dependencies: ["ERideDomain"]),
        .target(name: "PluginVehicleM365", dependencies: ["ERideDomain"]),
        .target(name: "PluginVehicleOpenCAN", dependencies: ["ERideDomain"]),
        .target(name: "PluginDisplayNinebot", dependencies: ["ERideDomain", "CKCP"]),
        .target(name: "PluginDisplayZeeho", dependencies: ["ERideDomain"]),
        .target(name: "PluginDisplayOpenCast", dependencies: ["ERideDomain"]),
        .testTarget(name: "ERideDomainTests", dependencies: ["ERideDomain"]),
        .testTarget(name: "ERideRadioTests", dependencies: ["ERideRadio", "ERideDomain"]),
        .testTarget(name: "ERideCoreTests", dependencies: ["ERideCore", "ERideDomain"]),
        .testTarget(name: "ERideRenderingTests", dependencies: ["ERideRendering", "ERideDomain"]),
        .testTarget(name: "ERideNavigationTests", dependencies: ["ERideNavigation", "ERideDomain"]),
        .testTarget(name: "ERidePreviewServerTests", dependencies: ["ERidePreviewServer", "ERideDomain"]),
        .testTarget(name: "PluginBatteryANTBMSTests", dependencies: ["PluginBatteryANTBMS", "ERideDomain"]),
        .testTarget(name: "PluginBatteryDalyBMSTests", dependencies: ["PluginBatteryDalyBMS", "ERideDomain"]),
        .testTarget(name: "PluginBatteryJKBMSTests", dependencies: ["PluginBatteryJKBMS", "ERideDomain"]),
        .testTarget(name: "PluginControllerFarDriverTests", dependencies: ["PluginControllerFarDriver", "ERideDomain"]),
        .testTarget(name: "PluginControllerLingboTests", dependencies: ["PluginControllerLingbo", "ERideDomain"]),
        .testTarget(name: "PluginVehicleNinebotTests", dependencies: ["PluginVehicleNinebot", "ERideDomain"]),
        .testTarget(name: "PluginVehicleM365Tests", dependencies: ["PluginVehicleM365", "ERideDomain"]),
        .testTarget(name: "PluginVehicleOpenCANTests", dependencies: ["PluginVehicleOpenCAN", "ERideDomain"]),
        .testTarget(name: "PluginDisplayNinebotTests", dependencies: ["PluginDisplayNinebot", "ERideDomain", "CKCP"]),
        .testTarget(name: "PluginDisplayZeehoTests", dependencies: ["PluginDisplayZeeho", "ERideDomain"]),
        .testTarget(name: "PluginDisplayOpenCastTests", dependencies: ["PluginDisplayOpenCast", "ERideDomain"]),
    ]
)
""",
                encoding="utf-8",
            )

            (root / "App").mkdir(parents=True, exist_ok=True)
            pbx_dir = root / "ERideKitDashBoard.xcodeproj"
            pbx_dir.mkdir(parents=True, exist_ok=True)

            expected_pbx = '// !$*UTF8*$!\n{\n\tbuildSettings = { DEVELOPMENT_TEAM = ""; };\n}\n'
            (pbx_dir / "project.pbxproj").write_text(expected_pbx, encoding="utf-8")

            (tools_dir / "generate_project.py").write_text(
                "import pathlib, sys\n"
                "ROOT = pathlib.Path(__file__).resolve().parents[1]\n"
                "ERIDEKIT_PRODUCTS = ['PluginDisplayZeeho']\n"
                "EXPECTED = " + repr(expected_pbx) + "\n"
                "pbx = (ROOT / 'ERideKitDashBoard.xcodeproj' / 'project.pbxproj').read_text(encoding='utf-8')\n"
                "if '--check' in sys.argv:\n"
                "    sys.exit(0 if (pbx == EXPECTED and 'PluginDisplayZeeho' in ERIDEKIT_PRODUCTS) else 1)\n",
                encoding="utf-8",
            )
            (tools_dir / "arch_guard.py").write_text(
                "import pathlib, re, sys\n"
                "ROOT = pathlib.Path(__file__).resolve().parents[1]\n"
                'NO_UI_MODULES = [\n'
                '    "PluginVehicleM365", "PluginVehicleOpenCAN",\n'
                '    "PluginDisplayZeeho", "PluginDisplayOpenCast",\n'
                '    "PluginControllerFarDriver",\n'
                '    "PluginBatteryJKBMS", "PluginBatteryANTBMS", "PluginBatteryDalyBMS",\n'
                ']\n'
                "pbx = (ROOT / 'ERideKitDashBoard.xcodeproj' / 'project.pbxproj').read_text(encoding='utf-8')\n"
                "if re.search(r'DEVELOPMENT_TEAM\\s*=\\s*\"[^\"]+\"', pbx):\n"
                "    sys.exit(1)\n"
                "core = ROOT / 'Packages' / 'ERideKit' / 'Sources' / 'ERideCore'\n"
                "for p in core.rglob('*.swift'):\n"
                "    low = p.read_text(encoding='utf-8').lower()\n"
                "    if any(tok in low for tok in ('ninebot', 'zeeho', 'fardriver', 'yadea', 'niu')):\n"
                "        sys.exit(1)\n"
                "for plugin_dir in (ROOT / 'Packages' / 'ERideKit' / 'Sources').glob('Plugin*'):\n"
                "    for p in plugin_dir.rglob('*.swift'):\n"
                "        txt = p.read_text(encoding='utf-8')\n"
                "        if 'frame[0]' in txt:\n"
                "            sys.exit(1)\n"
                "        if 'CBCentralManager' in txt:\n"
                "            sys.exit(1)\n"
                "        if plugin_dir.name in NO_UI_MODULES and 'import UIKit' in txt:\n"
                "            sys.exit(1)\n"
                "ninebot = ROOT / 'Packages' / 'ERideKit' / 'Sources' / 'PluginVehicleNinebot'\n"
                "for p in ninebot.rglob('*.swift'):\n"
                "    txt = p.read_text(encoding='utf-8')\n"
                "    if 'sendRawHex' in txt and '#if DEBUG' not in txt:\n"
                "        sys.exit(1)\n"
                "sys.exit(0)\n",
                encoding="utf-8",
            )

            pass_res = check_t2_a1_tool_negative_gates(root)
            self.assertTrue(pass_res.passed, f"Expected synthetic negative gates to pass, got: {pass_res.violations}")

            # 3. No-op stub tools that ignore violations must fail both Phase 1 and Phase 2 negative gates
            (tools_dir / "arch_guard.py").write_text("import sys\nsys.exit(0)\n", encoding="utf-8")
            (tools_dir / "generate_project.py").write_text("import sys\nsys.exit(0)\n", encoding="utf-8")
            fail_res = check_t2_a1_tool_negative_gates(root)
            self.assertFalse(fail_res.passed)
            for gate_id in (
                "E2E_T2_A1_01",
                "E2E_T2_A1_02",
                "E2E_T2_A1_03",
                "E2E_T2_A1_05",
                "E2E_T2_F43_01",
                "E2E_T2_F43_02",
                "E2E_T2_F43_03",
                "E2E_T2_F43_04",
                "E2E_T2_F43_05",
            ):
                self.assertTrue(any(gate_id in v for v in fail_res.violations), f"Missing {gate_id} in {fail_res.violations}")

    def test_xcconfig_parser_and_pbx_group_path_resolution(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            cfg_dir = root / "Config"
            cfg_dir.mkdir(parents=True, exist_ok=True)
            (cfg_dir / "Local.xcconfig").write_text(
                "PRODUCT_BUNDLE_IDENTIFIER = com.local.should.be.skipped\n"
                "DEVELOPMENT_TEAM = SKIPME1234\n",
                encoding="utf-8",
            )
            (cfg_dir / "Sub.xcconfig").write_text(
                'OTHER_FLAGS = $(inherited) -ObjC // trailing comment\n'
                'QUOTED_VAL = "a//b" // trailing\n'
                '#include "CycleA.xcconfig"\n',
                encoding="utf-8",
            )
            (cfg_dir / "CycleA.xcconfig").write_text(
                "CYCLE_KEY = from_a\n#include \"Sub.xcconfig\"\n",
                encoding="utf-8",
            )
            base_cfg = cfg_dir / "Base.xcconfig"
            base_cfg.write_text(
                "// header comment\n"
                "OTHER_FLAGS = -all_load\n"
                '#include "Sub.xcconfig"\n'
                '#include? "Local.xcconfig"\n'
                'PRODUCT_BUNDLE_IDENTIFIER = "com.eridekit.dashboard"\n',
                encoding="utf-8",
            )

            parsed = _parse_xcconfig_file(base_cfg)
            self.assertEqual(parsed.get("PRODUCT_BUNDLE_IDENTIFIER"), "com.eridekit.dashboard")
            self.assertEqual(parsed.get("OTHER_FLAGS"), "-all_load -ObjC")
            self.assertEqual(parsed.get("QUOTED_VAL"), "a//b")
            self.assertEqual(parsed.get("CYCLE_KEY"), "from_a")
            self.assertNotIn("DEVELOPMENT_TEAM", parsed)

            objs = {
                "MAIN": {"isa": "PBXGroup", "children": ["CFG_GRP"], "sourceTree": "<group>"},
                "CFG_GRP": {"isa": "PBXGroup", "name": "Config", "path": "Config", "children": ["BASE_REF"], "sourceTree": "<group>"},
                "BASE_REF": {"isa": "PBXFileReference", "path": "Base.xcconfig", "sourceTree": "<group>"},
                "CYC_1": {"isa": "PBXGroup", "children": ["CYC_2", "CYC_REF"], "sourceTree": "<group>"},
                "CYC_2": {"isa": "PBXGroup", "children": ["CYC_1"], "sourceTree": "<group>"},
                "CYC_REF": {"isa": "PBXFileReference", "path": "Base.xcconfig", "sourceTree": "<group>"},
            }
            self.assertEqual(_resolve_pbx_file_ref_path(objs, "BASE_REF", root), root / "Config" / "Base.xcconfig")
            self.assertEqual(_resolve_pbx_file_ref_path(objs, "CYC_REF", root), root / "Base.xcconfig")

    def test_f2_xcode_project_xcconfig_resolution_and_negative_mutations(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            tools_dir = root / "Tools"
            cfg_dir = root / "Config"
            xcodeproj = root / "ERideKitDashBoard.xcodeproj"
            schemes_dir = xcodeproj / "xcshareddata" / "xcschemes"
            tools_dir.mkdir(parents=True, exist_ok=True)
            cfg_dir.mkdir(parents=True, exist_ok=True)
            schemes_dir.mkdir(parents=True, exist_ok=True)

            (tools_dir / "generate_project.py").write_text(
                "import sys\n"
                "if '--check' in sys.argv:\n"
                "    sys.exit(0)\n",
                encoding="utf-8",
            )
            (schemes_dir / "ERideKitDashBoard.xcscheme").write_text("<Scheme version=\"1.3\"/>\n", encoding="utf-8")

            def make_pbxproj(release_extra: str = "") -> str:
                return (
                    "// !$*UTF8*$!\n"
                    "{\n"
                    "\tarchiveVersion = 1;\n"
                    "\tclasses = {\n\t};\n"
                    "\tobjectVersion = 56;\n"
                    "\tobjects = {\n"
                    "\t\tB821EC44DACF145E49CA6B56 = { isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = \"Config/Base.xcconfig\"; sourceTree = \"<group>\"; };\n"
                    "\t\tE1926AAF2E3FDBC53F59E6CF = { isa = XCLocalSwiftPackageReference; relativePath = \"Packages/ERideKit\"; };\n"
                    "\t\tD35BDCF6803CCB1A9C4483A8 = { isa = PBXGroup; name = Config; children = (B821EC44DACF145E49CA6B56); sourceTree = \"<group>\"; };\n"
                    "\t\tADCF10F76EBF2A74473E9DC4 = { isa = PBXGroup; children = (D35BDCF6803CCB1A9C4483A8); sourceTree = \"<group>\"; };\n"
                    "\t\t967DE5DAE8F9C3546488D3FD = { isa = XCBuildConfiguration; baseConfigurationReference = B821EC44DACF145E49CA6B56; buildSettings = { PRODUCT_NAME = \"$(TARGET_NAME)\"; }; name = Debug; };\n"
                    f"\t\t70A5F3AAC43D0790B57ED51A = {{ isa = XCBuildConfiguration; baseConfigurationReference = B821EC44DACF145E49CA6B56; buildSettings = {{ PRODUCT_NAME = \"$(TARGET_NAME)\"; {release_extra}}}; name = Release; }};\n"
                    "\t\t23746EFE221170E24101FE05 = { isa = XCConfigurationList; buildConfigurations = (967DE5DAE8F9C3546488D3FD, 70A5F3AAC43D0790B57ED51A); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };\n"
                    "\t\t29C7B681C8D62CBAC94D51C0 = { isa = PBXNativeTarget; buildConfigurationList = 23746EFE221170E24101FE05; buildPhases = (); buildRules = (); dependencies = (); name = ERideKitDashBoard; productName = ERideKitDashBoard; productType = \"com.apple.product-type.application\"; };\n"
                    "\t\tB25CF16007ABAFF9D21D5A6C = { isa = PBXProject; buildConfigurationList = 23746EFE221170E24101FE05; mainGroup = ADCF10F76EBF2A74473E9DC4; packageReferences = (E1926AAF2E3FDBC53F59E6CF); targets = (29C7B681C8D62CBAC94D51C0); };\n"
                    "\t};\n"
                    "\trootObject = B25CF16007ABAFF9D21D5A6C;\n"
                    "}\n"
                )

            (xcodeproj / "project.pbxproj").write_text(make_pbxproj(), encoding="utf-8")
            base_xcconfig = cfg_dir / "Base.xcconfig"
            base_xcconfig.write_text(
                "CODE_SIGN_STYLE = Automatic\n"
                "PRODUCT_BUNDLE_IDENTIFIER = com.eridekit.dashboard\n"
                '#include? "Local.xcconfig"\n',
                encoding="utf-8",
            )
            # Synthetic Local.xcconfig override must NOT break F2 baseline verification
            (cfg_dir / "Local.xcconfig").write_text(
                "DEVELOPMENT_TEAM = LOCAL99999\n"
                "PRODUCT_BUNDLE_IDENTIFIER = com.developer.local.override\n",
                encoding="utf-8",
            )

            pass_res = check_f2_xcode_project(root)
            self.assertTrue(pass_res.passed, f"Expected F2 with Base.xcconfig + Local.xcconfig override to pass, got: {pass_res.violations}")

            # Negative 1: Wrong PRODUCT_BUNDLE_IDENTIFIER in Base.xcconfig
            base_xcconfig.write_text(
                "CODE_SIGN_STYLE = Automatic\n"
                "PRODUCT_BUNDLE_IDENTIFIER = com.wrong.bundle\n"
                '#include? "Local.xcconfig"\n',
                encoding="utf-8",
            )
            wrong_id_res = check_f2_xcode_project(root)
            self.assertFalse(wrong_id_res.passed)
            self.assertTrue(any("PRODUCT_BUNDLE_IDENTIFIER" in v for v in wrong_id_res.violations), wrong_id_res.violations)

            # Negative 2: Missing PRODUCT_BUNDLE_IDENTIFIER in Base.xcconfig
            base_xcconfig.write_text(
                "CODE_SIGN_STYLE = Automatic\n"
                '#include? "Local.xcconfig"\n',
                encoding="utf-8",
            )
            missing_id_res = check_f2_xcode_project(root)
            self.assertFalse(missing_id_res.passed)
            self.assertTrue(any("PRODUCT_BUNDLE_IDENTIFIER" in v for v in missing_id_res.violations), missing_id_res.violations)

            # Negative 3: Hardcoded DEVELOPMENT_TEAM in Base.xcconfig
            base_xcconfig.write_text(
                "CODE_SIGN_STYLE = Automatic\n"
                "PRODUCT_BUNDLE_IDENTIFIER = com.eridekit.dashboard\n"
                "DEVELOPMENT_TEAM = ABCDE12345\n"
                '#include? "Local.xcconfig"\n',
                encoding="utf-8",
            )
            team_res = check_f2_xcode_project(root)
            self.assertFalse(team_res.passed)
            self.assertTrue(any("DEVELOPMENT_TEAM" in v for v in team_res.violations), team_res.violations)

            # Negative 4: Missing Base.xcconfig on disk
            base_xcconfig.unlink()
            missing_cfg_res = check_f2_xcode_project(root)
            self.assertFalse(missing_cfg_res.passed)
            self.assertTrue(any("baseConfigurationReference" in v for v in missing_cfg_res.violations), missing_cfg_res.violations)

            # Negative 5: Release inline buildSettings overrides PRODUCT_BUNDLE_IDENTIFIER to wrong value
            base_xcconfig.write_text(
                "CODE_SIGN_STYLE = Automatic\n"
                "PRODUCT_BUNDLE_IDENTIFIER = com.eridekit.dashboard\n",
                encoding="utf-8",
            )
            (xcodeproj / "project.pbxproj").write_text(
                make_pbxproj(release_extra='PRODUCT_BUNDLE_IDENTIFIER = "com.wrong.release"; '),
                encoding="utf-8",
            )
            partial_res = check_f2_xcode_project(root)
            self.assertFalse(partial_res.passed)
            self.assertTrue(any("Release" in v and "com.wrong.release" in v for v in partial_res.violations), partial_res.violations)

    def test_regression_t5_arch_guard_parity_and_rule4_rule5(self) -> None:
        import importlib.util

        guard_path = REPO_ROOT / "Tools" / "arch_guard.py"
        spec = importlib.util.spec_from_file_location("arch_guard_under_test", guard_path)
        self.assertIsNotNone(spec)
        assert spec is not None and spec.loader is not None
        arch_guard = importlib.util.module_from_spec(spec)
        sys.modules["arch_guard_under_test"] = arch_guard
        try:
            spec.loader.exec_module(arch_guard)
        finally:
            sys.modules.pop("arch_guard_under_test", None)

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            sources = root / "Packages" / "ERideKit" / "Sources"
            nav_dir = sources / "ERideNavigation"
            render_dir = sources / "ERideRendering"
            core_dir = sources / "ERideCore"
            radio_dir = sources / "ERideRadio"
            plugin_dir = sources / "PluginControllerLingbo"
            app_dir = root / "App"
            for d in (nav_dir, render_dir, core_dir, radio_dir, plugin_dir, app_dir):
                d.mkdir(parents=True, exist_ok=True)

            # 1. Rule 1: ERideNavigation checked, comments stripped
            (nav_dir / "SafeNav.swift").write_text(
                "// Clean-room note: never reference ninebot or lingbo\n"
                "/* nested /* ninebot */ comment */\n"
                "public struct SafeNav {}\n",
                encoding="utf-8",
            )
            self.assertEqual(arch_guard.check_rule_1(root), [])

            (nav_dir / "BadNav.swift").write_text(
                'public let badVendor = "Ninebot"\n',
                encoding="utf-8",
            )
            r1 = arch_guard.check_rule_1(root)
            self.assertEqual(len(r1), 1, f"Expected 1 Rule 1 ERideNavigation violation, got {r1}")

            # 2. Rule 2: UIKit/SwiftUI forbidden in ERideRendering & Plugin*, CBCentralManager forbidden outside ERideRadio
            (radio_dir / "OkRadio.swift").write_text(
                "import CoreBluetooth\nfinal class OkRadio { var cm: CBCentralManager? }\n",
                encoding="utf-8",
            )
            self.assertEqual(arch_guard.check_rule_2(root), [])

            (render_dir / "BadRenderUI.swift").write_text("import UIKit\n", encoding="utf-8")
            (plugin_dir / "BadPluginUI.swift").write_text("import SwiftUI\n", encoding="utf-8")
            (core_dir / "BadCoreBLE.swift").write_text("let c: CBCentralManager? = nil\n", encoding="utf-8")
            (app_dir / "BadAppBLE.swift").write_text("let a: CBCentralManager? = nil\n", encoding="utf-8")
            r2 = arch_guard.check_rule_2(root)
            self.assertEqual(len(r2), 4, f"Expected 4 Rule 2 violations, got {r2}")

            # 3. Rule 4: [Data]/[K: Data] for-in & closure Data subscripts vs safe [UInt8]
            (plugin_dir / "SafeCollections.swift").write_text(
                "import Foundation\n"
                "func safeLoops(_ bytesList: [[UInt8]], _ bytesDict: [String: [UInt8]], _ single: Data) -> [UInt8] {\n"
                "    var out: [UInt8] = []\n"
                "    for b in bytesList { out.append(b[0]) }\n"
                "    for (_, v) in bytesDict { out.append(v[0]) }\n"
                "    for byte in single { out.append(byte) }\n"
                "    let fn: ([UInt8]) -> UInt8 = { $0[0] }\n"
                "    _ = fn([1])\n"
                "    _ = bytesList.map { $0[0] }\n"
                "    return bytesList.map { b in b[0] }\n"
                "}\n",
                encoding="utf-8",
            )
            self.assertEqual(arch_guard.check_rule_4(root), [])

            (plugin_dir / "BadCollections.swift").write_text(
                "import Foundation\n"
                "func badLoops(_ list: [Data], _ dict: [String: Data]) {\n"
                "    for item in list { _ = item[0] }\n"
                "    for (_, v) in dict { _ = v[0] }\n"
                "    let fn: (Data) -> UInt8 = { $0[0] }\n"
                "    _ = fn(Data())\n"
                "    _ = list.map { $0[0] }\n"
                "    _ = list.map { d in d[0] }\n"
                "    _ = dict.map { $0.value[0] }\n"
                "}\n",
                encoding="utf-8",
            )
            r4 = arch_guard.check_rule_4(root)
            self.assertEqual(len(r4), 6, f"Expected 6 Rule 4 collection/closure violations, got {r4}")

            # 4. Rule 5: ClockMode.sync allowed, DispatchQueue/queue.sync caught
            (core_dir / "SyncCases.swift").write_text(
                "import Foundation\n"
                "enum ClockMode { case sync, async }\n"
                "func testSync(_ workQueue: DispatchQueue) {\n"
                "    let mode = ClockMode.sync\n"
                "    if mode == .sync { _ = 1 }\n"
                "    DispatchQueue.main.sync { }\n"
                "    workQueue\n"
                "        .sync { }\n"
                "}\n",
                encoding="utf-8",
            )
            r5 = arch_guard.check_rule_5(root)
            self.assertEqual(len(r5), 2, f"Expected 2 Rule 5 queue.sync violations (and 0 ClockMode.sync FPs), got {r5}")

    def test_a9_phase2_host_shell_negative_gates(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            app = root / "App"
            comp = app / "Composition"
            vms = app / "ViewModels"
            garage = app / "UI" / "Garage"
            sheets = app / "UI" / "PluginSheets"
            for d in (comp, vms, garage, sheets):
                d.mkdir(parents=True, exist_ok=True)

            slot_bindings = comp / "SlotPeripheralBindings.swift"
            slot_bindings.write_text(
                'struct SlotPeripheralBindings { static let configKey = "app.slot_bindings"; '
                'var vehicleHeadPeripheralID: UUID?; var controllerPeripheralID: UUID?; var batteryBMSPeripheralID: UUID? }\n',
                encoding="utf-8",
            )

            registry = comp / "PluginRegistry.swift"
            registry_ok = (
                "enum PluginRegistry {\n"
                "    static let allDescriptors: [PluginSettingsDescriptor] = [\n"
                "        NinebotTelemetrySession.settingsDescriptor, M365VehicleHeadPlugin.settingsDescriptor, OpenCANVehicleHeadPlugin.settingsDescriptor,\n"
                "        NinebotDisplayPlugin.settingsDescriptor, ZeehoDisplayPlugin.settingsDescriptor, OpenCastDisplayPlugin.settingsDescriptor,\n"
                "        LingboControllerDriver.settingsDescriptor, FarDriverControllerDriver.settingsDescriptor,\n"
                "        JKBMSDriver.settingsDescriptor, ANTBMSDriver.settingsDescriptor, DalyBMSDriver.settingsDescriptor,\n"
                "    ]\n"
                "    static func descriptor(for pluginID: String?) -> PluginSettingsDescriptor? { guard let pluginID else { return nil }; return allDescriptors.first { $0.pluginID == pluginID } }\n"
                "    static func makeVehicleHead(for id: String) -> Any? { switch id { case M365VehicleHeadPlugin.pluginID: return 1; case OpenCANVehicleHeadPlugin.pluginID: return 2; default: return nil } }\n"
                "    static func makeDisplayOutput(for id: String) -> Any? { switch id { case ZeehoDisplayPlugin.pluginID: return 1; case OpenCastDisplayPlugin.pluginID: return 2; default: return nil } }\n"
                "    static func makeControllerDriver(for id: String) -> Any? { switch id { case FarDriverControllerDriver.pluginID: return 1; default: return nil } }\n"
                "    static func makeBatteryDriver(for id: String) -> Any? { switch id { case JKBMSDriver.pluginID: return 1; case ANTBMSDriver.pluginID: return 2; case DalyBMSDriver.pluginID: return 3; default: return nil } }\n"
                "    static func resolveDisplaySettings(for profile: Any) {}\n"
                "    static func makeDisplayStartConfig(settings: Any) {}\n"
                "}\n"
            )
            registry.write_text(registry_ok, encoding="utf-8")

            container = comp / "AppContainer.swift"
            container_ok = (
                "class AppContainer {\n"
                "    var cachedDisplaySettings: PluginRegistry.DisplayRuntimeSettings?\n"
                "    func bindDisplayCallbacks() { _ = onPullFrameRequested; _ = onDemandChanged }\n"
                "    func teardownActivePlugins() { onDemandChanged = nil; onPullFrameRequested = nil }\n"
                "    func startRenderPumpTimer() { if case .pushDriven = state.deliveryMode {} }\n"
                "    func needsHighFrequencyUITick() -> Bool { renderBox.isDisplayDemandActive() }\n"
                "    func buildCfg() { PluginRegistry.resolveDisplaySettings(for: p); PluginRegistry.makeDisplayStartConfig(settings: s) }\n"
                "    func refreshCredentialSummary() { _ = SlotPeripheralBindings.decode(); _ = PluginRegistry.descriptor }\n"
                "    func wire() { capabilityRouter.onAutoParamsDiscovered = { params in logger.log(params) } }\n"
                "}\n"
            )
            container.write_text(container_ok, encoding="utf-8")

            (vms / "GarageViewModel.swift").write_text(
                "class GarageViewModel {\n"
                "    func pluginConfigJSONText(for id: String) -> String { \"{}\" }\n"
                "    func validatePluginConfigJSON(_ s: String) {}\n"
                "    func savePluginConfigJSON(_ s: String) {}\n"
                "    func resetPluginConfigToDefault(for id: String) { _ = SlotPeripheralBindings.decode() }\n"
                "}\n",
                encoding="utf-8",
            )
            builder = garage / "VehicleBuilderSheetView.swift"
            builder_ok = (
                "struct VehicleBuilderSheetView {\n"
                "    func body() { _ = PluginRegistry.descriptors(for: .batteryAndRange); _ = draft.batteryPluginID }\n"
                "    func recomputeDefaultAuthorityIfNeeded() { _ = .batteryBMS }\n"
                "}\n"
            )
            builder.write_text(builder_ok, encoding="utf-8")

            (garage / "GarageView.swift").write_text(
                "struct GarageView {\n"
                "    func routeForPlugin(pluginID: String, slotKind: Int) -> Route { .genericPlugin(pluginID: pluginID, slotKind: slotKind) }\n"
                "    func body() { _ = GenericPluginConfigSheetView(); _ = telemetryVM.displayStats.portConflictDetected; _ = .bleScanner(slot: .batteryBMS); _ = (slotKind: .batteryAndRange) }\n"
                "}\n",
                encoding="utf-8",
            )
            (garage / "BatterySlotSheetView.swift").write_text(
                "struct BatterySlotSheetView { func body() { BLEScannerSheetView(); _ = .batteryBMS; GenericPluginConfigSheetView() } }\n",
                encoding="utf-8",
            )
            generic_sheet = sheets / "GenericPluginConfigSheetView.swift"
            generic_sheet_ok = (
                "struct GenericPluginConfigSheetView { func body() { _ = portConflictDetected; savePluginConfigJSON(); resetPluginConfigToDefault(); _ = CFBooleanGetTypeID() } }\n"
            )
            generic_sheet.write_text(generic_sheet_ok, encoding="utf-8")

            base = check_a9_phase2_host_shell(root)
            self.assertTrue(base.passed, f"Synthetic A9 baseline should pass, got: {base.details}")

            # Mutation (a): NinebotDisplayConfig leak in AppContainer.swift
            container.write_text(container_ok + "let bad = NinebotDisplayConfig()\n", encoding="utf-8")
            self.assertFalse(check_a9_phase2_host_shell(root).passed)

            # Mutation (b): missing onPullFrameRequested in bindDisplayCallbacks
            container.write_text(container_ok.replace("onPullFrameRequested", "onFrameCleared", 1), encoding="utf-8")
            self.assertFalse(check_a9_phase2_host_shell(root).passed)

            # Mutation (c): saveProfile inside onAutoParamsDiscovered
            container.write_text(container_ok.replace("logger.log(params)", "logger.log(params); saveProfile()"), encoding="utf-8")
            self.assertFalse(check_a9_phase2_host_shell(root).passed)
            container.write_text(container_ok, encoding="utf-8")

            # Mutation (d): missing descriptors(for: .batteryAndRange) in VehicleBuilderSheetView.swift
            builder.write_text(builder_ok.replace("PluginRegistry.descriptors(for: .batteryAndRange)", "[]"), encoding="utf-8")
            self.assertFalse(check_a9_phase2_host_shell(root).passed)
            builder.write_text(builder_ok, encoding="utf-8")

            # Mutation (e): removing 'default: return nil' in PluginRegistry.swift factory methods fails check_a9_phase2_host_shell
            for factory_name in ("makeVehicleHead", "makeDisplayOutput", "makeControllerDriver", "makeBatteryDriver"):
                mut_reg = re.sub(
                    rf"(static\s+func\s+{factory_name}\b.*?)default:\s*return\s+nil",
                    r"\1default: return 0",
                    registry_ok,
                    count=1,
                    flags=re.DOTALL,
                )
                self.assertNotEqual(mut_reg, registry_ok)
                registry.write_text(mut_reg, encoding="utf-8")
                reg_fail = check_a9_phase2_host_shell(root)
                self.assertFalse(reg_fail.passed, f"Removing default: return nil from {factory_name} must fail")
                self.assertTrue(any(factory_name in v and "default: return nil" in v for v in reg_fail.violations), reg_fail.violations)
            registry.write_text(
                registry_ok.replace("allDescriptors.first { $0.pluginID == pluginID }", "allDescriptors.first { $0.pluginID == pluginID } ?? allDescriptors[0]"),
                encoding="utf-8",
            )
            desc_fail = check_a9_phase2_host_shell(root)
            self.assertFalse(desc_fail.passed, "Non-nil fallback in descriptor(for:) must fail")
            self.assertTrue(any("descriptor(for:)" in v for v in desc_fail.violations), desc_fail.violations)
            registry.write_text(registry_ok, encoding="utf-8")

            # Mutation (f): missing GenericPluginConfigSheetView.swift
            generic_sheet.unlink()
            self.assertFalse(check_a9_phase2_host_shell(root).passed)

    def test_extract_swift_test_failure_details_preserves_xctest_errors_before_trailing_summary(self) -> None:
        sample_out = (
            "/repo/Tests/AreaA9Phase2HostBoundaryTests.swift:383: error: -[Tier2BoundaryAndErrorTests.AreaA9Phase2HostBoundaryTests test_E2E_T2_F40_03] : XCTAssertFalse failed\n"
            "Test Case '-[Tier2BoundaryAndErrorTests.AreaA9Phase2HostBoundaryTests test_E2E_T2_F40_03]' failed (0.102 seconds).\n"
            "Test Suite 'AreaA9Phase2HostBoundaryTests' failed at 2026-12-06 19:20:00.000.\n"
            "\t Executed 18 tests, with 1 failure (0 unexpected) in 1.234 (1.256) seconds\n"
            + ("Swift Testing trailing summary line: 0 tests in 0 suites\n" * 60)
        )
        extracted = extract_swift_test_failure_details(sample_out, tail_chars=400)
        self.assertIn("AreaA9Phase2HostBoundaryTests.swift:383: error:", extracted)
        self.assertIn("Test Case '-[Tier2BoundaryAndErrorTests.AreaA9Phase2HostBoundaryTests test_E2E_T2_F40_03]' failed", extracted)
        self.assertIn("Executed 18 tests, with 1 failure (0 unexpected)", extracted)
        self.assertIn("0 tests in 0 suites", extracted)


def run_self_tests() -> int:
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(RunnerSelfTests)
    runner = unittest.TextTestRunner(verbosity=2)
    res = runner.run(suite)
    return 0 if res.wasSuccessful() else 1


# ---------------------------------------------------------------------------
# CLI Entrypoint
# ---------------------------------------------------------------------------

def parse_args(argv: Optional[Sequence[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="ERideKitDashBoard E2E Test Runner")
    parser.add_argument("--self-test", action="store_true", help="Run internal self-tests and fixture/matrix validation")
    parser.add_argument("--tier", choices=["1", "2", "3", "4", "all"], default="all", help="Select test tier (1..4 or all)")
    parser.add_argument("--mode", choices=["infra", "swift", "xcode", "full"], default="full", help="Execution mode")
    parser.add_argument("--json-out", type=pathlib.Path, help="Write JSON report to path")
    parser.add_argument("--md-out", type=pathlib.Path, help="Write Markdown report to path")
    return parser.parse_args(argv)


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = parse_args(argv)
    if args.self_test:
        return run_self_tests()

    results: List[CheckResult] = []
    if args.mode in ("infra", "full"):
        results.extend(run_infra_mode(REPO_ROOT, E2E_ROOT))
    if args.mode in ("swift", "full"):
        results.extend(run_swift_mode(REPO_ROOT, E2E_ROOT, args.tier))
    if args.mode in ("xcode", "full"):
        results.extend(run_xcode_mode(REPO_ROOT))

    matrix = load_feature_matrix()
    report = build_report(results, matrix, args.mode, args.tier)

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    md = render_markdown_report(report)
    if args.md_out:
        args.md_out.parent.mkdir(parents=True, exist_ok=True)
        args.md_out.write_text(md, encoding="utf-8")

    print(md)
    return 0 if report["overall_status"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
