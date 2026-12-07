#!/usr/bin/env python3
"""Static architecture guard for ERideKitDashBoard (pure Python 3, zero external deps).

Enforces all 7 architecture & compliance rules:
  1. Kernel zero-vendor-names (ERideDomain, ERideCore, ERideRadio, ERideRendering, ERideNavigation, ERidePreviewServer)
  2. Core zero-UI / CoreBluetooth / CoreGraphics leak (ERideDomain, ERideCore) + no UIKit/SwiftUI in ERideRendering/ERideNavigation/ERidePreviewServer/Plugin* + CBCentralManager only in ERideRadio
  3. Non-test crash ban (precondition, preconditionFailure, fatalError, try!; opt-out: // arch-guard:allow)
  4. Plugin* Data integer subscript ban (scope-aware Data vs [UInt8] shadowing, [Data]/[K: Data] for-in & closures)
  5. Non-test DispatchQueue / queue.sync ban
  6. #if DEBUG isolation for sendRawHex (3-valued Kleene evaluator)
  7. generate_project.py --check synchronization & zero DEVELOPMENT_TEAM in project.pbxproj
"""
from dataclasses import dataclass, field
import pathlib
import re
import subprocess
import sys
from typing import Dict, List, Optional, Set, Tuple

ROOT = pathlib.Path(__file__).resolve().parents[1]
ERIDEKIT_SOURCES = ROOT / "Packages" / "ERideKit" / "Sources"
APP_DIR = ROOT / "App"
PBXPROJ_PATH = ROOT / "ERideKitDashBoard.xcodeproj" / "project.pbxproj"

