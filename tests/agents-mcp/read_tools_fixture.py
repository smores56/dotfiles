#!/usr/bin/env python3
"""Generate or check the Lua tool parity fixture from agents-mcp's TOOLS.

The Lua read, write, and doc tools must keep the same name, description, and
input schema as the MCP server Claude still uses. The checked-in fixture is a Lua
table so the standalone Lua spec can compare it without a JSON parser; this
generator makes that fixture reproducible from the source of truth.

Usage:
    read_tools_fixture.py --write   rewrite the fixture
    read_tools_fixture.py --check   fail when the fixture drifted
"""

import argparse
import difflib
import importlib.machinery
import importlib.util
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
SERVER = os.path.join(ROOT, "common", ".local", "bin", "agents-mcp")
FIXTURE = os.path.join(ROOT, "tests", "lua", "fixtures", "agents_read_tools.lua")
READ_TOOLS = {"session_info", "pane_list", "pane_read", "attention_list", "tab_list"}
WRITE_TOOLS = {
    "pane_spawn",
    "pane_focus",
    "pane_close",
    "pane_rename",
    "panes_stack",
    "run_collect",
    "tab_focus",
    "tab_close",
}
DOC_TOOLS = {
    "doc_open",
    "doc_reveal",
    "doc_update",
    "doc_reload",
    "doc_focus",
    "doc_close",
}
TOOL_NAMES = READ_TOOLS | WRITE_TOOLS | DOC_TOOLS
IDENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def load_tools():
    loader = importlib.machinery.SourceFileLoader("agents_mcp_read_fixture", SERVER)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return [tool for tool in module.TOOLS if tool["name"] in TOOL_NAMES]


def lua(value, indent):
    pad = "  " * indent
    if isinstance(value, bool):
        return "true" if value else "false"
    if value is None:
        return "nil"
    if isinstance(value, (int, float)):
        return str(value)
    if isinstance(value, str):
        # JSON's string escapes are valid Lua for the ASCII in these tables.
        return json.dumps(value, ensure_ascii=False)
    if isinstance(value, list):
        if not value:
            return "{}"
        items = [
            "  " * (indent + 1) + lua(item, indent + 1)
            for item in value
        ]
        return "{\n" + ",\n".join(items) + "\n" + pad + "}"
    if isinstance(value, dict):
        if not value:
            return "{}"
        items = []
        for key, item in value.items():
            name = key if IDENT.match(key) else "[" + json.dumps(key) + "]"
            items.append("  " * (indent + 1) + name + " = " + lua(item, indent + 1))
        return "{\n" + ",\n".join(items) + "\n" + pad + "}"
    raise TypeError("cannot render %r" % (value,))


def fixture_text():
    entries = []
    for tool in load_tools():
        entries.append("  " + lua({
            "name": tool["name"],
            "description": tool["description"],
            "schema": tool["inputSchema"],
        }, 1))
    header = (
        "-- Generated from common/.local/bin/agents-mcp TOOLS by\n"
        "-- tests/agents-mcp/read_tools_fixture.py; do not edit by hand.\n"
        "return {\n"
    )
    return header + ",\n".join(entries) + ",\n}\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true", help="write the fixture")
    parser.add_argument("--check", action="store_true", help="check for drift")
    options = parser.parse_args(argv)
    if not options.write and not options.check:
        options.check = True
    expected = fixture_text()
    if options.write:
        os.makedirs(os.path.dirname(FIXTURE), exist_ok=True)
        with open(FIXTURE, "w", encoding="utf-8") as handle:
            handle.write(expected)
        return 0
    try:
        with open(FIXTURE, encoding="utf-8") as handle:
            actual = handle.read()
    except OSError as exc:
        sys.stderr.write("missing fixture: %s\n" % exc)
        return 1
    if actual != expected:
        sys.stderr.writelines(difflib.unified_diff(
            actual.splitlines(keepends=True),
            expected.splitlines(keepends=True),
            fromfile=FIXTURE,
            tofile="agents-mcp TOOLS",
        ))
        return 1
    print("agents tools fixture: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
