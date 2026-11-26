"""Generate the standalone study queries and the aggregate BigQuery replay."""

import argparse
import ast
import os
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory

from build.dictionaries import load_dictionaries

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "validation"))
from build_replay import build as build_replay

STUDIES = ("Q01", "Q02", "Q03a", "Q03b", "Q04", "Q05", "Q06", "Q07", "Q08", "Q09")
INCLUDE = re.compile(r"\{\{([^{}]+?)\}\}")


def expand(template, fragments, location, *, arguments=None, parents=()):
    """Expand named SQL fragments. Arguments are text or forwarded parameter names."""
    arguments = arguments or {}
    used = set()

    def argument_value(node):
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return node.value
        if isinstance(node, ast.Name) and node.id in arguments:
            used.add(node.id)
            return arguments[node.id]
        raise ValueError(f"{location}: expected a text literal or a declared parameter")

    def substitute(match):
        expr = match[1].strip()
        if expr.isidentifier():
            if expr in arguments:
                used.add(expr)
                return arguments[expr]
            name, options = expr, {}
        else:
            try:
                call = ast.parse(expr, mode="eval").body
            except SyntaxError as exc:
                raise ValueError(f"{location}: invalid include {expr!r}") from exc
            if not isinstance(call, ast.Call) or not isinstance(call.func, ast.Name) or call.args:
                raise ValueError(f"{location}: expected a fragment with named arguments: {expr!r}")
            name, options = call.func.id, {}
            for kw in call.keywords:
                if kw.arg is None or kw.arg in options:
                    raise ValueError(f"{location}: invalid or repeated parameter in {expr!r}")
                options[kw.arg] = argument_value(kw.value)
        if name not in fragments:
            raise ValueError(f"{location}: unknown fragment or missing parameter {name!r}")
        if name in parents:
            raise ValueError(f"Recursive SQL include: {' -> '.join((*parents, name))}")
        return expand(fragments[name], fragments, name, arguments=options, parents=(*parents, name))

    result = INCLUDE.sub(substitute, template)
    if "{{" in result or "}}" in result:
        raise ValueError(f"{location}: unexpanded or malformed SQL include")
    if unused := arguments.keys() - used:
        raise ValueError(f"{location}: unused parameter(s): {', '.join(sorted(unused))}")
    return result


def generate(root):
    analysis = root / "analysis"
    sources = analysis / "sql_source"
    fragments, formulary = load_dictionaries(analysis / "dictionaries")
    for path in sorted((sources / "shared").rglob("*.sql.inc")):
        name = path.name.removesuffix(".sql.inc")
        if not name.isidentifier() or name in fragments:
            raise ValueError(f"Invalid or duplicate fragment name: {path}")
        fragments[name] = path.read_text(encoding="utf-8").removesuffix("\n")
    queries = {}
    templates = sorted(sources.glob("*.sql.in"))
    if tuple(path.name.split("_", 1)[0] for path in templates) != STUDIES:
        raise ValueError(f"Expected one study template for each of {', '.join(STUDIES)}")
    for path in templates:
        query_name = path.name.removesuffix(".in")
        queries[query_name] = expand(path.read_text(encoding="utf-8"), fragments, path.name)
    sql_dir = analysis / "sql"
    files = {sql_dir / name: text.encode("utf-8") for name, text in queries.items()}
    files[analysis / "dictionaries" / "iv_formulary.csv"] = formulary
    replay = root / "validation" / "Q06_Q09_aggregate_replay.sql"
    files[replay] = build_replay(sql_dir, sources=queries).encode("utf-8")
    return files


def update(root, *, check):
    # Validate all templates and references before changing any output.
    files = generate(root)
    previous = {path: path.read_bytes() if path.exists() else None for path in files}
    stale = [path for path, content in files.items() if previous[path] != content]
    if check and stale:
        listing = "\n".join(str(path.relative_to(root)) for path in stale)
        raise ValueError(f"Stale or missing generated files:\n{listing}\nRun python analysis/build_queries.py")
    if stale:
        with TemporaryDirectory(dir=root) as staging:
            staging = Path(staging)
            written = []
            for path in stale:
                (staging / path.name).write_bytes(files[path])
            try:
                for path in stale:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    os.replace(staging / path.name, path)
                    written.append(path)
            except OSError:
                for path in reversed(written):
                    if previous[path] is None:
                        path.unlink(missing_ok=True)
                    else:
                        (staging / path.name).write_bytes(previous[path])
                        os.replace(staging / path.name, path)
                raise
    print(f"Verified the formulary, {len(STUDIES)} study queries and the aggregate replay. Updated {len(stale)} file(s).")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="check the generated SQL without modifying it")
    parser.add_argument("--project-root", type=Path, default=ROOT, help="root of the study package")
    args = parser.parse_args()
    try:
        update(args.project_root.resolve(), check=args.check)
    except (OSError, ValueError) as error:
        parser.exit(1, f"SQL generation failed: {error}\n")