KERNEL_MODULES = [
    "ERideDomain",
    "ERideCore",
    "ERideRadio",
    "ERideRendering",
    "ERideNavigation",
    "ERidePreviewServer",
]
CORE_MODULES = ["ERideDomain", "ERideCore"]
NO_UI_MODULES = [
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


def iter_swift_files(base: pathlib.Path) -> List[pathlib.Path]:
    if not base.exists():
        return []
    return sorted(p for p in base.rglob("*.swift") if p.is_file() and not p.name.startswith("."))


def lex_swift(source: str, strip_strings: bool = True) -> Tuple[List[str], List[str]]:
    """Lex Swift source into (code_lines, comment_lines) preserving exact line counts.

    Properly handles:
      - // line comments
      - nested /* ... */ block comments
      - raw & normal multiline string literals (#*)triple-quotes before single-line (#*)single-quotes
      - string interpolation \\(#*)(...) with nested parentheses/strings
    """
    code_out: List[str] = []
    comment_out: List[str] = []

    i = 0
    n = len(source)
    block_comment_depth = 0
    # Stack items: ("string", is_multiline: bool, hashes: int, interp_paren_depth: int)
    interp_stack: List[Tuple[bool, int, int]] = []
    in_string = False
    is_multiline = False
    string_hashes = 0

    def emit(code_ch: str, comment_ch: str = " ") -> None:
        code_out.append(code_ch)
        comment_out.append(comment_ch)

    while i < n:
        ch = source[i]

        if block_comment_depth > 0:
            if ch == "\n":
                emit("\n", "\n")
                i += 1
            elif source.startswith("/*", i):
                block_comment_depth += 1
                emit("  ", "/*")
                i += 2
            elif source.startswith("*/", i):
                block_comment_depth -= 1
                emit("  ", "*/")
                i += 2
            else:
                emit(" ", ch)
                i += 1
            continue

        if in_string:
            if ch == "\n":
                if is_multiline:
                    emit("\n", "\n")
                    i += 1
                    continue
                else:
                    emit("\n", "\n")
                    in_string = False
                    is_multiline = False
                    string_hashes = 0
                    i += 1
                    continue

            # Check interpolation \(...) or \#(...)
            if ch == "\\":
                if source[i + 1 : i + 1 + string_hashes] == "#" * string_hashes:
                    after = i + 1 + string_hashes
                    if after < n and source[after] == "(":
                        # Enter string interpolation code mode
                        emit(" " * (2 + string_hashes), " " * (2 + string_hashes))
                        interp_stack.append((is_multiline, string_hashes, 1))
                        in_string = False
                        is_multiline = False
                        string_hashes = 0
                        i = after + 1
                        continue
                    if after < n and source[after] != "\n":
                        # Escaped character inside string
                        step = 2 + string_hashes
                        raw_seg = source[i : i + step]
                        emit(" " * step if strip_strings else raw_seg, " " * step)
                        i += step
                        continue

            # Check closing delimiter
            if is_multiline:
                if source.startswith('"""', i):
                    j = i + 3
                    hashes = 0
                    while j < n and source[j] == "#" and hashes < string_hashes:
                        hashes += 1
                        j += 1
                    if hashes == string_hashes:
                        delim = '"""' + ("#" * string_hashes)
                        emit(delim, " " * len(delim))
                        i += len(delim)
                        in_string = False
                        is_multiline = False
                        string_hashes = 0
                        continue
            else:
                if ch == '"':
                    j = i + 1
                    hashes = 0
                    while j < n and source[j] == "#" and hashes < string_hashes:
                        hashes += 1
                        j += 1
                    if hashes == string_hashes:
                        delim = '"' + ("#" * string_hashes)
                        emit(delim, " " * len(delim))
                        i += len(delim)
                        in_string = False
                        is_multiline = False
                        string_hashes = 0
                        continue

            emit(" " if strip_strings else ch, " ")
            i += 1
            continue

        # Code mode (top-level or inside string interpolation)
        if source.startswith("//", i):
            while i < n and source[i] != "\n":
                emit(" ", source[i])
                i += 1
            continue

        if source.startswith("/*", i):
            block_comment_depth = 1
            emit("  ", "/*")
            i += 2
            continue

        # Track parentheses when inside string interpolation
        if interp_stack:
            m_ml, m_hashes, p_depth = interp_stack[-1]
            if ch == "(":
                interp_stack[-1] = (m_ml, m_hashes, p_depth + 1)
                emit("(", " ")
                i += 1
                continue
            if ch == ")":
                p_depth -= 1
                if p_depth == 0:
                    interp_stack.pop()
                    in_string = True
                    is_multiline = m_ml
                    string_hashes = m_hashes
                    emit(" ", " ")
                    i += 1
                    continue
                interp_stack[-1] = (m_ml, m_hashes, p_depth)
                emit(")", " ")
                i += 1
                continue

        # Check raw or normal string literal start (multiline """ BEFORE single-line ")
        if ch == "#":
            j = i
            while j < n and source[j] == "#":
                j += 1
            hashes = j - i
            if source.startswith('"""', j):
                in_string = True
                is_multiline = True
                string_hashes = hashes
                delim = ("#" * hashes) + '"""'
                emit(delim if not strip_strings else (" " * hashes + '"""'), " " * len(delim))
                i = j + 3
                continue
            if j < n and source[j] == '"':
                in_string = True
                is_multiline = False
                string_hashes = hashes
                delim = ("#" * hashes) + '"'
                emit(delim if not strip_strings else (" " * hashes + '"'), " " * len(delim))
                i = j + 1
                continue
            emit("#" * hashes, " " * hashes)
            i = j
            continue

        if source.startswith('"""', i):
            in_string = True
            is_multiline = True
            string_hashes = 0
            emit('"""', "   ")
            i += 3
            continue

        if ch == '"':
            in_string = True
            is_multiline = False
            string_hashes = 0
            emit('"', " ")
            i += 1
            continue

        emit(ch, "\n" if ch == "\n" else " ")
        i += 1

    return "".join(code_out).splitlines(), "".join(comment_out).splitlines()


def strip_swift_comments_and_strings(source: str, strip_strings: bool = True) -> List[str]:
    """Strip Swift comments (// and nested /* */) and optionally string literals, preserving line count."""
    code_lines, _ = lex_swift(source, strip_strings=strip_strings)
    return code_lines


# MARK: - Rule 1: Kernel zero-vendor-names

def check_rule_1(root: pathlib.Path = ROOT) -> List[str]:
    sources_dir = root / "Packages" / "ERideKit" / "Sources"
    violations: List[str] = []
    vendor_re = re.compile(r"(ninebot|lingbo|segway|zeeho|fardriver|yadea)", re.IGNORECASE)
    niu_word_re = re.compile(r"(?<![a-zA-Z])niu(?![a-zA-Z])", re.IGNORECASE)
    niu_camel_re = re.compile(r"Niu(?=[A-Z]|$)")

    for mod in KERNEL_MODULES:
        for path in iter_swift_files(sources_dir / mod):
            rel = path.relative_to(root)
            raw_lines = path.read_text(encoding="utf-8").splitlines()
            code_lines = strip_swift_comments_and_strings("\n".join(raw_lines), strip_strings=False)
            for idx, (raw_line, line) in enumerate(zip(raw_lines, code_lines), start=1):
                if "arch-guard:allow" in raw_line:
                    continue
                m = vendor_re.search(line) or niu_word_re.search(line) or niu_camel_re.search(line)
                if m:
                    violations.append(f"[Rule 1: Kernel Vendor Name] {rel}:{idx}: found '{m.group(0)}'")
    return violations


# MARK: - Rule 2: Core zero-UI / BLE / CoreGraphics leak

def check_rule_2(root: pathlib.Path = ROOT) -> List[str]:
    sources_dir = root / "Packages" / "ERideKit" / "Sources"
    app_dir = root / "App"
    violations: List[str] = []
    import_prefix = (
        r"(?:^|[;\n{}])[ \t]*"
        r"(?:@[A-Za-z_]\w*(?:\s*\([^)]*\))?\s+)*"
        r"(?:(?:private|fileprivate|internal|public|package)\s+)?"
        r"(import)\s+"
        r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"
    )
    forbidden_core_re = re.compile(import_prefix + r"(CoreBluetooth|UIKit|SwiftUI|CoreGraphics)\b")
    for mod in CORE_MODULES:
        for path in iter_swift_files(sources_dir / mod):
            rel = path.relative_to(root)
            code = "\n".join(strip_swift_comments_and_strings(path.read_text(encoding="utf-8")))
            for m in forbidden_core_re.finditer(code):
                line_no = code[: m.start(1)].count("\n") + 1
                violations.append(f"[Rule 2: Core Import Leak] {rel}:{line_no}: forbidden 'import {m.group(2)}'")

    forbidden_ui_re = re.compile(import_prefix + r"(UIKit|SwiftUI)\b")
    for mod in NO_UI_MODULES:
        for path in iter_swift_files(sources_dir / mod):
            rel = path.relative_to(root)
            code = "\n".join(strip_swift_comments_and_strings(path.read_text(encoding="utf-8")))
            for m in forbidden_ui_re.finditer(code):
                line_no = code[: m.start(1)].count("\n") + 1
                violations.append(f"[Rule 2: UI Import Leak] {rel}:{line_no}: forbidden 'import {m.group(2)}' in '{mod}'")

    cb_re = re.compile(r"\bCBCentralManager\b")
    for search_root in (sources_dir, app_dir):
        for path in iter_swift_files(search_root):
            try:
                rel_src = path.relative_to(sources_dir)
                if rel_src.parts and rel_src.parts[0] == "ERideRadio":
                    continue
            except ValueError:
                pass
            rel = path.relative_to(root)
            code = "\n".join(strip_swift_comments_and_strings(path.read_text(encoding="utf-8")))
            for m in cb_re.finditer(code):
                line_no = code[: m.start()].count("\n") + 1
                violations.append(f"[Rule 2: BLE Leak] {rel}:{line_no}: CBCentralManager outside ERideRadio")
    return violations


# MARK: - Rule 3: Non-test crash ban

def check_rule_3(root: pathlib.Path = ROOT) -> List[str]:
    sources_dir = root / "Packages" / "ERideKit" / "Sources"
    app_dir = root / "App"
    violations: List[str] = []
    crash_re = re.compile(r"\b(?:precondition|preconditionFailure|fatalError)\s*\(|(?<!\w)try!(?!\w)")
    allow_comment_re = re.compile(r"//\s*arch-guard:allow\b")
    files = iter_swift_files(sources_dir) + iter_swift_files(app_dir)
    for path in files:
        rel = path.relative_to(root)
        code_lines, comment_lines = lex_swift(path.read_text(encoding="utf-8"), strip_strings=True)
        for idx, (code, comment) in enumerate(zip(code_lines, comment_lines), start=1):
            if allow_comment_re.search(comment):
                continue
            m = crash_re.search(code)
            if m:
                violations.append(f"[Rule 3: Crash Ban] {rel}:{idx}: forbidden '{m.group(0).strip()}'")
    return violations


# MARK: - Rule 4: Plugin* Data integer subscript ban (scope-aware)

@dataclass
class _Rule4ScopeFrame:
    is_type_scope: bool = False
    is_closure_scope: bool = False
    is_func_scope: bool = False
    type_name: Optional[str] = None
    switch_subject: Optional[str] = None
    data_vars: Set[str] = field(default_factory=set)
    non_data_vars: Set[str] = field(default_factory=set)
    data_collection_vars: Set[str] = field(default_factory=set)
    data_dict_vars: Set[str] = field(default_factory=set)
    var_types: Dict[str, str] = field(default_factory=dict)
    typealiases: Dict[str, str] = field(default_factory=dict)
    case_bound_vars: Set[str] = field(default_factory=set)
    closure_param_hints: Optional[List[str]] = None


@dataclass
class _Rule4ModuleTypes:
    type_data_fields: Dict[str, Set[str]] = field(default_factory=dict)
    type_non_data_fields: Dict[str, Set[str]] = field(default_factory=dict)
    type_data_collection_fields: Dict[str, Set[str]] = field(default_factory=dict)
    type_data_dict_fields: Dict[str, Set[str]] = field(default_factory=dict)
    type_var_types: Dict[str, Dict[str, str]] = field(default_factory=dict)
    func_return_types: Dict[str, str] = field(default_factory=dict)
    func_closure_params: Dict[str, List[str]] = field(default_factory=dict)
    typealiases: Dict[str, str] = field(default_factory=dict)


_IDENT_OR_DOLLAR_RE = re.compile(r"(?:\$\d+|[A-Za-z_]\w*)")
_DATA_TYPE_RE = re.compile(
    r"^(?:Foundation\s*\.\s*)?Data(?:\.SubSequence)?(?:\s*[?!])?(?:\s|$)"
)
_NON_DATA_TYPE_RE = re.compile(
    r"^(?:\[|Array(?:Slice)?\s*<|ContiguousArray\s*<|Set\s*<|Dictionary\s*<|String\b|Substring\b|Int\b|UInt\d*\b|Bool\b|Double\b|Float\b)"
)
_TYPEALIAS_DECL_RE = re.compile(
    r"^(?:@[A-Za-z_]\w*(?:\s*\([^)]*\))?\s+)*"
    r"(?:(?:public|private|fileprivate|internal|package|open)\s+)*"
    r"typealias\s+([A-Za-z_]\w*)\s*=\s*(.+)$"
)
_BUILTIN_NON_RECORD_TYPES = {
    "Data",
    "Array",
    "ArraySlice",
    "ContiguousArray",
    "String",
    "Substring",
    "Int",
    "UInt",
    "UInt8",
    "UInt16",
    "UInt32",
    "UInt64",
    "Int8",
    "Int16",
    "Int32",
    "Int64",
    "Bool",
    "Double",
    "Float",
    "Void",
    "Any",
    "AnyObject",
    "Self",
}
_SWIFT_NON_SUBSCRIPT_KEYWORDS = {
    "return",
    "let",
    "var",
    "in",
    "is",
    "as",
    "try",
    "await",
    "throw",
    "throws",
    "rethrows",
    "case",
    "where",
    "guard",
    "if",
    "while",
    "for",
    "else",
    "switch",
    "catch",
    "yield",
    "do",
    "some",
    "any",
    "subscript",
    "init",
    "deinit",
}
_FUNC_HEADER_BASE_RE = re.compile(
    r"(?:^|[;\n{}])\s*(?:@(?:[A-Za-z_]\w*(?:\s*\([^)]*\))?)\s+)*"
    r"(?:(?:public|private|fileprivate|internal|package|open|final|override|static|class|mutating|nonmutating|convenience|required|async|nonisolated)\s+)*"
    r"(?:func\s+(`[^`]+`|[A-Za-z_]\w*|[+\-*/<>=!&|^~%?.]+)|(init)\??|(subscript))\s*$"
)


def _strip_balanced_outer_parens(expr: str) -> str:
    s = expr.strip()
    while s.startswith("(") and s.endswith(")"):
        depth = 0
        matched_end = False
        for idx, ch in enumerate(s):
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    matched_end = idx == len(s) - 1
                    break
        if matched_end:
            s = s[1:-1].strip()
        else:
            break
    return s


def _strip_trailing_balanced_angle_group(s: str) -> str:
    stripped = s.rstrip()
    if not stripped.endswith(">"):
        return s
    depth = 0
    k = len(stripped) - 1
    while k >= 0:
        ch = stripped[k]
        if ch == ">":
            depth += 1
        elif ch == "<":
            depth -= 1
            if depth == 0:
                return stripped[:k]
        k -= 1
    return s


def _match_func_header(stmt_str: str) -> Optional[str]:
    candidate = _strip_trailing_balanced_angle_group(stmt_str)
    m = _FUNC_HEADER_BASE_RE.search(candidate)
    if not m:
        return None
    return m.group(1) or m.group(2) or m.group(3)


def _has_matching_closing_paren_at_end(s: str, open_idx: int) -> bool:
    if open_idx < 0 or open_idx >= len(s) or s[open_idx] != "(":
        return False
    depth = 0
    for idx in range(open_idx, len(s)):
        ch = s[idx]
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return idx == len(s) - 1
    return False


def _split_last_top_level_dot(expr: str) -> Optional[Tuple[str, str]]:
    depth_p = 0
    depth_b = 0
    depth_k = 0
    last_dot: Optional[int] = None
    n = len(expr)
    for idx, ch in enumerate(expr):
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p = max(0, depth_p - 1)
        elif ch == "{":
            depth_b += 1
        elif ch == "}":
            depth_b = max(0, depth_b - 1)
        elif ch == "[":
            depth_k += 1
        elif ch == "]":
            depth_k = max(0, depth_k - 1)
        elif ch == "." and depth_p == 0 and depth_b == 0 and depth_k == 0:
            prev_ch = expr[idx - 1] if idx > 0 else ""
            next_ch = expr[idx + 1] if idx + 1 < n else ""
            if prev_ch != "." and next_ch != ".":
                last_dot = idx
    if last_dot is None:
        return None
    base = expr[:last_dot].strip()
    tail = expr[last_dot + 1 :].strip()
    if not base or not tail:
        return None
    return base, tail


def _split_top_level_nil_coalesce(expr: str) -> Optional[Tuple[str, str]]:
    depth_p = 0
    depth_b = 0
    depth_k = 0
    n = len(expr)
    i = 0
    while i < n - 1:
        ch = expr[i]
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p = max(0, depth_p - 1)
        elif ch == "{":
            depth_b += 1
        elif ch == "}":
            depth_b = max(0, depth_b - 1)
        elif ch == "[":
            depth_k += 1
        elif ch == "]":
            depth_k = max(0, depth_k - 1)
        elif depth_p == 0 and depth_b == 0 and depth_k == 0 and expr[i : i + 2] == "??":
            return expr[:i].strip(), expr[i + 2 :].strip()
        i += 1
    return None


def _extract_subscript_receivers(stmt: str) -> List[str]:
    """Extract full receiver expression strings immediately preceding subscript '[' sites."""
    receivers: List[str] = []
    n = len(stmt)
    i = 0
    while i < n:
        if stmt[i] != "[":
            i += 1
            continue

        j = i - 1
        while j >= 0 and stmt[j].isspace():
            j -= 1
        if j < 0:
            i += 1
            continue

        ch_end = stmt[j]
        if not (ch_end.isalnum() or ch_end in "_`)]!?"):
            i += 1
            continue
        if ch_end == "?" and j > 0 and stmt[j - 1] == "?":
            i += 1
            continue

        k = j
        while k >= 0:
            c = stmt[k]
            if c == ")":
                pdepth = 1
                k -= 1
                while k >= 0 and pdepth > 0:
                    if stmt[k] == ")":
                        pdepth += 1
                    elif stmt[k] == "(":
                        pdepth -= 1
                    k -= 1
                k_open_prev = k
                while k >= 0 and stmt[k].isspace():
                    k -= 1
                if k >= 0 and (stmt[k].isalnum() or stmt[k] in "_`.!?)]"):
                    if stmt[k].isalnum() or stmt[k] == "_":
                        w = k
                        while w >= 0 and (stmt[w].isalnum() or stmt[w] == "_"):
                            w -= 1
                        p_dot = w
                        while p_dot >= 0 and stmt[p_dot].isspace():
                            p_dot -= 1
                        is_member_after_dot = p_dot >= 0 and stmt[p_dot] == "."
                        if not is_member_after_dot and stmt[w + 1 : k + 1] in _SWIFT_NON_SUBSCRIPT_KEYWORDS:
                            k = k_open_prev
                            break
                    continue
                k = k_open_prev
                break
            elif c == "]":
                bdepth = 1
                k -= 1
                while k >= 0 and bdepth > 0:
                    if stmt[k] == "]":
                        bdepth += 1
                    elif stmt[k] == "[":
                        bdepth -= 1
                    k -= 1
                k_open_prev = k
                while k >= 0 and stmt[k].isspace():
                    k -= 1
                if k >= 0 and (stmt[k].isalnum() or stmt[k] in "_`.!?)]"):
                    if stmt[k].isalnum() or stmt[k] == "_":
                        w = k
                        while w >= 0 and (stmt[w].isalnum() or stmt[w] == "_"):
                            w -= 1
                        p_dot = w
                        while p_dot >= 0 and stmt[p_dot].isspace():
                            p_dot -= 1
                        is_member_after_dot = p_dot >= 0 and stmt[p_dot] == "."
                        if not is_member_after_dot and stmt[w + 1 : k + 1] in _SWIFT_NON_SUBSCRIPT_KEYWORDS:
                            k = k_open_prev
                            break
                    continue
                k = k_open_prev
                break
            elif c.isalnum() or c in "$_`!?.":
                k -= 1
            elif c.isspace():
                p = k
                while p >= 0 and stmt[p].isspace():
                    p -= 1
                if p >= 0 and stmt[p] == ".":
                    k = p - 1
                    while k >= 0 and stmt[k].isspace():
                        k -= 1
                    continue
                after = stmt[k + 1 : j + 1].lstrip()
                if after.startswith("."):
                    k = p
                    continue
                break
            else:
                break

        recv = stmt[k + 1 : j + 1].strip()
        if recv and recv not in _SWIFT_NON_SUBSCRIPT_KEYWORDS:
            receivers.append(recv)
        i += 1
    return receivers


def _split_top_level_equals(param: str) -> str:
    """Strip '= defaultValue' from a parameter declaration while respecting nested (), {}, []."""
    depth_p = 0
    depth_b = 0
    depth_k = 0
    for idx, ch in enumerate(param):
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p = max(0, depth_p - 1)
        elif ch == "{":
            depth_b += 1
        elif ch == "}":
            depth_b = max(0, depth_b - 1)
        elif ch == "[":
            depth_k += 1
        elif ch == "]":
            depth_k = max(0, depth_k - 1)
        elif ch == "=" and depth_p == 0 and depth_b == 0 and depth_k == 0:
            return param[:idx]
    return param


def _split_top_level_commas(s: str) -> List[str]:
    parts: List[str] = []
    depth_p = 0
    depth_b = 0
    depth_k = 0
    depth_a = 0
    start = 0
    n = len(s)
    for idx, ch in enumerate(s):
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p = max(0, depth_p - 1)
        elif ch == "{":
            depth_b += 1
        elif ch == "}":
            depth_b = max(0, depth_b - 1)
        elif ch == "[":
            depth_k += 1
        elif ch == "]":
            depth_k = max(0, depth_k - 1)
        elif ch == "<":
            depth_a += 1
        elif ch == ">":
            if idx > 0 and s[idx - 1] == "-":
                pass
            else:
                depth_a = max(0, depth_a - 1)
        elif ch == "," and depth_p == 0 and depth_b == 0 and depth_k == 0 and depth_a == 0:
            parts.append(s[start:idx].strip())
            start = idx + 1
    parts.append(s[start:].strip())
    return parts


def _split_top_level_tuple(s: str) -> Optional[List[str]]:
    t = s.strip()
    if not (t.startswith("(") and _has_matching_closing_paren_at_end(t, 0)):
        return None
    parts = _split_top_level_commas(t[1:-1])
    if len(parts) < 2:
        return None
    return parts


def _has_matching_closing_bracket_at_end(s: str, open_idx: int) -> bool:
    if open_idx < 0 or open_idx >= len(s) or s[open_idx] != "[":
        return False
    depth = 0
    for idx in range(open_idx, len(s)):
        ch = s[idx]
        if ch == "[":
            depth += 1
        elif ch == "]":
            depth -= 1
            if depth == 0:
                return idx == len(s) - 1
    return False


def _find_matching_angle(s: str, open_idx: int) -> Optional[int]:
    if open_idx < 0 or open_idx >= len(s) or s[open_idx] != "<":
        return None
    depth = 0
    for idx in range(open_idx, len(s)):
        ch = s[idx]
        if ch == "<":
            depth += 1
        elif ch == ">":
            if idx > 0 and s[idx - 1] == "-":
                continue
            depth -= 1
            if depth == 0:
                return idx
    return None


def _has_matching_closing_angle_at_end(s: str, open_idx: int) -> bool:
    return _find_matching_angle(s, open_idx) == len(s) - 1


def _split_trailing_subscript(expr: str) -> Optional[Tuple[str, str]]:
    if not expr.endswith("]"):
        return None
    depth = 0
    open_idx = -1
    for idx in range(len(expr) - 1, -1, -1):
        ch = expr[idx]
        if ch == "]":
            depth += 1
        elif ch == "[":
            depth -= 1
            if depth == 0:
                open_idx = idx
                break
    if open_idx <= 0:
        return None
    j = open_idx - 1
    while j >= 0 and expr[j].isspace():
        j -= 1
    if j < 0:
        return None
    if not (expr[j].isalnum() or expr[j] in "_`)]!?"):
        return None
    base = expr[:open_idx].strip()
    idx_expr = expr[open_idx + 1 : -1].strip()
    if not base:
        return None
    return base, idx_expr


def _is_keyword_before(s: str, q_idx: int, kw: str) -> bool:
    if q_idx < len(kw):
        return False
    start = q_idx - len(kw)
    if s[start:q_idx] != kw:
        return False
    if start > 0 and (s[start - 1].isalnum() or s[start - 1] == "_"):
        return False
    return True


def _is_ternary_question(s: str, idx: int) -> bool:
    n = len(s)
    prev_ch = s[idx - 1] if idx > 0 else ""
    next_ch = s[idx + 1] if idx + 1 < n else ""
    if prev_ch == "?" or next_ch in ("?", ".", "["):
        return False
    if _is_keyword_before(s, idx, "try") or _is_keyword_before(s, idx, "as"):
        return False
    return True


def _split_top_level_ternary(expr: str) -> Optional[Tuple[str, str]]:
    depth_p = 0
    depth_b = 0
    depth_k = 0
    n = len(expr)
    first_q: Optional[int] = None
    t_depth = 0
    i = 0
    while i < n:
        ch = expr[i]
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p = max(0, depth_p - 1)
        elif ch == "{":
            depth_b += 1
        elif ch == "}":
            depth_b = max(0, depth_b - 1)
        elif ch == "[":
            depth_k += 1
        elif ch == "]":
            depth_k = max(0, depth_k - 1)
        elif depth_p == 0 and depth_b == 0 and depth_k == 0:
            if ch == "?" and _is_ternary_question(expr, i):
                if first_q is None:
                    first_q = i
                t_depth += 1
            elif ch == ":" and first_q is not None:
                t_depth -= 1
                if t_depth == 0:
                    true_branch = expr[first_q + 1 : i].strip()
                    false_branch = expr[i + 1 :].strip()
                    if true_branch and false_branch:
                        return true_branch, false_branch
                    return None
        i += 1
    return None


def _resolve_type_str(
    type_str: str,
    typealiases: Optional[Dict[str, str]] = None,
    _seen: Optional[Set[str]] = None,
) -> str:
    t = _strip_balanced_outer_parens(type_str.strip())
    if not t or not typealiases:
        return t
    if _seen is None:
        _seen = set()

    if t.endswith("?") or t.endswith("!"):
        suffix = t[-1]
        inner = _resolve_type_str(t[:-1], typealiases, _seen)
        return f"{inner}{suffix}"

    m_opt = re.match(r"^(?:Swift\s*\.\s*)?Optional\s*<", t)
    if m_opt and _has_matching_closing_angle_at_end(t, m_opt.end() - 1):
        inner = t[m_opt.end() : -1]
        return f"Optional<{_resolve_type_str(inner, typealiases, _seen)}>"

    if t.startswith("[") and _has_matching_closing_bracket_at_end(t, 0):
        inner = t[1:-1].strip()
        colon_idx = _find_top_level_char(inner, ":")
        if colon_idx is not None:
            k_str = _resolve_type_str(inner[:colon_idx], typealiases, _seen)
            v_str = _resolve_type_str(inner[colon_idx + 1 :], typealiases, _seen)
            return f"[{k_str}: {v_str}]"
        return f"[{_resolve_type_str(inner, typealiases, _seen)}]"

    m_arr = re.match(r"^(?:Swift\s*\.\s*)?(Array|ArraySlice|ContiguousArray)\s*<", t)
    if m_arr and _has_matching_closing_angle_at_end(t, m_arr.end() - 1):
        inner = t[m_arr.end() : -1]
        return f"{m_arr.group(1)}<{_resolve_type_str(inner, typealiases, _seen)}>"

    m_dict = re.match(r"^(?:Swift\s*\.\s*)?Dictionary\s*<", t)
    if m_dict and _has_matching_closing_angle_at_end(t, m_dict.end() - 1):
        inner = t[m_dict.end() : -1]
        parts = _split_top_level_commas(inner)
        if len(parts) == 2:
            k_str = _resolve_type_str(parts[0], typealiases, _seen)
            v_str = _resolve_type_str(parts[1], typealiases, _seen)
            return f"Dictionary<{k_str}, {v_str}>"

    if t in typealiases and t not in _seen:
        return _resolve_type_str(typealiases[t], typealiases, _seen | {t})

    return t


def _find_top_level_char(s: str, target_ch: str) -> Optional[int]:
    depth_p = 0
    depth_b = 0
    depth_k = 0
    depth_a = 0
    for idx, ch in enumerate(s):
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p = max(0, depth_p - 1)
        elif ch == "{":
            depth_b += 1
        elif ch == "}":
            depth_b = max(0, depth_b - 1)
        elif ch == "[":
            depth_k += 1
        elif ch == "]":
            depth_k = max(0, depth_k - 1)
        elif ch == "<":
            depth_a += 1
        elif ch == ">":
            if idx > 0 and s[idx - 1] == "-":
                pass
            else:
                depth_a = max(0, depth_a - 1)
        elif ch == target_ch and depth_p == 0 and depth_b == 0 and depth_k == 0 and depth_a == 0:
            return idx
    return None


def _unwrap_optional_type(type_str: str) -> str:
    t = _strip_balanced_outer_parens(type_str.strip())
    while True:
        prev = t
        t = _strip_balanced_outer_parens(t)
        if t.endswith("?") or t.endswith("!"):
            t = t[:-1].strip()
        m_opt = re.match(r"^(?:Swift\s*\.\s*)?Optional\s*<", t)
        if m_opt and _has_matching_closing_angle_at_end(t, m_opt.end() - 1):
            t = t[m_opt.end() : -1].strip()
        if t == prev:
            break
    return t


def _is_data_type_str(type_str: str, typealiases: Optional[Dict[str, str]] = None) -> bool:
    t = _unwrap_optional_type(_resolve_type_str(type_str, typealiases))
    return bool(_DATA_TYPE_RE.match(t))


def _is_data_dict_type_str(type_str: str, typealiases: Optional[Dict[str, str]] = None) -> bool:
    t = _unwrap_optional_type(_resolve_type_str(type_str, typealiases))
    if t.startswith("[") and _has_matching_closing_bracket_at_end(t, 0):
        inner = t[1:-1].strip()
        colon_idx = _find_top_level_char(inner, ":")
        if colon_idx is not None:
            return _is_data_type_str(inner[colon_idx + 1 :], typealiases)
        return False
    m_dict = re.match(r"^(?:Swift\s*\.\s*)?Dictionary\s*<", t)
    if m_dict and _has_matching_closing_angle_at_end(t, m_dict.end() - 1):
        inner = t[m_dict.end() : -1].strip()
        parts = _split_top_level_commas(inner)
        if len(parts) == 2:
            return _is_data_type_str(parts[1], typealiases)
    return False


def _is_data_collection_type_str(type_str: str, typealiases: Optional[Dict[str, str]] = None) -> bool:
    t = _unwrap_optional_type(_resolve_type_str(type_str, typealiases))
    if t.startswith("[") and _has_matching_closing_bracket_at_end(t, 0):
        inner = t[1:-1].strip()
        colon_idx = _find_top_level_char(inner, ":")
        if colon_idx is not None:
            return _is_data_type_str(inner[colon_idx + 1 :], typealiases)
        return _is_data_type_str(inner, typealiases)
    m_arr = re.match(r"^(?:Swift\s*\.\s*)?(?:Array|ArraySlice|ContiguousArray|Set)\s*<", t)
    if m_arr and _has_matching_closing_angle_at_end(t, m_arr.end() - 1):
        inner = t[m_arr.end() : -1].strip()
        return _is_data_type_str(inner, typealiases)
    m_dict = re.match(r"^(?:Swift\s*\.\s*)?Dictionary\s*<", t)
    if m_dict and _has_matching_closing_angle_at_end(t, m_dict.end() - 1):
        inner = t[m_dict.end() : -1].strip()
        parts = _split_top_level_commas(inner)
        if len(parts) == 2:
            return _is_data_type_str(parts[1], typealiases)
    return False


def _parse_closure_type_param_hints(
    type_str: str,
    typealiases: Optional[Dict[str, str]] = None,
) -> Optional[List[str]]:
    t = _unwrap_optional_type(_resolve_type_str(type_str, typealiases))
    while True:
        stripped = re.sub(
            r"^(?:@(?:escaping|autoclosure|Sendable)\s+|(?:inout|borrowing|consuming|isolated|sending)\s+)",
            "",
            t,
        )
        if stripped == t:
            break
        t = stripped.strip()
    if not t.startswith("("):
        return None
    depth = 0
    close_idx = -1
    for idx, ch in enumerate(t):
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                close_idx = idx
                break
    if close_idx == -1:
        return None
    tail = t[close_idx + 1 :].strip()
    if not re.match(r"^(?:(?:async|throws|rethrows)\s+)*->", tail):
        return None
    inner = t[1:close_idx].strip()
    if not inner:
        return []
    hints: List[str] = []
    for p in _split_top_level_commas(inner):
        pt = p.strip()
        if _is_data_type_str(pt, typealiases):
            hints.append("Data")
        elif _is_data_dict_type_str(pt, typealiases):
            hints.append("DataDict")
        elif _is_data_collection_type_str(pt, typealiases):
            hints.append("DataCollection")
        else:
            hints.append("NonData")
    return hints


def _is_non_data_type_str(type_str: str, typealiases: Optional[Dict[str, str]] = None) -> bool:
    t = _unwrap_optional_type(_resolve_type_str(type_str, typealiases))
    return bool(_NON_DATA_TYPE_RE.match(t))


def _extract_named_type_str(type_str: str, typealiases: Optional[Dict[str, str]] = None) -> Optional[str]:
    t = _unwrap_optional_type(_resolve_type_str(type_str, typealiases))
    m = re.match(r"^(?:[A-Za-z_]\w*\s*\.\s*)?([A-Za-z_]\w*)(?:\s*[?!])?$", t)
    if not m:
        return None
    name = m.group(1)
    if name in _BUILTIN_NON_RECORD_TYPES:
        return None
    return name


def _parse_single_param(
    raw_param: str,
    data_out: Set[str],
    non_data_out: Set[str],
    types_out: Dict[str, str],
    data_col_out: Optional[Set[str]] = None,
    typealiases: Optional[Dict[str, str]] = None,
    data_dict_out: Optional[Set[str]] = None,
    closure_hints_out: Optional[List[Optional[List[str]]]] = None,
) -> None:
    lhs = _split_top_level_equals(raw_param).strip()
    if not lhs or ":" not in lhs:
        return
    m = re.match(r"^(?:_\s+|[A-Za-z_]\w*\s+)?([A-Za-z_]\w*)\s*:\s*(.+)$", lhs)
    if not m:
        return
    name = m.group(1)
    type_str = m.group(2).strip()
    # Strip parameter modifiers / attributes
    while True:
        stripped = re.sub(r"^(?:@(?:escaping|autoclosure|Sendable)\s+|(?:inout|borrowing|consuming|isolated)\s+)", "", type_str)
        if stripped == type_str:
            break
        type_str = stripped.strip()

    if closure_hints_out is not None:
        ch = _parse_closure_type_param_hints(type_str, typealiases)
        if ch is not None:
            closure_hints_out.append(ch)

    if _is_data_type_str(type_str, typealiases):
        data_out.add(name)
        non_data_out.discard(name)
        if data_col_out is not None:
            data_col_out.discard(name)
        if data_dict_out is not None:
            data_dict_out.discard(name)
    elif _is_non_data_type_str(type_str, typealiases):
        non_data_out.add(name)
        data_out.discard(name)
        if data_col_out is not None:
            if _is_data_collection_type_str(type_str, typealiases):
                data_col_out.add(name)
                if data_dict_out is not None:
                    if _is_data_dict_type_str(type_str, typealiases):
                        data_dict_out.add(name)
                    else:
                        data_dict_out.discard(name)
            else:
                data_col_out.discard(name)
                if data_dict_out is not None:
                    data_dict_out.discard(name)
    else:
        named = _extract_named_type_str(type_str, typealiases)
        if named:
            types_out[name] = named


def _scan_type_and_rhs(stmt: str, pos: int) -> Tuple[Optional[str], Optional[str], int]:
    n = len(stmt)
    while pos < n and stmt[pos].isspace():
        pos += 1

    type_ann: Optional[str] = None
    if pos < n and stmt[pos] == ":":
        pos += 1
        t_start = pos
        depth_p = 0
        depth_b = 0
        depth_k = 0
        depth_a = 0
        while pos < n:
            ch = stmt[pos]
            if ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == "{":
                if depth_p == 0 and depth_b == 0 and depth_k == 0 and depth_a == 0:
                    break
                depth_b += 1
            elif ch == "}":
                depth_b = max(0, depth_b - 1)
            elif ch == "[":
                depth_k += 1
            elif ch == "]":
                depth_k = max(0, depth_k - 1)
            elif ch == "<":
                depth_a += 1
            elif ch == ">":
                if pos > 0 and stmt[pos - 1] == "-":
                    pass
                else:
                    depth_a = max(0, depth_a - 1)
            elif depth_p == 0 and depth_b == 0 and depth_k == 0 and depth_a == 0:
                if ch in ("=", ",", ";", "\n"):
                    break
                if (ch == "e" and stmt.startswith("else", pos) and (pos == 0 or not (stmt[pos - 1].isalnum() or stmt[pos - 1] == "_")) and (pos + 4 == n or not (stmt[pos + 4].isalnum() or stmt[pos + 4] == "_"))):
                    break
                if (ch == "w" and stmt.startswith("where", pos) and (pos == 0 or not (stmt[pos - 1].isalnum() or stmt[pos - 1] == "_")) and (pos + 5 == n or not (stmt[pos + 5].isalnum() or stmt[pos + 5] == "_"))):
                    break
            pos += 1
        type_ann = stmt[t_start:pos].strip() or None
        while pos < n and stmt[pos].isspace():
            pos += 1

    rhs_expr: Optional[str] = None
    if pos < n and stmt[pos] == "=" and (pos + 1 >= n or stmt[pos + 1] != "="):
        pos += 1
        r_start = pos
        depth_p = 0
        depth_b = 0
        depth_k = 0
        while pos < n:
            ch = stmt[pos]
            if ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == "{":
                if depth_p == 0 and depth_b == 0 and depth_k == 0:
                    break
                depth_b += 1
            elif ch == "}":
                depth_b = max(0, depth_b - 1)
            elif ch == "[":
                depth_k += 1
            elif ch == "]":
                depth_k = max(0, depth_k - 1)
            elif depth_p == 0 and depth_b == 0 and depth_k == 0:
                if ch in (",", ";", "\n"):
                    break
                if (ch == "e" and stmt.startswith("else", pos) and (pos == 0 or not (stmt[pos - 1].isalnum() or stmt[pos - 1] == "_")) and (pos + 4 == n or not (stmt[pos + 4].isalnum() or stmt[pos + 4] == "_"))):
                    break
                if (ch == "w" and stmt.startswith("where", pos) and (pos == 0 or not (stmt[pos - 1].isalnum() or stmt[pos - 1] == "_")) and (pos + 5 == n or not (stmt[pos + 5].isalnum() or stmt[pos + 5] == "_"))):
                    break
            pos += 1
        rhs_expr = stmt[r_start:pos].strip() or None

    return type_ann, rhs_expr, pos


def _iter_let_var_decls(stmt: str) -> List[Tuple[str, Optional[str], Optional[str]]]:
    """Extract (name, type_annotation, rhs_expr) from let/var declarations in a statement."""
    results: List[Tuple[str, Optional[str], Optional[str]]] = []
    for m in re.finditer(r"\b(?:let|var)\s+([A-Za-z_]\w*)", stmt):
        start = m.start()
        if start > 0 and stmt[start - 1] == ".":
            continue
        name = m.group(1)
        type_ann, rhs_expr, _ = _scan_type_and_rhs(stmt, m.end())
        results.append((name, type_ann, rhs_expr))
    return results


def _iter_tuple_let_var_decls(stmt: str) -> List[Tuple[str, Optional[str], Optional[str]]]:
    """Extract (tuple_pattern_str, type_annotation, rhs_expr) from 'let (a, b) = ...' declarations."""
    results: List[Tuple[str, Optional[str], Optional[str]]] = []
    n = len(stmt)
    for m in re.finditer(r"\b(?:let|var)\s*\(", stmt):
        start = m.start()
        if start > 0 and stmt[start - 1] == ".":
            continue
        open_idx = m.end() - 1
        depth = 0
        pos = open_idx
        while pos < n:
            if stmt[pos] == "(":
                depth += 1
            elif stmt[pos] == ")":
                depth -= 1
                if depth == 0:
                    pos += 1
                    break
            pos += 1
        if depth != 0:
            continue
        pat_str = stmt[open_idx:pos].strip()
        type_ann, rhs_expr, _ = _scan_type_and_rhs(stmt, pos)
        results.append((pat_str, type_ann, rhs_expr))
    return results


def _extract_case_clauses_from_cond(stmt: str) -> List[Tuple[str, str]]:
    """Extract (pattern, rhs_expr) from 'if/guard/while case <pat> = <rhs>' clauses."""
    s = stmt.strip()
    m_prefix = re.match(r"^(?:else\s+if|if|guard|while)\s+(.+)$", s)
    if not m_prefix:
        return []
    body = m_prefix.group(1).strip()
    if s.startswith("guard"):
        body = re.sub(r"\s+else\s*$", "", body).strip()

    results: List[Tuple[str, str]] = []
    for clause in _split_top_level_commas(body):
        m_case = re.match(r"^case\s+(.+)$", clause.strip())
        if not m_case:
            continue
        case_body = m_case.group(1).strip()
        # Strip trailing top-level 'where ...'
        # Find top-level '=' (not ==, !=, <=, >=)
        depth_p = 0
        depth_b = 0
        depth_k = 0
        eq_idx: Optional[int] = None
        cn = len(case_body)
        for idx, ch in enumerate(case_body):
            if ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == "{":
                depth_b += 1
            elif ch == "}":
                depth_b = max(0, depth_b - 1)
            elif ch == "[":
                depth_k += 1
            elif ch == "]":
                depth_k = max(0, depth_k - 1)
            elif ch == "=" and depth_p == 0 and depth_b == 0 and depth_k == 0:
                prev_c = case_body[idx - 1] if idx > 0 else ""
                next_c = case_body[idx + 1] if idx + 1 < cn else ""
                if prev_c not in ("=", "!", "<", ">") and next_c != "=":
                    eq_idx = idx
                    break
        if eq_idx is not None:
            pat = case_body[:eq_idx].strip()
            rhs = case_body[eq_idx + 1 :].strip()
            # Strip trailing top-level 'where ...' from rhs if present
            rhs = _strip_trailing_top_level_where(rhs)
            if pat and rhs:
                results.append((pat, rhs))
    return results


def _strip_trailing_top_level_where(expr: str) -> str:
    depth_p = 0
    depth_b = 0
    depth_k = 0
    n = len(expr)
    i = 0
    while i < n:
        ch = expr[i]
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p = max(0, depth_p - 1)
        elif ch == "{":
            depth_b += 1
        elif ch == "}":
            depth_b = max(0, depth_b - 1)
        elif ch == "[":
            depth_k += 1
        elif ch == "]":
            depth_k = max(0, depth_k - 1)
        elif (
            ch == "w"
            and depth_p == 0
            and depth_b == 0
            and depth_k == 0
            and expr.startswith("where", i)
            and (i == 0 or not (expr[i - 1].isalnum() or expr[i - 1] == "_"))
            and (i + 5 == n or not (expr[i + 5].isalnum() or expr[i + 5] == "_"))
        ):
            return expr[:i].strip()
        i += 1
    return expr.strip()


def _analyze_plugin_file_rule_4(
    path: pathlib.Path,
    rel: pathlib.Path,
    module_types: _Rule4ModuleTypes,
    collect_only: bool = False,
) -> List[str]:
    violations: List[str] = []
    code_lines = strip_swift_comments_and_strings(path.read_text(encoding="utf-8"))
    code = "\n".join(code_lines)

    for_bytes_re = re.compile(r"\bfor\s+(?:let\s+)?([A-Za-z_]\w*)\s+in\s+")
    for_in_stmt_re = re.compile(r"^\s*for\s+(?:case\s+)?(.+?)\s+in\s+(.+)$", re.DOTALL)
    type_decl_re = re.compile(r"\b(?:struct|class|enum|actor|extension|protocol)\s+([A-Za-z_]\w*)\b")
    subdata_call_re = re.compile(r"\.\s*subdata\s*\(")
    cond_binding_prefix_re = re.compile(r"^(?:if|else\s+if|while)\b")
    guard_binding_prefix_re = re.compile(r"^guard\b")
    non_func_decl_reset_re = re.compile(
        r"^(?:@(?:[A-Za-z_]\w*(?:\([^)]*\))?)\s+)*"
        r"(?:(?:public|private|fileprivate|internal|package|open|static|class)\s+)*"
        r"(?:var|let|struct|class|enum|actor|protocol|extension|typealias|import)\b"
    )

    stack: List[_Rule4ScopeFrame] = [_Rule4ScopeFrame()]
    file_data_fields: Set[str] = set()
    file_non_data_fields: Set[str] = set()
    file_data_collection_fields: Set[str] = set()
    file_data_dict_fields: Set[str] = set()

    def active_typealiases() -> Dict[str, str]:
        merged = dict(module_types.typealiases)
        for frame in stack:
            if frame.typealiases:
                merged.update(frame.typealiases)
        return merged

    def resolve_is_data(name: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        is_dollar = name.startswith("$")
        if extra_frame is not None:
            if name in extra_frame.non_data_vars:
                return False
            if name in extra_frame.data_vars:
                return True
            if is_dollar and (extra_frame.is_closure_scope or extra_frame.is_func_scope):
                return False
        for frame in reversed(stack):
            if name in frame.non_data_vars:
                return False
            if name in frame.data_vars:
                return True
            if is_dollar and (frame.is_closure_scope or frame.is_func_scope):
                return False
        return False

    def resolve_is_data_collection(name: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        is_dollar = name.startswith("$")
        if extra_frame is not None:
            if name in extra_frame.data_collection_vars:
                return True
            if name in extra_frame.data_vars or name in extra_frame.non_data_vars or name in extra_frame.var_types:
                return False
            if is_dollar and (extra_frame.is_closure_scope or extra_frame.is_func_scope):
                return False
        for frame in reversed(stack):
            if name in frame.data_collection_vars:
                return True
            if name in frame.data_vars or name in frame.non_data_vars or name in frame.var_types:
                return False
            if is_dollar and (frame.is_closure_scope or frame.is_func_scope):
                return False
        return False

    def resolve_is_data_dict(name: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        is_dollar = name.startswith("$")
        if extra_frame is not None:
            if name in extra_frame.data_dict_vars:
                return True
            if name in extra_frame.data_vars or name in extra_frame.non_data_vars or name in extra_frame.var_types:
                return False
            if is_dollar and (extra_frame.is_closure_scope or extra_frame.is_func_scope):
                return False
        for frame in reversed(stack):
            if name in frame.data_dict_vars:
                return True
            if name in frame.data_vars or name in frame.non_data_vars or name in frame.var_types:
                return False
            if is_dollar and (frame.is_closure_scope or frame.is_func_scope):
                return False
        return False

    def resolve_var_type(name: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> Optional[str]:
        is_dollar = name.startswith("$")
        if extra_frame is not None:
            if name in extra_frame.var_types:
                return extra_frame.var_types[name]
            if name in extra_frame.data_vars or name in extra_frame.non_data_vars:
                return None
            if is_dollar and (extra_frame.is_closure_scope or extra_frame.is_func_scope):
                return None
        for frame in reversed(stack):
            if name in frame.var_types:
                return frame.var_types[name]
            if name in frame.data_vars or name in frame.non_data_vars:
                return None
            if is_dollar and (frame.is_closure_scope or frame.is_func_scope):
                return None
        return None

    def resolve_static_type_name(recv: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> Optional[str]:
        if extra_frame is not None:
            if recv in extra_frame.data_vars or recv in extra_frame.non_data_vars or recv in extra_frame.var_types:
                return None
        for frame in reversed(stack):
            if recv in frame.data_vars or recv in frame.non_data_vars or recv in frame.var_types:
                return None
        resolved = _unwrap_optional_type(_resolve_type_str(recv, active_typealiases()))
        if (
            resolved in module_types.type_data_fields
            or resolved in module_types.type_non_data_fields
            or resolved in module_types.type_data_collection_fields
            or resolved in module_types.type_var_types
        ):
            return resolved
        return None

    def resolve_member_type(recv: str, field_name: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> Optional[str]:
        if recv == "self":
            for frame in reversed(stack):
                if frame.is_type_scope and frame.type_name:
                    t = module_types.type_var_types.get(frame.type_name, {}).get(field_name)
                    if t:
                        return t
                    if field_name in frame.var_types:
                        return frame.var_types[field_name]
            return None
        recv_type = resolve_var_type(recv, extra_frame=extra_frame) or resolve_static_type_name(recv, extra_frame=extra_frame)
        if recv_type:
            return module_types.type_var_types.get(recv_type, {}).get(field_name)
        return None

    def resolve_member_is_data(recv: str, field_name: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        if recv == "self":
            for frame in reversed(stack):
                if frame.is_type_scope:
                    if field_name in frame.non_data_vars:
                        return False
                    if field_name in frame.data_vars:
                        return True
                    if frame.type_name:
                        if field_name in module_types.type_non_data_fields.get(frame.type_name, set()):
                            return False
                        if field_name in module_types.type_data_fields.get(frame.type_name, set()):
                            return True
            if field_name == "data" and "data" not in file_non_data_fields:
                return True
            return False

        recv_type = resolve_var_type(recv, extra_frame=extra_frame) or resolve_static_type_name(recv, extra_frame=extra_frame)
        if recv_type == "__DataPair__":
            return field_name in ("1", "value", "element")
        if recv_type:
            if field_name in module_types.type_non_data_fields.get(recv_type, set()):
                return False
            if field_name in module_types.type_data_fields.get(recv_type, set()):
                return True
            return False
        if field_name in file_non_data_fields and field_name not in file_data_fields:
            return False
        if field_name in file_data_fields:
            return True
        if field_name == "data" and "data" not in file_non_data_fields:
            return True
        return False

    def resolve_member_is_data_collection(recv: str, field_name: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        if recv == "self":
            for frame in reversed(stack):
                if frame.is_type_scope:
                    if field_name in frame.data_collection_vars:
                        return True
                    if frame.type_name and field_name in module_types.type_data_collection_fields.get(frame.type_name, set()):
                        return True
            return False
        recv_type = resolve_var_type(recv, extra_frame=extra_frame) or resolve_static_type_name(recv, extra_frame=extra_frame)
        if recv_type:
            return field_name in module_types.type_data_collection_fields.get(recv_type, set())
        return field_name in file_data_collection_fields

    def resolve_member_is_data_dict(recv: str, field_name: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        if recv == "self":
            for frame in reversed(stack):
                if frame.is_type_scope:
                    if field_name in frame.data_dict_vars:
                        return True
                    if frame.type_name and field_name in module_types.type_data_dict_fields.get(frame.type_name, set()):
                        return True
            return False
        recv_type = resolve_var_type(recv, extra_frame=extra_frame) or resolve_static_type_name(recv, extra_frame=extra_frame)
        if recv_type:
            return field_name in module_types.type_data_dict_fields.get(recv_type, set())
        return field_name in file_data_dict_fields

    def clean_expr(raw: str) -> str:
        s = raw.strip()
        while True:
            prev = s
            s = re.sub(r"^(?:try[?!]?|await)\s+", "", s).strip()
            s = _strip_balanced_outer_parens(s)
            if len(s) >= 2 and s[-1] in ("!", "?") and not s.endswith("??"):
                s = s[:-1].strip()
                s = _strip_balanced_outer_parens(s)
            if s == prev:
                break
        return s

    def expr_type(raw: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> Optional[str]:
        s = clean_expr(raw)
        if not s:
            return None
        if re.fullmatch(r"[A-Za-z_]\w*", s):
            return resolve_var_type(s, extra_frame=extra_frame)
        m_call = re.match(r"^([A-Za-z_]\w*)\s*\(", s)
        if m_call and _has_matching_closing_paren_at_end(s, m_call.end() - 1):
            fname = m_call.group(1)
            if fname in module_types.func_return_types:
                ret = module_types.func_return_types[fname]
                return None if ret in ("Data", "DataCollection") else ret
            if fname not in _BUILTIN_NON_RECORD_TYPES:
                return _extract_named_type_str(fname, active_typealiases())
            return None
        split_dot = _split_last_top_level_dot(s)
        if split_dot:
            base, tail = split_dot
            if re.fullmatch(r"[A-Za-z_]\w*", tail):
                if re.fullmatch(r"[A-Za-z_]\w*", base):
                    return resolve_member_type(base, tail, extra_frame=extra_frame)
                bt = expr_type(base, extra_frame=extra_frame)
                if bt:
                    return module_types.type_var_types.get(bt, {}).get(tail)
        return None

    def expr_is_data_dict(raw: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        s = clean_expr(raw)
        if not s:
            return False
        aliases = active_typealiases()

        nc = _split_top_level_nil_coalesce(s)
        if nc:
            return expr_is_data_dict(nc[0], extra_frame=extra_frame) or expr_is_data_dict(nc[1], extra_frame=extra_frame)

        tern = _split_top_level_ternary(s)
        if tern:
            return expr_is_data_dict(tern[0], extra_frame=extra_frame) or expr_is_data_dict(tern[1], extra_frame=extra_frame)

        m_cast = re.search(r"\s+as[?!]?\s+(.+)$", s)
        if m_cast and _is_data_dict_type_str(m_cast.group(1), aliases):
            return True

        if s.startswith("[") and _has_matching_closing_bracket_at_end(s, 0):
            inner = s[1:-1].strip()
            if not inner or inner == ":":
                return False
            for elem in _split_top_level_commas(inner):
                colon_idx = _find_top_level_char(elem, ":")
                if colon_idx is not None:
                    val_expr = elem[colon_idx + 1 :].strip()
                    if expr_is_data(val_expr, extra_frame=extra_frame):
                        return True
            return False

        if s.startswith("["):
            m_init = re.search(r"\]\s*\(", s)
            if m_init and _has_matching_closing_paren_at_end(s, m_init.end() - 1):
                type_part = s[: m_init.start() + 1].strip()
                if _is_data_dict_type_str(type_part, aliases):
                    return True

        m_dict_init = re.match(r"^(?:Swift\s*\.\s*)?Dictionary\s*<", s)
        if m_dict_init:
            close_a = _find_matching_angle(s, m_dict_init.end() - 1)
            if close_a is not None and close_a + 1 < len(s):
                rest_after = s[close_a + 1 :].strip()
                if rest_after.startswith("(") and _has_matching_closing_paren_at_end(rest_after, 0):
                    if _is_data_dict_type_str(s[: close_a + 1], aliases):
                        return True

        if _IDENT_OR_DOLLAR_RE.fullmatch(s):
            return resolve_is_data_dict(s, extra_frame=extra_frame)

        split_dot = _split_last_top_level_dot(s)
        if split_dot:
            base, tail = split_dot
            if re.fullmatch(r"[A-Za-z_]\w*", tail):
                if _IDENT_OR_DOLLAR_RE.fullmatch(base):
                    return resolve_member_is_data_dict(base, tail, extra_frame=extra_frame)
                bt = expr_type(base, extra_frame=extra_frame)
                if bt:
                    return tail in module_types.type_data_dict_fields.get(bt, set())
        return False

    def expr_is_enumerated_data_collection(raw: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        s = clean_expr(raw)
        if not s:
            return False
        split_dot = _split_last_top_level_dot(s)
        if split_dot:
            base, tail = split_dot
            if re.match(r"^enumerated\s*\(\s*\)$", tail):
                return expr_is_data_collection(base, extra_frame=extra_frame) and not expr_is_data_dict(base, extra_frame=extra_frame)
        return False

    def expr_is_data_collection(raw: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        s = clean_expr(raw)
        if not s:
            return False
        aliases = active_typealiases()

        nc = _split_top_level_nil_coalesce(s)
        if nc:
            return expr_is_data_collection(nc[0], extra_frame=extra_frame) or expr_is_data_collection(nc[1], extra_frame=extra_frame)

        tern = _split_top_level_ternary(s)
        if tern:
            return expr_is_data_collection(tern[0], extra_frame=extra_frame) or expr_is_data_collection(tern[1], extra_frame=extra_frame)

        m_cast = re.search(r"\s+as[?!]?\s+(.+)$", s)
        if m_cast and _is_data_collection_type_str(m_cast.group(1), aliases):
            return True

        if s.startswith("[") and _has_matching_closing_bracket_at_end(s, 0):
            inner = s[1:-1].strip()
            if not inner or inner == ":":
                return False
            for elem in _split_top_level_commas(inner):
                colon_idx = _find_top_level_char(elem, ":")
                val_expr = elem[colon_idx + 1 :].strip() if colon_idx is not None else elem.strip()
                if expr_is_data(val_expr, extra_frame=extra_frame):
                    return True
            return False

        if s.startswith("["):
            m_init = re.search(r"\]\s*\(", s)
            if m_init and _has_matching_closing_paren_at_end(s, m_init.end() - 1):
                type_part = s[: m_init.start() + 1].strip()
                if _is_data_collection_type_str(type_part, aliases):
                    return True

        m_gen_init = re.match(r"^(?:Swift\s*\.\s*)?(?:Array|ArraySlice|ContiguousArray|Set|Dictionary)\s*<", s)
        if m_gen_init:
            close_a = _find_matching_angle(s, m_gen_init.end() - 1)
            if close_a is not None and close_a + 1 < len(s):
                rest_after = s[close_a + 1 :].strip()
                if rest_after.startswith("(") and _has_matching_closing_paren_at_end(rest_after, 0):
                    if _is_data_collection_type_str(s[: close_a + 1], aliases):
                        return True

        if _IDENT_OR_DOLLAR_RE.fullmatch(s):
            return resolve_is_data_collection(s, extra_frame=extra_frame)

        m_call = re.match(r"^([A-Za-z_]\w*)\s*\(", s)
        if m_call and _has_matching_closing_paren_at_end(s, m_call.end() - 1):
            fname = m_call.group(1)
            return module_types.func_return_types.get(fname) == "DataCollection"

        sub = _split_trailing_subscript(s)
        if sub:
            base, idx_expr = sub
            if ".." in idx_expr:
                return expr_is_data_collection(base, extra_frame=extra_frame)
            return False

        split_dot = _split_last_top_level_dot(s)
        if split_dot:
            base, tail = split_dot
            m_tail_call = re.match(r"^([A-Za-z_]\w*)\s*\(", tail)
            if m_tail_call and _has_matching_closing_paren_at_end(tail, m_tail_call.end() - 1):
                method = m_tail_call.group(1)
                if method in ("dropFirst", "dropLast", "prefix", "suffix", "reversed", "sorted"):
                    return expr_is_data_collection(base, extra_frame=extra_frame)
                if module_types.func_return_types.get(method) == "DataCollection":
                    return True
                return False
            if re.fullmatch(r"[A-Za-z_]\w*", tail):
                if tail == "values" and expr_is_data_dict(base, extra_frame=extra_frame):
                    return True
                if _IDENT_OR_DOLLAR_RE.fullmatch(base):
                    return resolve_member_is_data_collection(base, tail, extra_frame=extra_frame)
                bt = expr_type(base, extra_frame=extra_frame)
                if bt:
                    return tail in module_types.type_data_collection_fields.get(bt, set())
        return False

    def expr_is_data(raw: str, extra_frame: Optional[_Rule4ScopeFrame] = None) -> bool:
        s = clean_expr(raw)
        if not s:
            return False
        aliases = active_typealiases()

        # Explicit Data cast: expr as Data / as? Data / as! Data
        m_cast = re.search(r"\s+as[?!]?\s+(.+)$", s)
        if m_cast and _is_data_type_str(m_cast.group(1), aliases):
            return True

        # Nil coalescing: a ?? b
        nc = _split_top_level_nil_coalesce(s)
        if nc:
            return expr_is_data(nc[0], extra_frame=extra_frame) or expr_is_data(nc[1], extra_frame=extra_frame)

        # Ternary expression: cond ? a : b
        tern = _split_top_level_ternary(s)
        if tern:
            return expr_is_data(tern[0], extra_frame=extra_frame) or expr_is_data(tern[1], extra_frame=extra_frame)

        # Subscript on a collection of Data: arr[0] (not range slice arr[0..<2])
        # Note: Dictionary [K: Data][key] returns Data? (except range/dict slices)
        sub = _split_trailing_subscript(s)
        if sub:
            base, idx_expr = sub
            if ".." not in idx_expr and expr_is_data_collection(base, extra_frame=extra_frame):
                return True

        # Simple variable identifier (including closure $0, $1, ...)
        if _IDENT_OR_DOLLAR_RE.fullmatch(s):
            return resolve_is_data(s, extra_frame=extra_frame)

        # Direct constructor / function call: Data(...), Bytes(...), funcReturningData(...)
        m_call = re.match(r"^([A-Za-z_]\w*)\s*\(", s)
        if m_call and _has_matching_closing_paren_at_end(s, m_call.end() - 1):
            fname = m_call.group(1)
            if _is_data_type_str(fname, aliases):
                return True
            if module_types.func_return_types.get(fname) == "Data":
                return True
            return False

        # Chained dot expression: base.tail
        split_dot = _split_last_top_level_dot(s)
        if split_dot:
            base, tail = split_dot
            m_tail_call = re.match(r"^([A-Za-z_]\w*)\s*\(", tail)
            if m_tail_call and _has_matching_closing_paren_at_end(tail, m_tail_call.end() - 1):
                method = m_tail_call.group(1)
                if method == "subdata":
                    return True
                if method in ("dropFirst", "dropLast", "prefix", "suffix"):
                    return expr_is_data(base, extra_frame=extra_frame)
                if method == "init" and _is_data_type_str(base, aliases):
                    return True
                if base == "Foundation" and method == "Data":
                    return True
                if module_types.func_return_types.get(method) == "Data":
                    return True
                return False

            if re.fullmatch(r"(?:[A-Za-z_]\w*|\d+)", tail):
                if tail in ("first", "last") and expr_is_data_collection(base, extra_frame=extra_frame) and not expr_is_data_dict(base, extra_frame=extra_frame):
                    return True
                if tail in ("randomElement",):
                    return False
                if _IDENT_OR_DOLLAR_RE.fullmatch(base):
                    return resolve_member_is_data(base, tail, extra_frame=extra_frame)
                bt = expr_type(base, extra_frame=extra_frame)
                if bt:
                    if tail in module_types.type_non_data_fields.get(bt, set()):
                        return False
                    if tail in module_types.type_data_fields.get(bt, set()):
                        return True
                return False

        return False

    def bind_single_var(
        target: _Rule4ScopeFrame,
        name: str,
        type_ann: Optional[str],
        rhs_expr: Optional[str],
        extra: Optional[_Rule4ScopeFrame] = None,
        track_case: bool = False,
    ) -> None:
        if not name or name == "_" or not re.fullmatch(r"[A-Za-z_]\w*", name):
            return
        aliases = active_typealiases()
        classified = False
        if type_ann is not None:
            if _is_non_data_type_str(type_ann, aliases):
                target.non_data_vars.add(name)
                target.data_vars.discard(name)
                if _is_data_collection_type_str(type_ann, aliases):
                    target.data_collection_vars.add(name)
                    if _is_data_dict_type_str(type_ann, aliases):
                        target.data_dict_vars.add(name)
                    else:
                        target.data_dict_vars.discard(name)
                else:
                    target.data_collection_vars.discard(name)
                    target.data_dict_vars.discard(name)
                if target.is_type_scope and target.type_name:
                    module_types.type_non_data_fields.setdefault(target.type_name, set()).add(name)
                    file_non_data_fields.add(name)
                    if _is_data_collection_type_str(type_ann, aliases):
                        module_types.type_data_collection_fields.setdefault(target.type_name, set()).add(name)
                        file_data_collection_fields.add(name)
                        if _is_data_dict_type_str(type_ann, aliases):
                            module_types.type_data_dict_fields.setdefault(target.type_name, set()).add(name)
                            file_data_dict_fields.add(name)
                classified = True
            elif _is_data_type_str(type_ann, aliases):
                target.data_vars.add(name)
                target.non_data_vars.discard(name)
                target.data_collection_vars.discard(name)
                target.data_dict_vars.discard(name)
                if target.is_type_scope and target.type_name:
                    module_types.type_data_fields.setdefault(target.type_name, set()).add(name)
                    file_data_fields.add(name)
                classified = True
            else:
                named = _extract_named_type_str(type_ann, aliases)
                if named:
                    target.var_types[name] = named
                    if target.is_type_scope and target.type_name:
                        module_types.type_var_types.setdefault(target.type_name, {})[name] = named
                    classified = True

        if not classified and rhs_expr is not None:
            rhs_clean = clean_expr(rhs_expr)
            if re.match(r"^(?:Array(?:Slice)?\s*\(|\[)", rhs_clean):
                target.non_data_vars.add(name)
                target.data_vars.discard(name)
                is_col = expr_is_data_collection(rhs_expr, extra_frame=extra)
                is_dict = is_col and expr_is_data_dict(rhs_expr, extra_frame=extra)
                if is_col:
                    target.data_collection_vars.add(name)
                else:
                    target.data_collection_vars.discard(name)
                if is_dict:
                    target.data_dict_vars.add(name)
                else:
                    target.data_dict_vars.discard(name)
                if target.is_type_scope and target.type_name:
                    module_types.type_non_data_fields.setdefault(target.type_name, set()).add(name)
                    file_non_data_fields.add(name)
                    if is_col:
                        module_types.type_data_collection_fields.setdefault(target.type_name, set()).add(name)
                        file_data_collection_fields.add(name)
                    if is_dict:
                        module_types.type_data_dict_fields.setdefault(target.type_name, set()).add(name)
                        file_data_dict_fields.add(name)
            elif expr_is_data_collection(rhs_expr, extra_frame=extra):
                is_dict = expr_is_data_dict(rhs_expr, extra_frame=extra)
                target.non_data_vars.add(name)
                target.data_vars.discard(name)
                target.data_collection_vars.add(name)
                if is_dict:
                    target.data_dict_vars.add(name)
                else:
                    target.data_dict_vars.discard(name)
                if target.is_type_scope and target.type_name:
                    module_types.type_non_data_fields.setdefault(target.type_name, set()).add(name)
                    module_types.type_data_collection_fields.setdefault(target.type_name, set()).add(name)
                    file_non_data_fields.add(name)
                    file_data_collection_fields.add(name)
                    if is_dict:
                        module_types.type_data_dict_fields.setdefault(target.type_name, set()).add(name)
                        file_data_dict_fields.add(name)
            elif expr_is_data(rhs_expr, extra_frame=extra):
                target.data_vars.add(name)
                target.non_data_vars.discard(name)
                target.data_collection_vars.discard(name)
                target.data_dict_vars.discard(name)
                if target.is_type_scope and target.type_name:
                    module_types.type_data_fields.setdefault(target.type_name, set()).add(name)
                    file_data_fields.add(name)
            else:
                inferred_t = expr_type(rhs_expr, extra_frame=extra)
                if inferred_t:
                    target.var_types[name] = inferred_t
                    if target.is_type_scope and target.type_name:
                        module_types.type_var_types.setdefault(target.type_name, {})[name] = inferred_t

        if track_case:
            target.case_bound_vars.add(name)

    def bind_pattern(
        target: _Rule4ScopeFrame,
        pat: str,
        type_ann: Optional[str],
        rhs_expr: Optional[str],
        extra: Optional[_Rule4ScopeFrame] = None,
        track_case: bool = False,
    ) -> None:
        p = pat.strip()
        while True:
            prev = p
            p = re.sub(r"^(?:let|var)\s+", "", p).strip()
            if p.startswith("(") and _has_matching_closing_paren_at_end(p, 0):
                inner_parts = _split_top_level_commas(p[1:-1])
                if len(inner_parts) == 1:
                    p = inner_parts[0].strip()
            if p == prev:
                break

        if not p or p == "_":
            return

        # Optional sugar: name?
        if p.endswith("?") and re.fullmatch(r"[A-Za-z_]\w*", p[:-1].strip()):
            bind_single_var(target, p[:-1].strip(), type_ann, rhs_expr, extra=extra, track_case=track_case)
            return

        # .some(...) or Optional.some(...)
        m_some = re.match(r"^(?:(?:Swift\s*\.\s*)?Optional\s*)?\.\s*some\s*\(", p)
        if m_some and _has_matching_closing_paren_at_end(p, m_some.end() - 1):
            inner_pat = p[m_some.end() : -1].strip()
            bind_pattern(target, inner_pat, type_ann, rhs_expr, extra=extra, track_case=track_case)
            return

        # Tuple pattern: (p1, p2, ...)
        pat_parts = _split_top_level_tuple(p)
        if pat_parts is not None:
            type_parts = _split_top_level_tuple(type_ann) if type_ann else None
            rhs_raw = re.sub(r"^(?:try[?!]?|await)\s+", "", rhs_expr.strip()).strip() if rhs_expr else None
            rhs_parts = _split_top_level_tuple(rhs_raw) if rhs_raw else None
            for idx, sub_pat in enumerate(pat_parts):
                sub_type = type_parts[idx] if (type_parts and idx < len(type_parts)) else None
                sub_rhs = rhs_parts[idx] if (rhs_parts and idx < len(rhs_parts)) else None
                bind_pattern(target, sub_pat, sub_type, sub_rhs, extra=extra, track_case=track_case)
            return

        if re.fullmatch(r"[A-Za-z_]\w*", p):
            bind_single_var(target, p, type_ann, rhs_expr, extra=extra, track_case=track_case)

    def record_decl_into(target: _Rule4ScopeFrame, stmt: str, skip_case_clauses: bool = False) -> None:
        extra = target if target is not stack[-1] else None
        m_ta = _TYPEALIAS_DECL_RE.match(stmt.strip())
        if m_ta:
            ta_name, ta_target = m_ta.group(1), m_ta.group(2).strip()
            target.typealiases[ta_name] = ta_target
            if target is stack[0] or target.is_type_scope:
                module_types.typealiases[ta_name] = ta_target
            return

        for pat_str, type_ann, rhs_expr in _iter_tuple_let_var_decls(stmt):
            bind_pattern(target, pat_str, type_ann, rhs_expr, extra=extra)

        if not skip_case_clauses:
            for pat_str, rhs_expr in _extract_case_clauses_from_cond(stmt):
                bind_pattern(target, pat_str, None, rhs_expr, extra=extra)

        for name, type_ann, rhs_expr in _iter_let_var_decls(stmt):
            bind_single_var(target, name, type_ann, rhs_expr, extra=extra)

    armed_func_params: Optional[Tuple[Set[str], Set[str], Set[str], Set[str], Dict[str, str]]] = None
    armed_func_name: Optional[str] = None
    pending_block_frame: Optional[_Rule4ScopeFrame] = None
    pending_closure_hints: Optional[List[str]] = None
    pending_type_name: Optional[str] = None
    just_opened_closure = False

    def apply_hint_to_var(frame: _Rule4ScopeFrame, vname: str, hint: str) -> None:
        if not vname or vname == "_":
            return
        if hint == "Data":
            frame.data_vars.add(vname)
            frame.non_data_vars.discard(vname)
            frame.data_collection_vars.discard(vname)
            frame.data_dict_vars.discard(vname)
        elif hint == "__DataPair__":
            frame.var_types[vname] = "__DataPair__"
            frame.non_data_vars.add(vname)
            frame.data_vars.discard(vname)
        elif hint == "DataDict":
            frame.non_data_vars.add(vname)
            frame.data_collection_vars.add(vname)
            frame.data_dict_vars.add(vname)
            frame.data_vars.discard(vname)
        elif hint == "DataCollection":
            frame.non_data_vars.add(vname)
            frame.data_collection_vars.add(vname)
            frame.data_dict_vars.discard(vname)
            frame.data_vars.discard(vname)
        else:
            frame.non_data_vars.add(vname)
            frame.data_vars.discard(vname)
            frame.data_collection_vars.discard(vname)
            frame.data_dict_vars.discard(vname)

    def make_closure_frame(hints: Optional[List[str]]) -> _Rule4ScopeFrame:
        frame = _Rule4ScopeFrame(is_closure_scope=True, closure_param_hints=hints)
        if hints:
            for idx, h in enumerate(hints):
                apply_hint_to_var(frame, f"${idx}", h)
        return frame

    def extract_receiver_before_dot(text: str, dot_pos: int) -> str:
        j = dot_pos - 1
        while j >= 0 and text[j].isspace():
            j -= 1
        if j < 0:
            return ""
        k = j
        while k >= 0:
            c = text[k]
            if c == ")":
                pdepth = 1
                k -= 1
                while k >= 0 and pdepth > 0:
                    if text[k] == ")":
                        pdepth += 1
                    elif text[k] == "(":
                        pdepth -= 1
                    k -= 1
                k_prev = k
                while k >= 0 and text[k].isspace():
                    k -= 1
                if k >= 0 and (text[k].isalnum() or text[k] in "$_`!?.)]"):
                    continue
                k = k_prev
                break
            elif c == "]":
                bdepth = 1
                k -= 1
                while k >= 0 and bdepth > 0:
                    if text[k] == "]":
                        bdepth += 1
                    elif text[k] == "[":
                        bdepth -= 1
                    k -= 1
                k_prev = k
                while k >= 0 and text[k].isspace():
                    k -= 1
                if k >= 0 and (text[k].isalnum() or text[k] in "$_`!?.)]"):
                    continue
                k = k_prev
                break
            elif c.isalnum() or c in "$_`!?.":
                k -= 1
            elif c.isspace():
                p = k
                while p >= 0 and text[p].isspace():
                    p -= 1
                if p >= 0 and text[p] == ".":
                    k = p - 1
                    while k >= 0 and text[k].isspace():
                        k -= 1
                    continue
                after = text[k + 1 : j + 1].lstrip()
                if after.startswith("."):
                    k = p
                    continue
                break
            else:
                break
        return text[k + 1 : j + 1].strip()

    def infer_closure_hints_before_brace(s: str) -> Optional[List[str]]:
        aliases = active_typealiases()
        for _, type_ann, _ in _iter_let_var_decls(s):
            if type_ann:
                ch = _parse_closure_type_param_hints(type_ann, aliases)
                if ch is not None:
                    return ch

        work = s.rstrip()
        if work.endswith("("):
            work = work[:-1].rstrip()
        if work.endswith(","):
            work = work[:-1].rstrip()

        # Check trailing method call with optional (...) args: e.g. arr.map, arr.reduce(0)
        method_check = work
        if method_check.endswith(")"):
            depth = 0
            open_p = -1
            for idx in range(len(method_check) - 1, -1, -1):
                if method_check[idx] == ")":
                    depth += 1
                elif method_check[idx] == "(":
                    depth -= 1
                    if depth == 0:
                        open_p = idx
                        break
            if open_p != -1:
                method_check = method_check[:open_p].rstrip()

        m_meth = re.search(r"\.\s*([A-Za-z_]\w*)$", method_check)
        if m_meth:
            method = m_meth.group(1)
            dot_idx = method_check.rfind(".", 0, m_meth.start() + 1)
            if dot_idx != -1:
                recv = extract_receiver_before_dot(method_check, dot_idx)
                if recv:
                    if method == "mapValues" and expr_is_data_dict(recv):
                        return ["Data"]
                    if method == "reduce":
                        if expr_is_data_dict(recv) or expr_is_enumerated_data_collection(recv):
                            return ["NonData", "__DataPair__"]
                        if expr_is_data_collection(recv):
                            return ["NonData", "Data"]
                    if method in (
                        "map", "compactMap", "flatMap", "forEach", "filter",
                        "first", "last", "contains", "allSatisfy", "drop",
                        "prefix", "sorted", "min", "max", "partition",
                        "removeAll", "firstIndex", "lastIndex",
                    ):
                        if expr_is_data_dict(recv) or expr_is_enumerated_data_collection(recv):
                            return ["__DataPair__"]
                        if expr_is_data_collection(recv):
                            return ["Data"]

        m_fn_call = re.search(r"(?<![A-Za-z0-9_.])([A-Za-z_]\w*)$", method_check)
        if m_fn_call:
            fname = m_fn_call.group(1)
            if fname in module_types.func_closure_params:
                return module_types.func_closure_params[fname]
        return None

    def bind_for_in_vars(target: _Rule4ScopeFrame, pat: str, seq_expr: str) -> None:
        if expr_is_data_dict(seq_expr) or expr_is_enumerated_data_collection(seq_expr):
            pat_clean = pat.strip()
            parts = _split_top_level_tuple(pat_clean)
            if parts is not None and len(parts) >= 2:
                bind_pattern(target, parts[0], "__NonData__", None)
                bind_pattern(target, parts[1], "Data", None)
            else:
                ident = re.sub(r"^(?:let|var)\s+", "", pat_clean).strip()
                if re.fullmatch(r"[A-Za-z_]\w*", ident):
                    target.var_types[ident] = "__DataPair__"
                    target.non_data_vars.add(ident)
                    target.data_vars.discard(ident)
        elif expr_is_data_collection(seq_expr):
            bind_pattern(target, pat, "Data", None)
        else:
            for m_id in re.finditer(r"\b([A-Za-z_]\w*)\b", pat):
                w = m_id.group(1)
                if w not in ("let", "var", "_"):
                    target.non_data_vars.add(w)

    def analyze_statement(stmt: str, line_no: int, before_open_brace: bool = False) -> None:
        nonlocal armed_func_params, armed_func_name, pending_block_frame, pending_closure_hints, pending_type_name, just_opened_closure
        s = stmt.strip()
        if not s:
            return

        # Record function return type if we're right before '{' of a function declaration
        if before_open_brace and armed_func_name is not None:
            m_ret = re.search(r"->\s*(.+?)\s*$", s)
            if m_ret:
                ret_str = m_ret.group(1).strip()
                aliases = active_typealiases()
                if _is_data_type_str(ret_str, aliases):
                    module_types.func_return_types[armed_func_name] = "Data"
                elif _is_data_collection_type_str(ret_str, aliases):
                    module_types.func_return_types[armed_func_name] = "DataCollection"
                else:
                    named_ret = _extract_named_type_str(ret_str, aliases)
                    if named_ret:
                        module_types.func_return_types[armed_func_name] = named_ret
            armed_func_name = None

        # Handle closure parameter header right after '{': e.g. "(data: Data) in ..." or "d in ..." or "_, v in ..."
        if just_opened_closure and re.search(r"\bin\b", s):
            m_in = re.match(r"^(.*?)\bin\b(.*)$", s, re.DOTALL)
            if m_in:
                header = m_in.group(1).strip()
                header = re.sub(r"\s*->.*$", "", header).strip()
                if header.startswith("(") and header.endswith(")"):
                    header = header[1:-1]
                cur = stack[-1]
                aliases = active_typealiases()
                header_parts = _split_top_level_commas(header)
                hints = cur.closure_param_hints or []
                for idx_p, p in enumerate(header_parts):
                    p_clean = p.strip()
                    if ":" in p_clean:
                        _parse_single_param(p_clean, cur.data_vars, cur.non_data_vars, cur.var_types, cur.data_collection_vars, aliases, cur.data_dict_vars)
                    else:
                        ident = p_clean.strip("() ")
                        if re.fullmatch(r"[A-Za-z_]\w*", ident) and ident != "_":
                            if len(hints) == 1 and hints[0] == "__DataPair__" and len(header_parts) == 2:
                                apply_hint_to_var(cur, ident, "Data" if idx_p == 1 else "NonData")
                            elif idx_p < len(hints):
                                apply_hint_to_var(cur, ident, hints[idx_p])
                just_opened_closure = False
                s = m_in.group(2).strip()
                if not s:
                    return
        just_opened_closure = False

        if non_func_decl_reset_re.match(s):
            armed_func_params = None
            armed_func_name = None

        if before_open_brace:
            m_type = type_decl_re.search(s)
            if m_type and not s.startswith(("if ", "guard ", "return ", "let ", "var ", "switch ")):
                pending_type_name = m_type.group(1)

        if not collect_only and subdata_call_re.search(s):
            violations.append(f"[Rule 4: Plugin Data Subscript] {rel}:{line_no}: direct Data(...)[...] or .subdata(...)")

        cur = stack[-1]
        extra_frame: Optional[_Rule4ScopeFrame] = None

        if before_open_brace and re.match(r"^switch\b", s):
            subj = s[len("switch") :].strip()
            if pending_block_frame is None:
                pending_block_frame = _Rule4ScopeFrame(switch_subject=subj)
            else:
                pending_block_frame.switch_subject = subj
            extra_frame = pending_block_frame
        elif cur.switch_subject is not None and re.match(r"^(?:case\b|default\b)", s):
            for prev_var in cur.case_bound_vars:
                cur.data_vars.discard(prev_var)
                cur.non_data_vars.discard(prev_var)
                cur.data_collection_vars.discard(prev_var)
                cur.data_dict_vars.discard(prev_var)
                cur.var_types.pop(prev_var, None)
            cur.case_bound_vars.clear()

            colon_idx = _find_top_level_char(s, ":")
            if colon_idx is not None:
                header = s[:colon_idx].strip()
                tail_stmt = s[colon_idx + 1 :].strip()
                if header.startswith("case"):
                    pat_body = header[4:].strip()
                    pat_body = _strip_trailing_top_level_where(pat_body)
                    for pat_item in _split_top_level_commas(pat_body):
                        bind_pattern(cur, pat_item, None, cur.switch_subject, track_case=True)
                if tail_stmt:
                    record_decl_into(cur, tail_stmt, skip_case_clauses=True)
        elif before_open_brace and cond_binding_prefix_re.match(s):
            if pending_block_frame is None:
                pending_block_frame = _Rule4ScopeFrame()
            record_decl_into(pending_block_frame, s)
            extra_frame = pending_block_frame
        elif before_open_brace and guard_binding_prefix_re.match(s):
            record_decl_into(cur, s)
        elif before_open_brace and for_in_stmt_re.match(s):
            m_for = for_in_stmt_re.match(s)
            if m_for:
                if pending_block_frame is None:
                    pending_block_frame = _Rule4ScopeFrame()
                pat_str = m_for.group(1).strip()
                seq_str = _strip_trailing_top_level_where(m_for.group(2).strip())
                bind_for_in_vars(pending_block_frame, pat_str, seq_str)
                extra_frame = pending_block_frame
        elif before_open_brace and for_bytes_re.search(s):
            if pending_block_frame is None:
                pending_block_frame = _Rule4ScopeFrame()
            for m in for_bytes_re.finditer(s):
                pending_block_frame.non_data_vars.add(m.group(1))
            extra_frame = pending_block_frame
        else:
            record_decl_into(cur, s)
            if before_open_brace and pending_type_name is None and armed_func_params is None:
                pending_closure_hints = infer_closure_hints_before_brace(s)

        if collect_only:
            return

        for recv in _extract_subscript_receivers(s):
            if expr_is_data(recv, extra_frame=extra_frame):
                violations.append(
                    f"[Rule 4: Plugin Data Subscript] {rel}:{line_no}: '{recv}[...]' on Data value (convert to [UInt8] first)"
                )

    stmt_buf: List[str] = []
    stmt_start_line = 1
    line_no = 1
    paren_depth = 0
    bracket_depth = 0

    in_param_list = False
    param_start_paren_depth = 0
    param_brace_depth = 0
    param_bracket_depth = 0
    current_param_buf: List[str] = []
    param_data: Set[str] = set()
    param_non_data: Set[str] = set()
    param_data_col: Set[str] = set()
    param_data_dict: Set[str] = set()
    param_types: Dict[str, str] = {}
    param_closure_hints: List[Optional[List[str]]] = []

    closure_stmt_buf: List[str] = []
    closure_stmt_start_line = 1
    closure_paren_depth = 0
    closure_bracket_depth = 0

    i = 0
    n = len(code)
    while i < n:
        ch = code[i]

        # Inside a default-argument closure body inside a parameter list: analyze statements normally
        if in_param_list and param_brace_depth > 0:
            if ch == "(":
                paren_depth += 1
                closure_paren_depth += 1
                if not closure_stmt_buf:
                    closure_stmt_start_line = line_no
                closure_stmt_buf.append(ch)
                current_param_buf.append(ch)
            elif ch == ")":
                paren_depth = max(0, paren_depth - 1)
                closure_paren_depth = max(0, closure_paren_depth - 1)
                closure_stmt_buf.append(ch)
                current_param_buf.append(ch)
            elif ch == "[":
                closure_bracket_depth += 1
                if not closure_stmt_buf:
                    closure_stmt_start_line = line_no
                closure_stmt_buf.append(ch)
                current_param_buf.append(ch)
            elif ch == "]":
                closure_bracket_depth = max(0, closure_bracket_depth - 1)
                closure_stmt_buf.append(ch)
                current_param_buf.append(ch)
            elif ch == "{":
                analyze_statement("".join(closure_stmt_buf), closure_stmt_start_line, before_open_brace=True)
                closure_stmt_buf = []
                closure_stmt_start_line = line_no
                param_brace_depth += 1
                current_param_buf.append(ch)
                hints = pending_closure_hints
                pending_closure_hints = None
                stack.append(make_closure_frame(hints))
                just_opened_closure = True
            elif ch == "}":
                analyze_statement("".join(closure_stmt_buf), closure_stmt_start_line)
                closure_stmt_buf = []
                closure_stmt_start_line = line_no
                just_opened_closure = False
                param_brace_depth = max(0, param_brace_depth - 1)
                current_param_buf.append(ch)
                if len(stack) > 1:
                    stack.pop()
            elif ch == ";" and closure_paren_depth == 0 and closure_bracket_depth == 0:
                analyze_statement("".join(closure_stmt_buf), closure_stmt_start_line)
                closure_stmt_buf = []
                closure_stmt_start_line = line_no
                current_param_buf.append(ch)
            elif ch == "\n":
                if closure_paren_depth == 0 and closure_bracket_depth == 0:
                    analyze_statement("".join(closure_stmt_buf), closure_stmt_start_line)
                    closure_stmt_buf = []
                    closure_stmt_start_line = line_no + 1
                else:
                    closure_stmt_buf.append(" ")
                current_param_buf.append(" ")
                line_no += 1
            else:
                if not closure_stmt_buf and not ch.isspace():
                    closure_stmt_start_line = line_no
                closure_stmt_buf.append(ch)
                current_param_buf.append(ch)
            i += 1
            continue

        if ch == "(":
            if not in_param_list and paren_depth == 0:
                stmt_str = "".join(stmt_buf)
                fname = _match_func_header(stmt_str)
                if fname is not None:
                    in_param_list = True
                    armed_func_name = fname
                    param_start_paren_depth = paren_depth
                    param_brace_depth = 0
                    param_bracket_depth = 0
                    current_param_buf = []
                    param_data = set()
                    param_non_data = set()
                    param_data_col = set()
                    param_data_dict = set()
                    param_types = {}
                    param_closure_hints = []
                    paren_depth += 1
                    stmt_buf.append(ch)
                    i += 1
                    continue
            paren_depth += 1
            if in_param_list:
                current_param_buf.append(ch)
            else:
                if not stmt_buf:
                    stmt_start_line = line_no
                stmt_buf.append(ch)
            i += 1
            continue

        if ch == ")":
            if in_param_list and param_brace_depth == 0 and paren_depth == param_start_paren_depth + 1:
                _parse_single_param("".join(current_param_buf), param_data, param_non_data, param_types, param_data_col, active_typealiases(), param_data_dict, param_closure_hints)
                armed_func_params = (param_data, param_non_data, param_data_col, param_data_dict, param_types)
                if armed_func_name and len(param_closure_hints) == 1 and param_closure_hints[0] is not None:
                    module_types.func_closure_params[armed_func_name] = param_closure_hints[0]
                in_param_list = False
                current_param_buf = []
                paren_depth = max(0, paren_depth - 1)
                stmt_buf.append(ch)
                i += 1
                continue
            paren_depth = max(0, paren_depth - 1)
            if in_param_list:
                current_param_buf.append(ch)
            else:
                stmt_buf.append(ch)
            i += 1
            continue

        if ch == "," and in_param_list and paren_depth == param_start_paren_depth + 1 and param_brace_depth == 0 and param_bracket_depth == 0:
            _parse_single_param("".join(current_param_buf), param_data, param_non_data, param_types, param_data_col, active_typealiases(), param_data_dict, param_closure_hints)
            current_param_buf = []
            stmt_buf.append(ch)
            i += 1
            continue

        if ch == "[":
            if in_param_list:
                param_bracket_depth += 1
                current_param_buf.append(ch)
            else:
                bracket_depth += 1
                if not stmt_buf:
                    stmt_start_line = line_no
                stmt_buf.append(ch)
            i += 1
            continue

        if ch == "]":
            if in_param_list:
                param_bracket_depth = max(0, param_bracket_depth - 1)
                current_param_buf.append(ch)
            else:
                bracket_depth = max(0, bracket_depth - 1)
                stmt_buf.append(ch)
            i += 1
            continue

        if ch == "{":
            if in_param_list:
                param_brace_depth += 1
                current_param_buf.append(ch)
                closure_stmt_buf = []
                closure_stmt_start_line = line_no
                closure_paren_depth = 0
                closure_bracket_depth = 0
                stack.append(_Rule4ScopeFrame())
                just_opened_closure = True
                i += 1
                continue

            analyze_statement("".join(stmt_buf), stmt_start_line, before_open_brace=True)
            stmt_buf = []
            stmt_start_line = line_no

            if pending_type_name is not None:
                frame = _Rule4ScopeFrame(is_type_scope=True, type_name=pending_type_name)
                pending_type_name = None
                armed_func_params = None
                armed_func_name = None
                pending_block_frame = None
                pending_closure_hints = None
            elif armed_func_params is not None:
                d_vars, nd_vars, dc_vars, dd_vars, v_types = armed_func_params
                frame = _Rule4ScopeFrame(
                    is_type_scope=False,
                    is_func_scope=True,
                    data_vars=set(d_vars),
                    non_data_vars=set(nd_vars),
                    data_collection_vars=set(dc_vars),
                    data_dict_vars=set(dd_vars),
                    var_types=dict(v_types),
                )
                armed_func_params = None
                armed_func_name = None
                pending_block_frame = None
                pending_closure_hints = None
            elif pending_block_frame is not None:
                frame = pending_block_frame
                pending_block_frame = None
                pending_closure_hints = None
            else:
                hints = pending_closure_hints
                pending_closure_hints = None
                frame = make_closure_frame(hints)
                just_opened_closure = True

            stack.append(frame)
            i += 1
            continue

        if ch == "}":
            analyze_statement("".join(stmt_buf), stmt_start_line)
            stmt_buf = []
            stmt_start_line = line_no
            armed_func_params = None
            armed_func_name = None
            pending_block_frame = None
            pending_type_name = None
            just_opened_closure = False
            if len(stack) > 1:
                stack.pop()
            i += 1
            continue

        if ch == ";" and not in_param_list and paren_depth == 0 and bracket_depth == 0:
            analyze_statement("".join(stmt_buf), stmt_start_line)
            stmt_buf = []
            stmt_start_line = line_no
            i += 1
            continue

        if ch == "\n":
            if not in_param_list and paren_depth == 0 and bracket_depth == 0:
                analyze_statement("".join(stmt_buf), stmt_start_line)
                stmt_buf = []
                stmt_start_line = line_no + 1
            elif in_param_list:
                current_param_buf.append(" ")
            else:
                stmt_buf.append(" ")
            line_no += 1
            i += 1
            continue

        if in_param_list:
            current_param_buf.append(ch)
        else:
            if not stmt_buf and not ch.isspace():
                stmt_start_line = line_no
            stmt_buf.append(ch)
        i += 1

    if stmt_buf:
        analyze_statement("".join(stmt_buf), stmt_start_line)

    return violations


def _collect_module_typealiases(files: List[pathlib.Path], module_types: _Rule4ModuleTypes) -> None:
    for path in files:
        code_lines = strip_swift_comments_and_strings(path.read_text(encoding="utf-8"))
        for line in code_lines:
            for part in line.split(";"):
                m = _TYPEALIAS_DECL_RE.match(part.strip())
                if m:
                    module_types.typealiases[m.group(1)] = m.group(2).strip()


def check_rule_4(root: pathlib.Path = ROOT) -> List[str]:
    sources_dir = root / "Packages" / "ERideKit" / "Sources"
    violations: List[str] = []
    plugin_dirs = sorted(p for p in sources_dir.glob("Plugin*") if p.is_dir())
    for pdir in plugin_dirs:
        files = iter_swift_files(pdir)
        module_types = _Rule4ModuleTypes()
        _collect_module_typealiases(files, module_types)
        for path in files:
            rel = path.relative_to(root)
            _analyze_plugin_file_rule_4(path, rel, module_types, collect_only=True)
        for path in files:
            rel = path.relative_to(root)
            violations.extend(_analyze_plugin_file_rule_4(path, rel, module_types, collect_only=False))
    return violations


# MARK: - Rule 5: Non-test queue.sync ban

def _skip_balanced_parens_pos(s: str, pos: int) -> Optional[int]:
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


def check_rule_5(root: pathlib.Path = ROOT) -> List[str]:
    sources_dir = root / "Packages" / "ERideKit" / "Sources"
    app_dir = root / "App"
    violations: List[str] = []
    var_sync_re = re.compile(r"\b\w*queue\w*\s*\.\s*sync\b", re.IGNORECASE)
    dq_re = re.compile(r"\bDispatchQueue\b", re.IGNORECASE)
    member_re = re.compile(r"^\s*\.\s*([A-Za-z_]\w*)")
    sync_call_re = re.compile(r"^\s*\.\s*sync\b", re.IGNORECASE)
    files = iter_swift_files(sources_dir) + iter_swift_files(app_dir)

    for path in files:
        rel = path.relative_to(root)
        raw_text = path.read_text(encoding="utf-8")
        raw_lines = raw_text.splitlines()
        clean_text = "\n".join(strip_swift_comments_and_strings(raw_text, strip_strings=True))
        seen_sync_starts: Set[int] = set()
        matches: List[Tuple[int, int, str]] = []

        for m in dq_re.finditer(clean_text):
            pos = m.end()
            n = len(clean_text)
            while pos < n:
                ws = re.match(r"^\s*", clean_text[pos:])
                ws_len = ws.end() if ws else 0
                if pos + ws_len < n and clean_text[pos + ws_len] == "(":
                    after = _skip_balanced_parens_pos(clean_text, pos + ws_len)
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
            violations.append(f"[Rule 5: .sync Ban] {rel}:{start_line}: forbidden queue.sync ({snippet})")
    return violations


# MARK: - Rule 6: sendRawHex #if DEBUG isolation (3-valued Kleene evaluator)

# Kleene 3-valued truth constants: True (T), False (F), Unknown (U)
_T = "T"
_F = "F"
_U = "U"


def _k_not(v: str) -> str:
    if v == _T:
        return _F
    if v == _F:
        return _T
    return _U


def _k_and(a: str, b: str) -> str:
    if a == _F or b == _F:
        return _F
    if a == _T and b == _T:
        return _T
    return _U


def _k_or(a: str, b: str) -> str:
    if a == _T or b == _T:
        return _T
    if a == _F and b == _F:
        return _F
    return _U


def _eval_swift_if_expr(expr: str, debug_val: bool) -> str:
    """Evaluate a Swift #if/#elseif boolean expression in 3-valued Kleene logic."""
    tokens: List[str] = []
    i = 0
    n = len(expr)
    while i < n:
        ch = expr[i]
        if ch.isspace():
            i += 1
        elif expr.startswith("&&", i):
            tokens.append("&&")
            i += 2
        elif expr.startswith("||", i):
            tokens.append("||")
            i += 2
        elif ch in ("!", "(", ")"):
            tokens.append(ch)
            i += 1
        elif ch.isalpha() or ch == "_":
            j = i
            while j < n and (expr[j].isalnum() or expr[j] == "_"):
                j += 1
            ident = expr[i:j]
            # Consume platform check call arguments like os(iOS), canImport(UIKit), swift(>=5.9)
            k = j
            while k < n and expr[k].isspace():
                k += 1
            if k < n and expr[k] == "(":
                depth = 1
                k += 1
                while k < n and depth > 0:
                    if expr[k] == "(":
                        depth += 1
                    elif expr[k] == ")":
                        depth -= 1
                    k += 1
                tokens.append("CALL:" + ident)
                i = k
            else:
                tokens.append("ID:" + ident)
                i = j
        else:
            tokens.append("OTHER")
            i += 1

    pos = 0

    def peek() -> Optional[str]:
        return tokens[pos] if pos < len(tokens) else None

    def parse_or() -> str:
        val = parse_and()
        while peek() == "||":
            nonlocal pos
            pos += 1
            rhs = parse_and()
            val = _k_or(val, rhs)
        return val

    def parse_and() -> str:
        val = parse_unary()
        while peek() == "&&":
            nonlocal pos
            pos += 1
            rhs = parse_unary()
            val = _k_and(val, rhs)
        return val

    def parse_unary() -> str:
        nonlocal pos
        if peek() == "!":
            pos += 1
            return _k_not(parse_unary())
        return parse_primary()

    def parse_primary() -> str:
        nonlocal pos
        tok = peek()
        if tok is None:
            return _U
        if tok == "(":
            pos += 1
            val = parse_or()
            if peek() == ")":
                pos += 1
            return val
        pos += 1
        if tok == "ID:DEBUG":
            return _T if debug_val else _F
        if tok == "ID:true":
            return _T
        if tok == "ID:false":
            return _F
        return _U

    if not tokens:
        return _U
    return parse_or()


def check_rule_6(root: pathlib.Path = ROOT) -> List[str]:
    sources_dir = root / "Packages" / "ERideKit" / "Sources"
    app_dir = root / "App"
    violations: List[str] = []
    if_re = re.compile(r"^\s*#if\b(.*)$")
    elseif_re = re.compile(r"^\s*#elseif\b(.*)$")
    else_re = re.compile(r"^\s*#else\b")
    endif_re = re.compile(r"^\s*#endif\b")
    raw_hex_re = re.compile(r"\bsendRawHex\b")

    files = iter_swift_files(sources_dir) + iter_swift_files(app_dir)
    for path in files:
        rel = path.relative_to(root)
        lines = strip_swift_comments_and_strings(path.read_text(encoding="utf-8"), strip_strings=True)
        # Each frame: (not_prev_conditions_release, current_branch_effective_release)
        cond_stack: List[Tuple[str, str]] = []

        for idx, line in enumerate(lines, start=1):
            if m := if_re.match(line):
                c_rel = _eval_swift_if_expr(m.group(1), debug_val=False)
                cond_stack.append((_k_not(c_rel), c_rel))
                continue
            if m := elseif_re.match(line):
                if cond_stack:
                    not_prev, _ = cond_stack[-1]
                    c_rel = _eval_swift_if_expr(m.group(1), debug_val=False)
                    eff = _k_and(not_prev, c_rel)
                    cond_stack[-1] = (_k_and(not_prev, _k_not(c_rel)), eff)
                continue
            if else_re.match(line):
                if cond_stack:
                    not_prev, _ = cond_stack[-1]
                    cond_stack[-1] = (_F, not_prev)
                continue
            if endif_re.match(line):
                if cond_stack:
                    cond_stack.pop()
                continue

            if raw_hex_re.search(line):
                # Conjunction of all enclosing active branches under DEBUG = False
                release_active = _T
                for _, eff in cond_stack:
                    release_active = _k_and(release_active, eff)
                if release_active != _F:
                    violations.append(
                        f"[Rule 6: Debug Isolation] {rel}:{idx}: 'sendRawHex' must reside strictly inside '#if DEBUG'"
                    )
    return violations


# MARK: - Rule 7: generate_project.py --check & zero DEVELOPMENT_TEAM

def check_rule_7(root: pathlib.Path = ROOT) -> List[str]:
    violations: List[str] = []
    gen_script = root / "Tools" / "generate_project.py"
    pbxproj_path = root / "ERideKitDashBoard.xcodeproj" / "project.pbxproj"
    if not gen_script.exists():
        return ["[Rule 7: Project Sync] Missing Tools/generate_project.py"]

    proc = subprocess.run(
        [sys.executable, str(gen_script), "--check"],
        capture_output=True,
        text=True,
        cwd=str(root),
    )
    if proc.returncode != 0:
        msg = (proc.stderr or proc.stdout).strip()
        violations.append(f"[Rule 7: Project Sync] generate_project.py --check failed: {msg}")

    if not pbxproj_path.exists():
        violations.append(f"[Rule 7: Project Hygiene] Missing {pbxproj_path.relative_to(root)}")
    else:
        pbx_text = pbxproj_path.read_text(encoding="utf-8")
        if "DEVELOPMENT_TEAM" in pbx_text:
            violations.append("[Rule 7: Project Hygiene] project.pbxproj must not contain DEVELOPMENT_TEAM")
    return violations


def main() -> int:
    checks = [
        ("Rule 1 (Kernel Zero-Vendor)", check_rule_1),
        ("Rule 2 (Core Zero-UI/BLE)", check_rule_2),
        ("Rule 3 (Crash Ban)", check_rule_3),
        ("Rule 4 (Plugin Data Subscript Ban)", check_rule_4),
        ("Rule 5 (Sync Dispatch Ban)", check_rule_5),
        ("Rule 6 (#if DEBUG sendRawHex)", check_rule_6),
        ("Rule 7 (Project Sync & Team Hygiene)", check_rule_7),
    ]

    all_violations: List[str] = []
    for label, fn in checks:
        errs = fn()
        if errs:
            all_violations.extend(errs)
            print(f"FAIL {label}: {len(errs)} violation(s)", file=sys.stderr)
        else:
            print(f"PASS {label}")

    if all_violations:
        print("\nViolations:", file=sys.stderr)
        for v in all_violations:
            print(f"  - {v}", file=sys.stderr)
        return 1

    print("\nAll 7 architecture guard rules passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
