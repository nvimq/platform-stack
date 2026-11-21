#!/usr/bin/env python3
"""Offline validator for the GitLab CI/CD components and pipelines in this repo.

`glab ci lint` / the CI Lint API need a GitLab instance and token; this script
gives a fast, offline approximation that catches the mistakes that actually
happen when editing components:

  components (templates/<name>/template.yml)
    * exactly two YAML documents: `spec:` header and the job body
    * every `$[[ inputs.x ]]` used in the body is declared in spec.inputs
    * every declared input is used (no dead inputs)
    * typed defaults match their type; `options` contain the default
    * the body is valid YAML after interpolation and each job has a script

  pipelines (.gitlab-ci.yml files)
    * `include: component:` / `include: local:` are resolved against this repo,
      inputs are type-checked and interpolated, required inputs are present
    * merged config: every job's stage exists, `needs`/`extends` targets exist,
      `environment.on_stop` points at a job, `when` / `rules` keys are valid

Usage: validate_ci.py [--root DIR] PIPELINE...
Exit code 1 on any error.
"""
from __future__ import annotations

import argparse
import copy
import json
import re
import sys
from pathlib import Path

import yaml

INPUT_RE = re.compile(r"\$\[\[\s*inputs\.([A-Za-z0-9_-]+)\s*(\|[^\]]*)?\]\]")
GLOBAL_KEYWORDS = {
    "stages", "variables", "include", "workflow", "default", "image", "services",
    "cache", "before_script", "after_script", "spec",
}
JOB_WHEN = {"on_success", "on_failure", "always", "manual", "delayed", "never"}
RULE_KEYS = {"if", "changes", "exists", "when", "allow_failure", "variables", "needs", "start_in", "interruptible"}
DEFAULT_STAGES = [".pre", "build", "test", "deploy", ".post"]


class Errors(list):
    def add(self, where: str, msg: str) -> None:
        self.append(f"{where}: {msg}")


def load_component(path: Path, errors: Errors):
    try:
        docs = list(yaml.safe_load_all(path.read_text()))
    except yaml.YAMLError as exc:
        errors.add(str(path), f"invalid YAML: {exc}")
        return None, None
    if len(docs) != 2 or not isinstance(docs[0], dict) or "spec" not in docs[0]:
        errors.add(str(path), "component must be two YAML documents: 'spec:' header, '---', body")
        return None, None
    spec = docs[0]["spec"] or {}
    inputs = spec.get("inputs") or {}
    raw_body = path.read_text().split("\n---\n", 1)[1]
    return inputs, raw_body


def check_input_value(name: str, decl: dict, value, where: str, errors: Errors) -> None:
    typ = (decl or {}).get("type", "string")
    ok = {
        "string": isinstance(value, str),
        "boolean": isinstance(value, bool),
        "number": isinstance(value, (int, float)) and not isinstance(value, bool),
        "array": isinstance(value, list),
    }.get(typ)
    if ok is None:
        errors.add(where, f"input '{name}' has unknown type '{typ}'")
    elif not ok:
        errors.add(where, f"input '{name}' expects {typ}, got {type(value).__name__} ({value!r})")
    opts = (decl or {}).get("options")
    if opts is not None and value not in opts:
        errors.add(where, f"input '{name}' value {value!r} not in options {opts}")


def render_value(value) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, list):
        return json.dumps(value)
    return str(value)


def interpolate(raw: str, inputs: dict, given: dict, where: str, errors: Errors) -> dict | None:
    values = {}
    for name, decl in inputs.items():
        decl = decl or {}
        if name in given:
            values[name] = given[name]
        elif "default" in decl:
            values[name] = decl["default"]
        else:
            errors.add(where, f"required input '{name}' not provided")
            values[name] = f"<missing-{name}>"
        check_input_value(name, decl, values[name], where, errors)
    for name in given:
        if name not in inputs:
            errors.add(where, f"unknown input '{name}' (declared: {sorted(inputs)})")

    def sub(m: re.Match) -> str:
        name = m.group(1)
        if name not in values:
            errors.add(where, f"body references undeclared input '{name}'")
            return ""
        return render_value(values[name])

    text = INPUT_RE.sub(sub, raw)
    try:
        return yaml.safe_load(text) or {}
    except yaml.YAMLError as exc:
        errors.add(where, f"body is not valid YAML after interpolation: {exc}")
        return None


def validate_component(path: Path, errors: Errors) -> None:
    inputs, raw = load_component(path, errors)
    if inputs is None:
        return
    used = {m.group(1) for m in INPUT_RE.finditer(raw)}
    for name in sorted(used - set(inputs)):
        errors.add(str(path), f"uses undeclared input '{name}'")
    for name in sorted(set(inputs) - used):
        errors.add(str(path), f"declares unused input '{name}'")
    for name, decl in inputs.items():
        decl = decl or {}
        if "default" in decl:
            check_input_value(name, decl, decl["default"], str(path), errors)
    # Interpolate with placeholders for required inputs so the body parses.
    given = {n: "placeholder" for n, d in inputs.items() if "default" not in (d or {})}
    body = interpolate(raw, inputs, given, str(path), errors)
    if body is None:
        return
    for job, cfg in body.items():
        if job.startswith(".") or job in GLOBAL_KEYWORDS:
            continue
        if not isinstance(cfg, dict):
            errors.add(str(path), f"job '{job}' is not a mapping")
            continue
        if "script" not in cfg and "trigger" not in cfg and "extends" not in cfg:
            errors.add(str(path), f"job '{job}' has no script/trigger/extends")


