"""Render the study's direct AST predicate and IV catalog CTEs for standalone GoogleSQL."""
import csv
import io
import re
from collections import defaultdict
from itertools import chain, islice, repeat
from pathlib import Path


def _rows(path, fields):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        if reader.fieldnames != fields:
            raise ValueError(f"{path.name}: expected columns {fields}")
        for row in reader:
            if None in row or any(value is None or value != value.strip() for value in row.values()):
                raise ValueError(f"{path.name}, line {reader.line_num}: malformed row")
            yield row


def _literal(value):
    # GoogleSQL single-quoted strings use backslash escapes.
    if any(not char.isprintable() for char in value):
        raise ValueError(f"Nonprintable character in dictionary value {value!r}")
    return "'" + value.replace("\\", "\\\\").replace("'", "\\'") + "'"


def _target_species(dictionary_dir):
    """Provide the exact laboratory identity and reporting labels of the two study species."""
    fields = ["species_key", "organism_code", "laboratory_label", "report_label"]
    rows = list(_rows(dictionary_dir / "target_species.csv", fields))
    if sorted(row["species_key"] for row in rows) != ["ecoli", "kpneumoniae"]:
        raise ValueError("target_species.csv must contain one row for each of the two study species")
    for field in fields[1:]:
        if len({row[field] for row in rows}) != 2:
            raise ValueError(f"Duplicate {field} in target_species.csv")
    fragments = {}
    for row in rows:
        key, code, lab, report = (row[field] for field in fields)
        if not re.fullmatch(r"[1-9][0-9]{0,18}", code) or int(code) > 2**63 - 1:
            raise ValueError(f"Invalid integer organism code {code!r}")
        if not lab or lab != lab.upper() or not report:
            raise ValueError(f"Missing or unnormalized species label for {key}")
        fragments[f"{key}_code"] = code
        fragments[f"{key}_lab_name"] = _literal(lab)
        fragments[f"{key}_report_name"] = _literal(report)
    return fragments


def _direct_ast(dictionary_dir):
    seen = set()
    literals = []
    fields = ["direct_ast_code", "normalised_laboratory_label"]
    for row in _rows(dictionary_dir / "ast_tests.csv", fields):
        code = row["direct_ast_code"]
        label = row["normalised_laboratory_label"]
        if not re.fullmatch(r"[1-9][0-9]{0,18}", code) or int(code) > 2**63 - 1:
            raise ValueError(f"Invalid integer direct AST code {code!r}")
        if code in seen:
            raise ValueError(f"Duplicate direct AST code {code}")
        if not label or label != label.upper():
            raise ValueError(f"Expected normalized laboratory label for {code}: {label!r}")
        seen.add(code)
        literals.append(_literal(f"{code} {label}"))
    if not literals:
        raise ValueError("ast_tests.csv contains no direct tests")

    # Keep the published line breaks. The CSV order has no effect on IN membership.
    remaining = iter(literals)
    lines = []
    for width in chain((3, 4, 4, 4), repeat(5)):
        items = list(islice(remaining, width))
        if not items:
            break
        lines.append("    " + ",".join(items))
    predicate = "CONCAT(CAST(t.test_code AS STRING), ' ', t.test) IN (\n" + ",\n".join(lines) + ")"
    return seen, predicate


def _agents(dictionary_dir, ast_codes):
    ast_by_agent = {}
    for row in _rows(dictionary_dir / "iv_agents.csv", ["molecule", "direct_ast_code"]):
        agent, ast = row["molecule"], row["direct_ast_code"]
        if not agent or agent != agent.upper():
            raise ValueError(f"Expected normalized molecule name, found {agent!r}")
        if agent in ast_by_agent:
            raise ValueError(f"Duplicate molecule {agent}")
        if ast and ast not in ast_codes:
            raise ValueError(f"Unknown direct AST code {ast} for molecule {agent}")
        ast_by_agent[agent] = ast
    return ast_by_agent


def _structs(rows, names):
    lines = []
    for index, values in enumerate(rows):
        fields = [f"{value} AS {name}" for value, name in zip(values, names)] if index == 0 else values
        lines.append("    STRUCT(" + ", ".join(fields) + ")")
    return ",\n".join(lines)


def load_dictionaries(dictionary_dir: Path):
    """Render SQL fragments and the four-column compatibility CSV from canonical dictionaries."""
    ast_codes, predicate = _direct_ast(dictionary_dir)
    ast_by_agent = _agents(dictionary_dir, ast_codes)
    seen_products = set()
    products_by_mode = defaultdict(lambda: defaultdict(list))
    legacy = io.StringIO(newline="")
    writer = csv.writer(legacy, lineterminator="\n")
    writer.writerow(["formulary_code", "molecule", "direct_ast_code", "order_class"])
    fields = ["formulary_code", "molecule", "order_mode"]
    for row in _rows(dictionary_dir / "iv_products.csv", fields):
        product, agent, mode = (row[key] for key in fields)
        if not product or any(c.isspace() for c in product):
            raise ValueError(f"Expected a single formulary code, found {product!r}")
        if product in seen_products:
            raise ValueError(f"Duplicate formulary code {product}")
        seen_products.add(product)
        if agent not in ast_by_agent:
            raise ValueError(f"Unknown molecule {agent!r} for product {product}")
        if mode not in ("standard", "delegated_dosing", "protocol"):
            raise ValueError(f"Unknown order mode {mode!r} for {product}")
        products_by_mode[agent][mode].append(product)
        writer.writerow([product, agent, ast_by_agent[agent], "standard" if mode == "standard" else "special"])
    if not seen_products:
        raise ValueError("iv_products.csv contains no products")

    mode_rows = []
    class_rows = []
    for agent in sorted(products_by_mode):
        identity = [_literal(agent), ast_by_agent[agent] or "CAST(NULL AS INT64)"]
        modes = products_by_mode[agent]
        special = []
        for mode, products in sorted(modes.items()):
            mode_rows.append(identity + [_literal(mode), _literal(" ".join(sorted(products)))])
            if mode != "standard":
                special.extend(products)
        standard_codes = " ".join(sorted(modes.get("standard", [])))
        special_codes = " ".join(sorted(special))
        class_rows.append(identity + [_literal(standard_codes), _literal(special_codes)])

    by_mode = _structs(mode_rows, ("agent", "ast_code", "order_mode", "product_codes"))
    by_class = _structs(class_rows, ("agent", "ast_code", "standard_codes", "special_codes"))
    fragments = {
        **_target_species(dictionary_dir),
        "direct_ast_predicate": predicate,
        "iv_catalog_by_mode": (
            "catalog AS (\n"
            "  SELECT reg.agent, reg.ast_code, reg.order_mode, formulary_code\n"
            f"  FROM UNNEST([\n{by_mode}\n"
            "  ]) reg CROSS JOIN UNNEST(SPLIT(reg.product_codes,' ')) formulary_code\n)"
        ),
        "iv_catalog_by_class": (
            "catalog AS (\n"
            "  SELECT d.agent, d.ast_code, product_code,\n"
            "    product_code IN UNNEST(SPLIT(d.standard_codes,' ')) AS is_standard\n"
            f"  FROM UNNEST([\n{by_class}\n"
            "  ]) d CROSS JOIN UNNEST(SPLIT(CONCAT(d.standard_codes,' ',d.special_codes),' ')) product_code\n"
            "  WHERE product_code<>''\n)"
        ),
    }
    return fragments, legacy.getvalue().encode("utf-8")
