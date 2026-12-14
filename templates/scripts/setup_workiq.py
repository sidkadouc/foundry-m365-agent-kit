"""Provisionne, vérifie et promeut les connexions et toolboxes Microsoft Foundry pour Work IQ et Agent 365.

Ce gabarit configure :
1. Les connexions ARM du projet Foundry :
   - `<prefix>-workiq-entra` / `<prefix>-workiq-oauth` : Work IQ en lecture seule (`WorkIQAgent.Ask`,
     outils `fetch` et `ask` uniquement — aucune écriture Work IQ).
   - `<prefix>-calendar-entra` / `<prefix>-calendar-oauth` : Agent 365 Calendar (`McpServers.Calendar.All`,
     écriture ciblée : `FindMeetingTimes`, `CreateEvent`, `CancelEvent`).
   - `<prefix>-mail-entra` / `<prefix>-mail-oauth` : Agent 365 Mail (`McpServers.Mail.All`,
     écriture ciblée : `SendEmailWithAttachments`, `CreateDraftMessage`).
2. Les toolboxes Foundry correspondantes (`/toolboxes/<nom>/versions?api-version=v1`) avec filtrage
   strict `allowed_tools` et promotion explicite de `default_version` (`PATCH /toolboxes/<nom>`).
   [PROUVÉ] Sans promotion de `default_version`, le point `/mcp` continue de servir l'ancienne révision.
3. En option :
   - `--dry-run` : affiche le plan complet sans appeler aucune API mutante ;
   - `--check` : vérifie l'existence des connexions et les versions par défaut des toolboxes ;
   - `--promote-toolbox <nom> --version <v>` : promeut uniquement la `default_version` d'une toolbox ;
   - `--direct` (+ `--vault`) : prépare le mode Work IQ direct sans toolbox (recommandé en mode VNet privé).

Zéro identifiant en dur : tous les paramètres viennent de l'environnement (`azd env get-values` ou
variables d'environnement) et des options CLI. Le secret client OAuth2 est lu uniquement dans
`WORKIQ_OAUTH_CLIENT_SECRET` et n'est jamais affiché.

Exemple :
    $env:WORKIQ_OAUTH_CLIENT_SECRET = "<secret>"
    $env:WORKIQ_AUDIENCE = "<workiq-microsoft-app-id>"
    $env:AGENT_TOOLS_AUDIENCE = "<agent365-tools-microsoft-app-id>"
    python templates/scripts/setup_workiq.py --client-id <entra-client-id> --dry-run
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any

ARM_API_VERSION = "2025-06-01"
FOUNDRY_API_VERSION = "v1"
WORKIQ_MCP_URL = "https://workiq.svc.cloud.microsoft/mcp"
WORKIQ_SCOPE = "api://workiq.svc.cloud.microsoft/WorkIQAgent.Ask"

# Moindre privilège : lecture seule sur Work IQ ; écritures ciblées uniquement sur Agenda et Mail.
WORKIQ_ALLOWED_TOOLS = ["fetch", "ask"]
CALENDAR_ALLOWED_TOOLS = ["FindMeetingTimes", "CreateEvent", "CancelEvent"]
MAIL_ALLOWED_TOOLS = ["SendEmailWithAttachments", "CreateDraftMessage"]


@dataclass(frozen=True)
class ProjectConfig:
    subscription_id: str
    tenant_id: str
    resource_group: str
    account_name: str
    project_name: str
    project_endpoint: str
    mcp_server_url: str = ""

    @property
    def project_arm_id(self) -> str:
        return (
            f"/subscriptions/{self.subscription_id}/resourceGroups/{self.resource_group}"
            f"/providers/Microsoft.CognitiveServices/accounts/{self.account_name}"
            f"/projects/{self.project_name}"
        )


def run_cli(cmd: list[str], *, cwd: Path | None = None) -> str:
    completed = subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        cwd=cwd,
        shell=os.name == "nt",
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip()[:400]
        raise SystemExit(f"Échec commande {' '.join(cmd[:3])} : {detail}")
    return completed.stdout


def az_json(*args: str, body: dict[str, Any] | None = None) -> dict[str, Any]:
    cmd = ["az", *args, "-o", "json"]
    if body is not None:
        cmd += ["--body", json.dumps(body)]
    raw = run_cli(cmd)
    return json.loads(raw or "{}")


def load_azd_env(cwd: Path) -> dict[str, str]:
    try:
        raw = run_cli(["azd", "env", "get-values"], cwd=cwd)
    except SystemExit:
        return {}
    values: dict[str, str] = {}
    for line in raw.splitlines():
        key, sep, val = line.partition("=")
        if sep and key.strip():
            values[key.strip()] = val.strip().strip('"')
    return values


def resolve_project_config(args: argparse.Namespace, azd_env: dict[str, str]) -> ProjectConfig:
    def pick(cli_val: str, env_key: str, *, required: bool = True) -> str:
        value = (cli_val or os.environ.get(env_key) or azd_env.get(env_key) or "").strip()
        if required and not value and not args.dry_run:
            raise SystemExit(f"Paramètre manquant : renseigner --{env_key.lower().replace('_', '-')} ou {env_key}.")
        return value or f"<{env_key.lower()}>"

    subscription_id = (
        args.subscription_id
        or os.environ.get("AZURE_SUBSCRIPTION_ID")
        or azd_env.get("AZURE_SUBSCRIPTION_ID")
        or ""
    ).strip()
    if not subscription_id:
        subscription_id = "<azure-subscription-id>" if args.dry_run else az_json("account", "show").get("id", "")
    if not subscription_id:
        raise SystemExit("Impossible de déterminer AZURE_SUBSCRIPTION_ID.")

    return ProjectConfig(
        subscription_id=subscription_id,
        tenant_id=pick(args.tenant_id, "AZURE_TENANT_ID"),
        resource_group=pick(args.resource_group, "AZURE_RESOURCE_GROUP"),
        account_name=pick(args.account_name, "AZURE_AI_ACCOUNT_NAME"),
        project_name=pick(args.project_name, "AZURE_AI_PROJECT_NAME"),
        project_endpoint=pick(args.project_endpoint, "AZURE_AI_PROJECT_ENDPOINT").rstrip("/"),
        mcp_server_url=(
            args.mcp_server_url
            or os.environ.get("GATEWAY_MCP_URL")
            or azd_env.get("GATEWAY_MCP_URL")
            or azd_env.get("MCP_SERVER_URL")
            or ""
        ).strip(),
    )


def http_json(method: str, url: str, token: str, payload: dict[str, Any] | None = None) -> tuple[int, dict[str, Any]]:
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            body = resp.read().decode("utf-8") or "{}"
            return resp.status, json.loads(body)
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")[:300]
        return exc.code, {"error": detail}


def set_azd_var(key: str, value: str, *, dry_run: bool, cwd: Path, redact: bool = False) -> None:
    shown = "<secret-masqué>" if redact else value
    if dry_run:
        print(f"[dry-run] azd env set {key} {shown}")
        return
    run_cli(["azd", "env", "set", key, value], cwd=cwd)
    print(f"azd env : {key} renseigné")


def build_specs(
    cfg: ProjectConfig,
    prefix: str,
    client_id: str,
    client_secret: str,
    workiq_audience: str,
    agent_tools_audience: str,
) -> tuple[dict[str, dict[str, Any]], dict[str, tuple[str, str, list[str]]]]:
    login = f"https://login.microsoftonline.com/{cfg.tenant_id}/oauth2/v2.0"
    a365_base = f"https://agent365.svc.cloud.microsoft/agents/tenants/{cfg.tenant_id}/servers"
    calendar_url = f"{a365_base}/mcp_CalendarTools"
    mail_url = f"{a365_base}/mcp_MailTools"

    def oauth_conn(target: str, scope: str) -> dict[str, Any]:
        return {
            "category": "RemoteTool",
            "authType": "OAuth2",
            "target": target,
            "authorizationUrl": f"{login}/authorize",
            "tokenUrl": f"{login}/token",
            "refreshUrl": f"{login}/token",
            "scopes": [scope, "offline_access"],
            "credentials": {"clientId": client_id, "clientSecret": client_secret},
        }

    def entra_conn(target: str, audience: str, scope: str = "") -> dict[str, Any]:
        props: dict[str, Any] = {
            "category": "RemoteTool",
            "authType": "UserEntraToken",
            "target": target,
            "audience": audience,
        }
        if scope:
            props["scopes"] = [scope]
        return props

    connections = {
        f"{prefix}-workiq-entra": entra_conn(WORKIQ_MCP_URL, workiq_audience, WORKIQ_SCOPE),
        f"{prefix}-workiq-oauth": oauth_conn(WORKIQ_MCP_URL, WORKIQ_SCOPE),
        f"{prefix}-calendar-entra": entra_conn(calendar_url, agent_tools_audience),
        f"{prefix}-calendar-oauth": oauth_conn(
            calendar_url, f"api://{agent_tools_audience}/McpServers.Calendar.All"
        ),
        f"{prefix}-mail-entra": entra_conn(mail_url, agent_tools_audience),
        f"{prefix}-mail-oauth": oauth_conn(mail_url, f"api://{agent_tools_audience}/McpServers.Mail.All"),
    }
    toolboxes = {
        f"{prefix}-workiq-entra": ("workiq", f"{prefix}-workiq-entra", WORKIQ_ALLOWED_TOOLS),
        f"{prefix}-workiq-oauth": ("workiq", f"{prefix}-workiq-oauth", WORKIQ_ALLOWED_TOOLS),
        f"{prefix}-calendar-entra": ("calendar", f"{prefix}-calendar-entra", CALENDAR_ALLOWED_TOOLS),
        f"{prefix}-calendar-oauth": ("calendar", f"{prefix}-calendar-oauth", CALENDAR_ALLOWED_TOOLS),
        f"{prefix}-mail-entra": ("mail", f"{prefix}-mail-entra", MAIL_ALLOWED_TOOLS),
        f"{prefix}-mail-oauth": ("mail", f"{prefix}-mail-oauth", MAIL_ALLOWED_TOOLS),
    }
    return connections, toolboxes


def promote_toolbox(endpoint: str, toolbox_name: str, version: str, token: str, *, dry_run: bool) -> None:
    url = f"{endpoint}/toolboxes/{toolbox_name}?api-version={FOUNDRY_API_VERSION}"
    if dry_run:
        print(f"[dry-run] PATCH {url} -> default_version={version}")
        return
    status, data = http_json("PATCH", url, token, {"default_version": version})
    if status >= 400:
        raise SystemExit(f"Promotion toolbox {toolbox_name} vers v{version} échouée ({status}) : {data}")
    print(f"Toolbox {toolbox_name} : default_version promue à {version}")


def run_check(cfg: ProjectConfig, prefix: str, *, dry_run: bool) -> int:
    conn_names = [
        f"{prefix}-workiq-entra",
        f"{prefix}-workiq-oauth",
        f"{prefix}-calendar-entra",
        f"{prefix}-calendar-oauth",
        f"{prefix}-mail-entra",
        f"{prefix}-mail-oauth",
    ]
    if dry_run:
        for name in conn_names:
            print(f"[dry-run] GET ARM connection {cfg.project_arm_id}/connections/{name}")
            print(f"[dry-run] GET Foundry toolbox {cfg.project_endpoint}/toolboxes/{name}?api-version={FOUNDRY_API_VERSION}")
        return 0

    token = az_json("account", "get-access-token", "--scope", "https://ai.azure.com/.default")["accessToken"]
    missing = 0
    for name in conn_names:
        arm_url = f"https://management.azure.com{cfg.project_arm_id}/connections/{name}?api-version={ARM_API_VERSION}"
        try:
            conn = az_json("rest", "--method", "get", "--url", arm_url)
            auth = conn.get("properties", {}).get("authType", "?")
            print(f"OK  connexion {name} (authType={auth})")
        except SystemExit:
            print(f"KO  connexion absente : {name}")
            missing += 1

        tb_url = f"{cfg.project_endpoint}/toolboxes/{name}?api-version={FOUNDRY_API_VERSION}"
        status, data = http_json("GET", tb_url, token)
        if status == 200:
            print(f"OK  toolbox   {name} (default_version={data.get('default_version')})")
        else:
            print(f"KO  toolbox   {name} (HTTP {status})")
            missing += 1
    return 1 if missing else 0


def run_direct(cfg: ProjectConfig, client_id: str, secret: str, *, vault: bool, dry_run: bool, cwd: Path, agent_name: str) -> int:
    base_url = cfg.mcp_server_url.removesuffix("/mcp")
    if not base_url.startswith("https://"):
        if dry_run:
            base_url = "https://<gateway-mcp-fqdn>"
        else:
            raise SystemExit("Passerelle MCP requise en mode --direct : renseigner GATEWAY_MCP_URL ou --mcp-server-url.")
    set_azd_var("WORKIQ_CLIENT_ID", client_id, dry_run=dry_run, cwd=cwd)
    set_azd_var("WORKIQ_AUTH_BASE_URL", base_url, dry_run=dry_run, cwd=cwd)
    set_azd_var("WORKIQ_CLIENT_SECRET", secret, dry_run=dry_run, cwd=cwd, redact=True)
    if vault:
        set_azd_var("WORKIQ_CLIENT_SECRET_IN_VAULT", "true", dry_run=dry_run, cwd=cwd)
    print(f"\nURI de redirection (plateforme Web) à ajouter à l'application Entra {client_id} :")
    print(f"  {base_url}/workiq/callback")
    print(f"Puis exécuter : azd provision && azd env set WORKIQ_MODE direct && azd deploy {agent_name}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--client-id", default=os.environ.get("WORKIQ_OAUTH_CLIENT_ID", ""), help="Application (client) ID Entra.")
    parser.add_argument("--toolbox-prefix", default=os.environ.get("TOOLBOX_PREFIX", "assistant"), help="Préfixe des connexions et toolboxes.")
    parser.add_argument("--agent-name", default=os.environ.get("AGENT_NAME", "my-assistant"), help="Nom du service agent dans azure.yaml.")
    parser.add_argument("--workiq-audience", default=os.environ.get("WORKIQ_AUDIENCE", ""), help="Application ID publié de Work IQ (env WORKIQ_AUDIENCE).")
    parser.add_argument("--agent-tools-audience", default=os.environ.get("AGENT_TOOLS_AUDIENCE", ""), help="Application ID publié d'Agent 365 Tools (env AGENT_TOOLS_AUDIENCE).")
    parser.add_argument("--subscription-id", default="", help="Override AZURE_SUBSCRIPTION_ID.")
    parser.add_argument("--tenant-id", default="", help="Override AZURE_TENANT_ID.")
    parser.add_argument("--resource-group", default="", help="Override AZURE_RESOURCE_GROUP.")
    parser.add_argument("--account-name", default="", help="Override AZURE_AI_ACCOUNT_NAME.")
    parser.add_argument("--project-name", default="", help="Override AZURE_AI_PROJECT_NAME.")
    parser.add_argument("--project-endpoint", default="", help="Override AZURE_AI_PROJECT_ENDPOINT.")
    parser.add_argument("--mcp-server-url", default="", help="Override GATEWAY_MCP_URL (mode --direct).")
    parser.add_argument("--direct", action="store_true", help="Mode Work IQ direct sans toolbox (recommandé en mode entreprise/VNet).")
    parser.add_argument("--vault", action="store_true", help="Avec --direct : activer le stockage du secret client dans Key Vault.")
    parser.add_argument("--check", action="store_true", help="Vérifie les connexions et toolboxes existantes sans modification.")
    parser.add_argument("--promote-toolbox", default="", help="Nom exact d'une toolbox dont il faut promouvoir la default_version.")
    parser.add_argument("--version", default="", help="Version cible pour --promote-toolbox.")
    parser.add_argument("--dry-run", action="store_true", help="Affiche les opérations sans effectuer d'appel mutant.")
    args = parser.parse_args()

    cwd = Path.cwd()
    azd_env = load_azd_env(cwd)
    cfg = resolve_project_config(args, azd_env)

    if args.check:
        return run_check(cfg, args.toolbox_prefix, dry_run=args.dry_run)

    if args.promote_toolbox:
        if not args.version:
            raise SystemExit("--promote-toolbox exige --version <numero>.")
        token = "" if args.dry_run else az_json("account", "get-access-token", "--scope", "https://ai.azure.com/.default")["accessToken"]
        promote_toolbox(cfg.project_endpoint, args.promote_toolbox, args.version, token, dry_run=args.dry_run)
        return 0

    client_id = args.client_id.strip() or ("<entra-client-id>" if args.dry_run else "")
    client_secret = os.environ.get("WORKIQ_OAUTH_CLIENT_SECRET", "").strip()
    if not client_id:
        raise SystemExit("Renseigner --client-id ou WORKIQ_OAUTH_CLIENT_ID.")
    if not client_secret:
        if args.dry_run:
            client_secret = "<workiq-oauth-client-secret>"
        else:
            raise SystemExit("Définir WORKIQ_OAUTH_CLIENT_SECRET dans l'environnement (jamais en argument CLI).")

    if args.direct:
        return run_direct(
            cfg,
            client_id,
            client_secret,
            vault=args.vault,
            dry_run=args.dry_run,
            cwd=cwd,
            agent_name=args.agent_name,
        )

    workiq_aud = args.workiq_audience.strip() or ("<workiq-microsoft-app-id>" if args.dry_run else "")
    a365_aud = args.agent_tools_audience.strip() or ("<agent365-tools-microsoft-app-id>" if args.dry_run else "")
    if not workiq_aud or not a365_aud:
        raise SystemExit(
            "Renseigner --workiq-audience (WORKIQ_AUDIENCE) et --agent-tools-audience (AGENT_TOOLS_AUDIENCE). "
            "Voir Microsoft Learn ou `az ad sp list --display-name ...`."
        )

    connections, toolboxes = build_specs(cfg, args.toolbox_prefix, client_id, client_secret, workiq_aud, a365_aud)
    redirects: list[str] = []

    for name, props in connections.items():
        arm_url = f"https://management.azure.com{cfg.project_arm_id}/connections/{name}?api-version={ARM_API_VERSION}"
        if args.dry_run:
            print(f"[dry-run] PUT {arm_url} (authType={props['authType']}, target={props['target']})")
        else:
            created = az_json("rest", "--method", "put", "--url", arm_url, body={"properties": props})
            redirect = created.get("properties", {}).get("redirectUrl")
            if redirect:
                redirects.append(redirect)
            print(f"Connexion {name} : OK")

    token = "" if args.dry_run else az_json("account", "get-access-token", "--scope", "https://ai.azure.com/.default")["accessToken"]

    for name, (label, conn_name, allowed_tools) in toolboxes.items():
        tool_def: dict[str, Any] = {
            "type": "mcp",
            "server_label": label,
            "require_approval": "never",
            "project_connection_id": f"{cfg.project_arm_id}/connections/{conn_name}",
            "allowed_tools": allowed_tools,
        }
        create_url = f"{cfg.project_endpoint}/toolboxes/{name}/versions?api-version={FOUNDRY_API_VERSION}"
        if args.dry_run:
            print(f"[dry-run] POST {create_url} (allowed_tools={allowed_tools})")
            promote_toolbox(cfg.project_endpoint, name, "<nouvelle-version>", token, dry_run=True)
            continue

        status, data = http_json(
            "POST",
            create_url,
            token,
            {"description": f"Toolbox {label} ({conn_name})", "tools": [tool_def]},
        )
        if status >= 400:
            raise SystemExit(f"Création toolbox {name} échouée ({status}) : {data}")
        version = str(data.get("version") or "")
        if not version:
            raise SystemExit(f"Réponse toolbox {name} sans champ 'version' : {data}")
        promote_toolbox(cfg.project_endpoint, name, version, token, dry_run=False)

    # Ordre important : la toolbox OAuth2 en premier (seule capable de résoudre l'utilisateur dans Teams),
    # puis UserEntraToken en repli hors Teams.
    def tb_mcp_url(suffix: str) -> str:
        return f"{cfg.project_endpoint}/toolboxes/{args.toolbox_prefix}-{suffix}/mcp?api-version={FOUNDRY_API_VERSION}"

    env_updates = {
        "WORKIQ_TOOLBOX_ENDPOINT": f"{tb_mcp_url('workiq-oauth')},{tb_mcp_url('workiq-entra')}",
        "WORKIQ_CALENDAR_ENDPOINT": f"{tb_mcp_url('calendar-oauth')},{tb_mcp_url('calendar-entra')}",
        "WORKIQ_MAIL_ENDPOINT": f"{tb_mcp_url('mail-oauth')},{tb_mcp_url('mail-entra')}",
    }
    for key, val in env_updates.items():
        set_azd_var(key, val, dry_run=args.dry_run, cwd=cwd)

    if redirects:
        print(f"\nURI de redirection (plateforme Web) à ajouter à l'application Entra {client_id} :")
        for uri in sorted(set(redirects)):
            print(f"  {uri}")
    elif args.dry_run:
        print("\n[dry-run] Les URI de redirection retournées par ARM seront affichées lors de l'exécution réelle.")
    print(f"Puis redéployer l'agent : azd deploy {args.agent_name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