def deep_merge(base: dict, override: dict) -> dict:
    out = copy.deepcopy(base)
    for k, v in override.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = deep_merge(out[k], v)
        else:
            out[k] = copy.deepcopy(v)
    return out


def resolve_pipeline(path: Path, root: Path, errors: Errors) -> dict:
    cfg = yaml.safe_load(path.read_text()) or {}
    includes = cfg.pop("include", []) or []
    if isinstance(includes, (str, dict)):
        includes = [includes]
    merged: dict = {}
    for inc in includes:
        where = f"{path} include {inc if isinstance(inc, str) else next(iter(inc.values()))}"
        if isinstance(inc, str):
            inc = {"local": inc}
        given = inc.get("inputs", {}) or {}
        if "component" in inc:
            m = re.search(r"/([^/@]+)@[^/]+$", inc["component"])
            if not m:
                errors.add(where, "component reference must look like <fqdn>/<project path>/<name>@<version>")
                continue
            tpl = root / "gitlab-ci" / "templates" / m.group(1) / "template.yml"
        elif "local" in inc:
            tpl = root / inc["local"].lstrip("/")
        else:
            continue  # remote/template/project includes are not resolvable offline
        if not tpl.exists():
            errors.add(where, f"cannot resolve to {tpl}")
            continue
        inputs, raw = load_component(tpl, errors)
        if inputs is None:
            continue
        body = interpolate(raw, inputs, given, where, errors)
        if body:
            merged = deep_merge(merged, body)
    return deep_merge(merged, cfg)


def resolve_extends(jobs: dict, name: str, seen=()) -> dict:
    job = jobs[name]
    ext = job.get("extends")
    if not ext:
        return job
    result: dict = {}
    for parent in [ext] if isinstance(ext, str) else ext:
        if parent in jobs and parent not in seen:
            result = deep_merge(result, resolve_extends(jobs, parent, seen + (name,)))
    return deep_merge(result, {k: v for k, v in job.items() if k != "extends"})


def check_variables(variables, where: str, errors: Errors) -> None:
    """GitLab only accepts scalars (or {value:, description:}) as variable values."""
    for key, val in (variables or {}).items():
        if isinstance(val, dict) and "value" in val:
            val = val["value"]
        if not isinstance(val, (str, int, float, bool)):
            errors.add(where, f"variable '{key}' must be a string, got {type(val).__name__} ({val!r}); quote it")


def validate_pipeline(path: Path, root: Path, errors: Errors) -> int:
    cfg = resolve_pipeline(path, root, errors)
    where = str(path)
    stages = cfg.get("stages", DEFAULT_STAGES)
    stages = [".pre", *stages, ".post"]
    jobs = {k: v for k, v in cfg.items() if k not in GLOBAL_KEYWORDS and isinstance(v, dict)}
    check_variables(cfg.get("variables"), f"{where} (global)", errors)
    real_jobs = [j for j in jobs if not j.startswith(".")]
    for name, job in jobs.items():
        ext = job.get("extends")
        for parent in [ext] if isinstance(ext, str) else (ext or []):
            if parent not in jobs:
                errors.add(where, f"job '{name}' extends unknown '{parent}'")
    for name in real_jobs:
        job = resolve_extends(jobs, name)
        if "script" not in job and "trigger" not in job:
            errors.add(where, f"job '{name}' has no script (after extends)")
        stage = job.get("stage", "test")
        if stage not in stages:
            errors.add(where, f"job '{name}' uses stage '{stage}' not in stages {stages[1:-1]}")
        for need in job.get("needs", []) or []:
            target = need if isinstance(need, str) else need.get("job")
            if target and target not in real_jobs:
                errors.add(where, f"job '{name}' needs unknown job '{target}'")
        env = job.get("environment")
        if isinstance(env, dict) and env.get("on_stop") and env["on_stop"] not in real_jobs:
            errors.add(where, f"job '{name}' on_stop points at unknown job '{env['on_stop']}'")
        if isinstance(env, dict) and "url" in env and not env["url"]:
            errors.add(where, f"job '{name}' has an empty environment url")
        check_variables(job.get("variables"), f"{where} job '{name}'", errors)
        if job.get("when") and job["when"] not in JOB_WHEN:
            errors.add(where, f"job '{name}' has invalid when '{job['when']}'")
        for rule in job.get("rules", []) or []:
            bad = set(rule) - RULE_KEYS
            if bad:
                errors.add(where, f"job '{name}' rule has unknown keys {sorted(bad)}")
            if rule.get("when") and rule["when"] not in JOB_WHEN:
                errors.add(where, f"job '{name}' rule has invalid when '{rule['when']}'")
    return len(real_jobs)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    ap.add_argument("pipelines", nargs="*", type=Path)
    args = ap.parse_args()
    errors = Errors()

    components = sorted((args.root / "gitlab-ci" / "templates").glob("*/template.yml"))
    for c in components:
        validate_component(c, errors)
    print(f"components checked: {len(components)}")

    for p in args.pipelines:
        n = validate_pipeline(p, args.root, errors)
        print(f"pipeline {p}: {n} jobs")

    for e in errors:
        print(f"ERROR {e}", file=sys.stderr)
    print("OK" if not errors else f"{len(errors)} error(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
