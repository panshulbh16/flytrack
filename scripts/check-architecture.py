#!/usr/bin/env python3
"""Enforce vendor-free domain boundaries; no third-party Python dependencies.

Backend traversal includes type imports and re-exports. Computed imports fail
closed in protected modules. Native cores use explicit import allowlists.
"""
from pathlib import Path
import argparse
import json
import re
import sys

TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|`(?:\\.|[^`\\])*`|[A-Za-z_$][\w$]*|[^\s]', re.S)


def tokens(source):
    return [m.group() for m in TOKEN.finditer(source)
            if not m.group().startswith(("//", "/*"))]


def string(token):
    return len(token) >= 2 and token[0] in "\"'" and token[-1] == token[0]


def dependencies(source):
    """Read literal static/dynamic TS imports, exports and CommonJS imports."""
    ts = tokens(source)
    out = []
    for i, token in enumerate(ts):
        if token.startswith("`") and "${" in token and re.search(r"\b(?:import|require)\s*\(", token):
            # Interpolated templates execute JS. Do not let their literal wrapper hide imports.
            out.append("<template import>")
        if token not in ("import", "export", "require"):
            continue
        following = ts[i + 1:]
        if not following or following[0] == ".":  # import.meta
            continue
        if following[0] == "(":
            out.append(following[1][1:-1] if len(following) > 2 and string(following[1]) and following[2] == ")" else "<computed import>")
        elif string(following[0]) and token == "import":
            out.append(following[0][1:-1])
        else:
            for j, item in enumerate(following):
                if item == ";" or item in ("import", "export"):
                    break
                if item == "from" and j + 1 < len(following) and string(following[j + 1]):
                    out.append(following[j + 1][1:-1])
                    break
    return out


def check(root, config):
    root = Path(root).resolve()
    failures = []
    entries = set(config["backend_roots"])
    for pattern in config.get("backend_root_globs", []):
        entries.update(p.relative_to(root).as_posix() for p in root.glob(pattern))
    for entry in sorted(entries):
        pending, visited = [(root / entry, [entry])], set()
        while pending:
            path, chain = pending.pop()
            path = path.resolve()
            if path in visited:
                continue
            visited.add(path)
            if not path.is_relative_to(root) or not path.is_file():
                failures.append(f"{' -> '.join(chain)}: missing or outside repository")
                continue
            relative = path.relative_to(root).as_posix()
            if any(re.fullmatch(pattern, relative) for pattern in config["backend_forbidden_paths"]):
                failures.append(f"{' -> '.join(chain)}: infrastructure dependency")
                continue
            source = path.read_text()
            for dep in dependencies(source):
                next_chain = chain + [dep]
                if not dep.startswith("."):
                    failures.append(f"{' -> '.join(next_chain)}: external dependency")
                else:
                    pending.append((path.parent / dep, next_chain))
            ts = tokens(source)
            for i, token in enumerate(ts):
                # A reference is enough: `const request = fetch` and default parameters
                # are runtime coupling too. These roots use explicit feature ports.
                template_runtime = token.startswith("`") and "${" in token and re.search(r"\b(fetch|Deno|process|globalThis|eval|Function)\b", token)
                if token in ("fetch", "Deno", "process", "globalThis", "eval", "Function") or template_runtime:
                    failures.append(f"{' -> '.join(chain)}: runtime network/environment access ({token})")
    for rule in config["native_rules"]:
        for path in sorted(root.glob(rule["glob"])):
            for module in re.findall(r"^\s*(?:@\w+\s+)*(?:(?:public|internal|private|fileprivate|package)\s+)?import\s+([\w.]+)", path.read_text(), re.M):
                if not any(module == allowed or module.startswith(allowed + ".") for allowed in rule["allowed_imports"]):
                    failures.append(f"{path.relative_to(root)}: disallowed import {module}")
    return sorted(set(failures))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--config", default="docs/architecture/boundaries.json")
    args = parser.parse_args()
    config = json.loads((args.root / args.config).read_text())
    failures = check(args.root, config)
    if failures:
        print("Architecture boundary violations:\n" + "\n".join(f"- {x}" for x in failures), file=sys.stderr)
        return 1
    print(f"Architecture boundaries passed ({len(config['backend_roots'])} explicit backend roots plus protected domain/application directories; native core import rules).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
