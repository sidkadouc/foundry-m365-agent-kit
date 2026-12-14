"""Valide l'intégrité structurelle du kit (plugin, marketplace, skills, agents, liens).

Contrôles effectués :
  1. JSON valides : .github/plugin/marketplace.json, plugins/foundry-m365-agents/plugin.json, mcp.json ;
  2. cohérence entre marketplace.json (source, name, version) et plugin.json ;
  3. front matter YAML de chaque SKILL.md et *.agent.md :
     - clés obligatoires `name` et `description` présentes et non vides ;
     - `name` en kebab-case ASCII (^[a-z0-9]+(?:-[a-z0-9]+)*$) ;
     - pour SKILL.md : `name` identique au nom du dossier parent ;
     - `description` >= 30 caractères ;
  4. taille raisonnable de chaque SKILL.md (recommandé <= 220 lignes) ;
  5. existence de chaque lien Markdown relatif dans README.md, docs/, plugins/, templates/ ;
  6. chaque fichier de references/*.md d'une skill est référencé depuis son SKILL.md ;
  7. chaque fichier .agent.md fait référence à au moins une skill existante du kit.

Usage :
  python tools/validate_kit.py
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PLUGIN_DIR = ROOT / "plugins" / "foundry-m365-agents"
MARKETPLACE_PATH = ROOT / ".github" / "plugin" / "marketplace.json"
PLUGIN_JSON_PATH = PLUGIN_DIR / "plugin.json"
MCP_JSON_PATH = PLUGIN_DIR / "mcp.json"
SKILLS_DIR = PLUGIN_DIR / "skills"
AGENTS_DIR = PLUGIN_DIR / "com.github.copilot" / "agents"

KEBAB_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
MD_LINK_RE = re.compile(r"\[[^\]]+\]\(([^)]+)\)")
FENCE_RE = re.compile(r"^\s*```")
MAX_SKILL_LINES = 220


def parse_front_matter(path: Path) -> tuple[dict[str, str], str, list[str]]:
    errors: list[str] = []
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return {}, text, [f"{path.relative_to(ROOT)}: front matter YAML manquant (doit commencer par ---)"]
    end_idx = None
    for idx in range(1, len(lines)):
        if lines[idx].strip() == "---":
            end_idx = idx
            break
    if end_idx is None:
        return {}, text, [f"{path.relative_to(ROOT)}: front matter YAML non fermé"]
    meta: dict[str, str] = {}
    for raw in lines[1:end_idx]:
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if ":" not in raw:
            errors.append(f"{path.relative_to(ROOT)}: ligne front matter invalide : {raw!r}")
            continue
        k, v = raw.split(":", 1)
        val = v.strip()
        if len(val) >= 2 and ((val[0] == '"' and val[-1] == '"') or (val[0] == "'" and val[-1] == "'")):
            val = val[1:-1]
        meta[k.strip()] = val
    body = "\n".join(lines[end_idx + 1 :])
    return meta, body, errors


def check_json_manifests(errors: list[str]) -> None:
    if not MARKETPLACE_PATH.exists():
        errors.append("Fichier manquant : .github/plugin/marketplace.json")
        return
    if not PLUGIN_JSON_PATH.exists():
        errors.append("Fichier manquant : plugins/foundry-m365-agents/plugin.json")
        return
    try:
        marketplace = json.loads(MARKETPLACE_PATH.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        errors.append(f".github/plugin/marketplace.json: JSON invalide ({exc})")
        return
    try:
        plugin = json.loads(PLUGIN_JSON_PATH.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        errors.append(f"plugins/foundry-m365-agents/plugin.json: JSON invalide ({exc})")
        return

    for key in ("name", "version", "description"):
        if not plugin.get(key):
            errors.append(f"plugin.json: champ obligatoire manquant '{key}'")

    plugins = marketplace.get("plugins") or []
    match = next((p for p in plugins if p.get("name") == plugin.get("name")), None)
    if match is None:
        errors.append(f"marketplace.json: aucune entrée ne correspond au plugin '{plugin.get('name')}'")
    else:
        src = (ROOT / match.get("source", "")).resolve()
        if src != PLUGIN_DIR.resolve():
            errors.append(f"marketplace.json: source '{match.get('source')}' ne pointe pas vers {PLUGIN_DIR.relative_to(ROOT)}")
        if match.get("version") != plugin.get("version"):
            errors.append(
                f"Version incohérente entre marketplace.json ({match.get('version')}) et plugin.json ({plugin.get('version')})"
            )

    if MCP_JSON_PATH.exists():
        try:
            mcp = json.loads(MCP_JSON_PATH.read_text(encoding="utf-8"))
            if "mcpServers" not in mcp or not isinstance(mcp["mcpServers"], dict):
                errors.append("mcp.json: clé 'mcpServers' attendue (objet JSON)")
        except json.JSONDecodeError as exc:
            errors.append(f"mcp.json: JSON invalide ({exc})")


def check_relative_links(md_path: Path, errors: list[str]) -> list[Path]:
    resolved_targets: list[Path] = []
    in_fence = False
    for lineno, line in enumerate(md_path.read_text(encoding="utf-8").splitlines(), 1):
        if FENCE_RE.match(line):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        for m in MD_LINK_RE.finditer(line):
            raw_target = m.group(1).strip()
            if not raw_target or raw_target.startswith(("#", "http://", "https://", "mailto:")):
                continue
            target_no_anchor = raw_target.split("#", 1)[0].strip()
            if not target_no_anchor:
                continue
            target = (md_path.parent / target_no_anchor).resolve()
            if not target.exists():
                errors.append(f"{md_path.relative_to(ROOT)}:{lineno}: lien relatif cassé -> {raw_target}")
            else:
                resolved_targets.append(target)
    return resolved_targets


def check_skills(errors: list[str], warnings: list[str]) -> set[str]:
    skill_names: set[str] = set()
    if not SKILLS_DIR.exists():
        errors.append("Dossier manquant : plugins/foundry-m365-agents/skills")
        return skill_names
    skill_dirs = sorted(p for p in SKILLS_DIR.iterdir() if p.is_dir())
    if not skill_dirs:
        errors.append("Aucune skill trouvée dans plugins/foundry-m365-agents/skills")
        return skill_names

    for sdir in skill_dirs:
        skill_md = sdir / "SKILL.md"
        if not skill_md.exists():
            errors.append(f"{sdir.relative_to(ROOT)}: SKILL.md manquant")
            continue
        meta, _body, fm_errors = parse_front_matter(skill_md)
        errors.extend(fm_errors)
        name = meta.get("name", "")
        desc = meta.get("description", "")
        if not name:
            errors.append(f"{skill_md.relative_to(ROOT)}: champ 'name' manquant")
        elif not KEBAB_RE.match(name):
            errors.append(f"{skill_md.relative_to(ROOT)}: 'name' n'est pas en kebab-case ASCII ({name!r})")
        elif name != sdir.name:
            errors.append(f"{skill_md.relative_to(ROOT)}: 'name' ({name!r}) != dossier ({sdir.name!r})")
        else:
            skill_names.add(name)

        if len(desc) < 30:
            errors.append(f"{skill_md.relative_to(ROOT)}: 'description' absente ou trop courte (< 30 car.)")

        line_count = len(skill_md.read_text(encoding="utf-8").splitlines())
        if line_count > MAX_SKILL_LINES:
            errors.append(
                f"{skill_md.relative_to(ROOT)}: trop long ({line_count} lignes > {MAX_SKILL_LINES}, déplacer les détails dans references/)"
            )

        linked = set(check_relative_links(skill_md, errors))
        refs_dir = sdir / "references"
        if refs_dir.exists():
            for ref in sorted(refs_dir.glob("*.md")):
                check_relative_links(ref, errors)
                if ref.resolve() not in linked:
                    warnings.append(f"{ref.relative_to(ROOT)}: non référencé dans {skill_md.relative_to(ROOT)}")
    return skill_names


def check_agents(skill_names: set[str], errors: list[str]) -> int:
    if not AGENTS_DIR.exists():
        errors.append("Dossier manquant : plugins/foundry-m365-agents/com.github.copilot/agents")
        return 0
    agent_files = sorted(AGENTS_DIR.glob("*.agent.md"))
    if not agent_files:
        errors.append("Aucun agent *.agent.md trouvé")
        return 0

    for afile in agent_files:
        stem = afile.name.removesuffix(".agent.md")
        if not KEBAB_RE.match(stem):
            errors.append(f"{afile.relative_to(ROOT)}: nom de fichier hors kebab-case ASCII")
        meta, body, fm_errors = parse_front_matter(afile)
        errors.extend(fm_errors)
        name = meta.get("name", "")
        desc = meta.get("description", "")
        if not name:
            errors.append(f"{afile.relative_to(ROOT)}: champ 'name' manquant")
        elif not KEBAB_RE.match(name):
            errors.append(f"{afile.relative_to(ROOT)}: 'name' n'est pas en kebab-case ASCII ({name!r})")
        if len(desc) < 30:
            errors.append(f"{afile.relative_to(ROOT)}: 'description' absente ou trop courte (< 30 car.)")
        check_relative_links(afile, errors)
        if skill_names and not any(s in body for s in skill_names):
            errors.append(f"{afile.relative_to(ROOT)}: ne renvoie vers aucune skill connue du kit")
    return len(agent_files)


def check_other_markdown(errors: list[str]) -> int:
    count = 0
    for target in [ROOT / "README.md", *sorted((ROOT / "docs").glob("**/*.md")), *sorted((ROOT / "templates").glob("**/*.md"))]:
        if target.exists():
            check_relative_links(target, errors)
            count += 1
    return count


def main() -> int:
    errors: list[str] = []
    warnings: list[str] = []

    check_json_manifests(errors)
    skill_names = check_skills(errors, warnings)
    agent_count = check_agents(skill_names, errors)
    doc_count = check_other_markdown(errors)

    for w in warnings:
        print(f"AVERTISSEMENT : {w}")
    if errors:
        print("Validation du kit ÉCHOUÉE :", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        return 1

    print(
        f"Validation du kit : OK ({len(skill_names)} skills, {agent_count} agents, {doc_count} docs/README vérifiés, {len(warnings)} avertissement(s))"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
