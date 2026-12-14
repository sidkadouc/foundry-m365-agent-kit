"""Bloque tout contenu identifiant (client, tenant, abonnement, ressources, personnes) dans le dépôt.

Les motifs interdits sont stockés encodés en base64 pour que ce fichier ne contienne jamais
de valeur sensible en clair. Les valeurs propres à un tenant de test vivent dans l'environnement
(azd env / .env), jamais dans un fichier suivi par git.

Contrôles :
  1. motifs interdits (liste encodée + motifs additionnels paramétrables) ;
  2. GUID : tout GUID qui n'est pas un placeholder évident (au plus deux chiffres hexadécimaux
     distincts : 00000000-..., 11111111-..., aaaaaaaa-...) ou listé dans tools/guid_allowlist.txt est refusé ;
  3. domaines *.onmicrosoft.com et hôtes Azure (*.azurecontainerapps.io, *.azurewebsites.net,
     *.azure-api.net, *.azurecr.io, ...) qui ne sont pas des placeholders (contoso, example, <...>, ${...}).

Paramétrage :
  --extra PATTERN            motif additionnel (répétable), insensible à la casse ;
  --extra-file FICHIER       un motif par ligne (ligne vide ou # ignorée) ;
  ANON_GUARD_EXTRA           motifs additionnels séparés par « | » ;
  tools/anonymization_extra.txt (non suivi, voir .gitignore) lu automatiquement s'il existe.

Usage :
  python tools/anonymization_guard.py            # fichiers indexés (pré-commit)
  python tools/anonymization_guard.py --all      # tous les fichiers suivis + non suivis
  python tools/anonymization_guard.py --encode 'valeur'   # affiche la forme base64 à ajouter
"""

from __future__ import annotations

import argparse
import base64
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Valeurs encodées : ne jamais ajouter de motif en clair ici. Utiliser --encode.
ENCODED_PATTERNS = [
    "Y2ZjOGM4NzI=",
    "ZGlheDg4MTM4ODU0",
    "a2tjaW1t",
    "Ymx1ZXJpdmVy",
    "Yzc2MGIxMjE=",
    "NjdmZWQ5Njc=",
    "Y2M1MDhhYzU=",
    "NDUxMzhjZDc=",
    "OTNkMjNhZTc=",
    "c2lrYWRvdWM=",
    "aWRmbQ==",
    "b3h5Z2Vu",
    "ZWFzeXZpc3Rh",
    "MjU3NjExYTk=",
    "cGlpYXV0bw==",
    "bmFoZGk=",
    "Z3Jpb2w=",
    "aG1pZGk=",
    "bGFtYXJjaGU=",
    "ZGUtZnJhbmNlIG1vYmlsaXQ=",
]
SKIP_SUFFIXES = {".png", ".jpg", ".jpeg", ".gif", ".ico", ".zip", ".pdf", ".pyc", ".drawio"}
SELF_PATH = Path(__file__).resolve()

GUID_RE = re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b")
TENANT_DOMAIN_RE = re.compile(r"\b([a-z0-9][a-z0-9-]*)\.onmicrosoft\.com\b", re.IGNORECASE)
AZURE_HOST_RE = re.compile(
    r"\b([a-z0-9][a-z0-9.-]*)\.(?:azurecontainerapps\.io|azurewebsites\.net|azure-api\.net|"
    r"services\.ai\.azure\.com|cognitiveservices\.azure\.com|openai\.azure\.com|"
    r"vault\.azure\.net|blob\.core\.windows\.net|azurecr\.io)\b",
    re.IGNORECASE,
)
PLACEHOLDER_HINTS = ("contoso", "example", "fabrikam", "placeholder", "<", "{", "$", "xxx", "your", "demo-", "myagent", "my-")


def load_patterns(args: argparse.Namespace) -> list[str]:
    patterns = [base64.b64decode(p).decode() for p in ENCODED_PATTERNS]
    patterns += list(args.extra)
    if os.environ.get("ANON_GUARD_EXTRA"):
        patterns += os.environ["ANON_GUARD_EXTRA"].split("|")
    extra_files = list(args.extra_file)
    local_extra = ROOT / "tools" / "anonymization_extra.txt"
    if local_extra.exists():
        extra_files.append(str(local_extra))
    for f in extra_files:
        for line in Path(f).read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#"):
                patterns.append(line)
    return [p.lower() for p in patterns if p]


def load_guid_allowlist() -> set[str]:
    allow = ROOT / "tools" / "guid_allowlist.txt"
    values: set[str] = set()
    if allow.exists():
        for line in allow.read_text(encoding="utf-8").splitlines():
            token = line.split("#", 1)[0].strip().lower()
            if token:
                values.add(token)
    return values


def is_placeholder_guid(guid: str) -> bool:
    return len(set(guid.replace("-", "").lower())) <= 2


def git(*args: str) -> list[str]:
    out = subprocess.run(["git", *args], capture_output=True, text=True, check=True, cwd=ROOT).stdout
    return [line for line in out.splitlines() if line]


def files_to_scan(scan_all: bool) -> list[str]:
    if scan_all:
        return git("ls-files", "--cached", "--others", "--exclude-standard")
    return git("diff", "--cached", "--name-only", "--diff-filter=ACMR")


def content_of(path: str, scan_all: bool) -> str:
    if scan_all:
        return (ROOT / path).read_text(encoding="utf-8", errors="ignore")
    return subprocess.run(
        ["git", "show", f":{path}"], capture_output=True, text=True, encoding="utf-8", errors="ignore", cwd=ROOT
    ).stdout


def is_placeholder_host(token: str) -> bool:
    low = token.lower()
    return any(h in low for h in PLACEHOLDER_HINTS)


def scan_text(path: str, text: str, patterns: list[str], allow: set[str]) -> list[str]:
    hits: list[str] = []
    low_path = path.lower()
    for i, pattern in enumerate(patterns):
        if pattern in low_path:
            hits.append(f"{path}: motif interdit #{i} dans le nom de fichier")
    for n, line in enumerate(text.splitlines(), 1):
        low = line.lower()
        for i, pattern in enumerate(patterns):
            if pattern in low:
                hits.append(f"{path}:{n}: motif interdit #{i}")
        for m in GUID_RE.finditer(line):
            g = m.group(0).lower()
            if not is_placeholder_guid(g) and g not in allow:
                hits.append(f"{path}:{n}: GUID non autorisé {g[:8]}… (placeholder ou tools/guid_allowlist.txt)")
        for m in TENANT_DOMAIN_RE.finditer(line):
            if not is_placeholder_host(m.group(1)):
                hits.append(f"{path}:{n}: domaine de tenant réel probable ({m.group(0)})")
        for m in AZURE_HOST_RE.finditer(line):
            if not is_placeholder_host(m.group(0)):
                hits.append(f"{path}:{n}: hôte Azure réel probable ({m.group(0)})")
    return hits


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--all", action="store_true", help="scanner tous les fichiers suivis et non suivis")
    parser.add_argument("--extra", action="append", default=[], help="motif additionnel")
    parser.add_argument("--extra-file", action="append", default=[], help="fichier de motifs additionnels")
    parser.add_argument("--encode", metavar="VALEUR", help="affiche la forme base64 d'un motif")
    args = parser.parse_args()

    if args.encode is not None:
        print(base64.b64encode(args.encode.encode()).decode())
        return 0

    patterns = load_patterns(args)
    allow = load_guid_allowlist()
    hits: list[str] = []
    for path in files_to_scan(args.all):
        full = ROOT / path
        if full.suffix.lower() in SKIP_SUFFIXES or not full.exists() or full.resolve() == SELF_PATH:
            continue
        hits += scan_text(path, content_of(path, args.all), patterns, allow)
    if hits:
        print("Garde d'anonymisation : contenu identifiant détecté.", file=sys.stderr)
        print("\n".join(hits), file=sys.stderr)
        print("Remplacer par un placeholder (<tenant-id>, contoso, demo-accueil.example).", file=sys.stderr)
        return 1
    print("Garde d'anonymisation : OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
