"""Routeur générique POST /invocations pour un agent hébergé Microsoft Foundry.

Ce module fournit un point d'entrée de diagnostic et d'exploitation séparé du canal conversationnel :
- jamais exposé comme outil au modèle LLM (liste blanche explicite `INVOCATION_TASKS`) ;
- compatible avec `ActivityAgentServerHost(routes=[Route("/invocations", ...)])` en hébergement Foundry
  et utilisable en local (ASGI/Starlette ou appels Python directs) ;
- réponses strictement sanitisées : aucun secret, jeton, identifiant sensible ou contenu brut métier.

Tâches exposées :
- `health`          : disponibilité du processus et horodatage UTC ;
- `status`          : état sanitisé de la configuration (modes et drapeaux booléens uniquement) ;
- `knowledge_probe` : test de la base documentaire (nombre de résultats et noms des sources) ;
- `workiq_probe`    : test de délégation Work IQ (propagation de `x-agent-foundry-call-id`,
                      vérifie `delegatedAsCaller` sans renvoyer d'OID ni de jeton) ;
- `gateway_e2e`     : sonde de bout en bout sur la passerelle métier MCP / API (RBAC par rôle,
                      idempotence `Idempotency-Key`, nettoyage optionnel) ;
- `reset_demo`      : réinitialisation contrôlée de la démonstration (protégée par `DEMO_RESET_ENABLED=1`).

Auto-test local sans dépendance Azure :
    python templates/agent/diagnostic_invocations.py --self-test
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import re
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Awaitable, Callable, Protocol

logger = logging.getLogger(__name__)

INVOCATION_TASKS: tuple[str, ...] = (
    "health",
    "status",
    "knowledge_probe",
    "workiq_probe",
    "gateway_e2e",
    "reset_demo",
)

# Motifs de secrets susceptibles d'apparaître dans un message d'exception d'un SDK tiers.
_SECRET_PATTERNS = (
    re.compile(r"Bearer\s+[A-Za-z0-9\-._~+/]+=*", re.IGNORECASE),
    re.compile(r"(?:AccountKey|SharedAccessKey|InstrumentationKey|sig|secret|password|token)\s*=\s*[^;\s&'\"]+", re.IGNORECASE),
    re.compile(r"\b[0-9a-fA-F]{32,}\b"),
    re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"),
)


def redact_secrets(text: str, *, max_len: int = 160) -> str:
    """Masque tout motif de jeton/secret avant journalisation ou retour JSON."""
    cleaned = str(text or "")
    for pattern in _SECRET_PATTERNS:
        cleaned = pattern.sub("[REDACTED]", cleaned)
    cleaned = " ".join(cleaned.split())
    return cleaned[:max_len]


def sanitize_error(exc: Exception) -> dict[str, str]:
    """Formate une exception sans pile d'appel ni donnée sensible."""
    return {
        "error": type(exc).__name__,
        "detail": redact_secrets(str(exc)),
    }


class KnowledgeBackend(Protocol):
    async def search(self, query: str, *, top: int = 3) -> list[dict[str, Any]]: ...


class WorkIQBackend(Protocol):
    async def whoami(self, call_headers: dict[str, str]) -> dict[str, Any]: ...


class GatewayBackend(Protocol):
    async def run_e2e(self, *, run_id: str, reset: bool = True) -> list[dict[str, Any]]: ...


ResetCallback = Callable[[], Awaitable[dict[str, Any]]]


@dataclass
class InvocationContext:
    """Dépendances injectées au routeur /invocations (en local ou au démarrage du conteneur Foundry)."""

    orchestration_mode: str = "agentic"
    workiq_mode: str = "toolbox"
    gateway_mode: str = "mcp"
    model_deployment: str = ""
    has_storage: bool = False
    knowledge: KnowledgeBackend | None = None
    workiq: WorkIQBackend | None = None
    gateway: GatewayBackend | None = None
    reset_demo: ResetCallback | None = None
    extra_flags: dict[str, Any] = field(default_factory=dict)


def _extract_foundry_request_meta(headers: dict[str, str]) -> tuple[str, str]:
    """Retourne `(call_id, caller_oid)` depuis le contexte Foundry hébergé ou les en-têtes HTTP."""
    call_id = ""
    caller_oid = ""
    try:
        from azure.ai.agentserver.core import get_request_context  # type: ignore[import-not-found]

        ctx = get_request_context()
        call_id = str(getattr(ctx, "call_id", "") or "")
        subject = getattr(ctx, "original_subject", None)
        caller_oid = str(getattr(subject, "oid", "") or "").lower()
    except Exception:  # noqa: BLE001 - exécution locale sans SDK Foundry
        pass
    if not call_id:
        normalized = {k.lower(): v for k, v in headers.items()}
        call_id = normalized.get("x-agent-foundry-call-id", "")
    return call_id, caller_oid


async def handle_invocation(
    body: Any,
    ctx: InvocationContext,
    *,
    headers: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    """Exécute une tâche /invocations et retourne `(status_code, response_dict)`."""
    if not isinstance(body, dict):
        body = {}
    payload = body.get("input") if isinstance(body.get("input"), dict) else body
    task = str(payload.get("task") or "health").strip()

    if task not in INVOCATION_TASKS:
        return 400, {"error": "unknown_task", "allowed": list(INVOCATION_TASKS)}

    if task == "health":
        return 200, {
            "task": task,
            "result": {
                "ok": True,
                "hosting": "foundry" if os.getenv("FOUNDRY_HOSTING_ENVIRONMENT") else "local",
                "timestampUtc": datetime.now(timezone.utc).isoformat(),
            },
        }

    if task == "status":
        # Uniquement des modes et booléens : jamais de clé, d'URL interne sensible ni d'identifiant.
        return 200, {
            "task": task,
            "result": {
                "orchestrationMode": ctx.orchestration_mode,
                "workiqMode": ctx.workiq_mode,
                "gatewayMode": ctx.gateway_mode,
                "modelConfigured": bool(ctx.model_deployment),
                "knowledgeEnabled": ctx.knowledge is not None,
                "workiqEnabled": ctx.workiq is not None,
                "gatewayEnabled": ctx.gateway is not None,
                "storageEnabled": ctx.has_storage,
                "demoResetEnabled": os.getenv("DEMO_RESET_ENABLED", "").strip() == "1",
                **ctx.extra_flags,
            },
        }

    if task == "knowledge_probe":
        if ctx.knowledge is None:
            return 400, {"task": task, "error": "knowledge_disabled"}
        query = str(payload.get("query") or "procédure d'accès")[:300]
        top = max(1, min(int(payload.get("top") or 3), 10))
        try:
            hits = await ctx.knowledge.search(query, top=top)
        except Exception as exc:  # noqa: BLE001
            logger.warning("knowledge_probe_failed: %s", type(exc).__name__)
            return 500, {"task": task, **sanitize_error(exc)}
        # N'expose que les métadonnées (titre/source/score), jamais d'extraits confidentiels.
        sources = [
            {
                "source": str(hit.get("source") or hit.get("title") or "unknown")[:120],
                "score": hit.get("score"),
            }
            for hit in hits
        ]
        return 200, {"task": task, "result": {"ok": bool(sources), "count": len(sources), "sources": sources}}

    if task == "workiq_probe":
        if ctx.workiq is None:
            return 400, {"task": task, "error": "workiq_disabled"}
        call_id, caller_oid = _extract_foundry_request_meta(headers or {})
        call_headers = {"x-agent-foundry-call-id": call_id} if call_id else {}
        try:
            seen = await ctx.workiq.whoami(call_headers)
        except Exception as exc:  # noqa: BLE001
            logger.warning("workiq_probe_failed: %s", type(exc).__name__)
            return 200, {"task": task, **sanitize_error(exc)}
        seen_id = str(seen.get("id") or "").lower()
        # Ne renvoie jamais l'OID ni l'UPN : uniquement le statut HTTP et la concordance booléenne.
        return 200, {
            "task": task,
            "result": {
                "statusCode": seen.get("statusCode"),
                "hasCallId": bool(call_id),
                "hasSubject": bool(caller_oid),
                "delegatedAsCaller": bool(caller_oid) and bool(seen_id) and seen_id == caller_oid,
            },
        }

    if task == "gateway_e2e":
        if ctx.gateway is None:
            return 400, {"task": task, "error": "gateway_disabled"}
        reset = payload.get("reset") is not False
        run_id = uuid.uuid4().hex[:12]
        try:
            steps = await ctx.gateway.run_e2e(run_id=run_id, reset=reset)
        except Exception as exc:  # noqa: BLE001
            logger.exception("gateway_e2e_failed")
            return 500, {"task": task, **sanitize_error(exc)}
        sanitized_steps = [
            {"step": str(s.get("step", "unknown")), "ok": bool(s.get("ok")), "status": s.get("status")}
            for s in steps
        ]
        ok = bool(sanitized_steps) and all(s["ok"] for s in sanitized_steps)
        logger.info("invocation task=%s ok=%s steps=%d", task, ok, len(sanitized_steps))
        return 200, {
            "task": task,
            "result": {"gatewayMode": ctx.gateway_mode, "ok": ok, "steps": sanitized_steps},
        }

    if task == "reset_demo":
        if os.getenv("DEMO_RESET_ENABLED", "").strip() != "1":
            return 403, {"task": task, "error": "demo_reset_disabled"}
        if ctx.reset_demo is None:
            return 400, {"task": task, "error": "reset_handler_missing"}
        try:
            outcome = await ctx.reset_demo()
        except Exception as exc:  # noqa: BLE001
            logger.exception("reset_demo_failed")
            return 500, {"task": task, **sanitize_error(exc)}
        logger.info("invocation task=%s completed", task)
        return 200, {"task": task, "result": outcome}

    return 400, {"error": "unknown_task"}


def make_invocations_handler(ctx: InvocationContext):
    """Fabrique un handler Starlette pour `Route('/invocations', ..., methods=['POST'])`.

    Exemple d'intégration avec Microsoft Foundry :
        from azure.ai.agentserver.activity import ActivityAgentServerHost
        from starlette.routing import Route

        host = ActivityAgentServerHost(
            routes=[Route("/invocations", make_invocations_handler(ctx), methods=["POST"])]
        )
    """
    from starlette.responses import JSONResponse  # type: ignore[import-not-found]

    async def invocations(request: Any) -> Any:
        try:
            body = await request.json()
        except Exception:  # noqa: BLE001
            body = {}
        status_code, data = await handle_invocation(body, ctx, headers=dict(request.headers))
        return JSONResponse(data, status_code=status_code)

    return invocations


# ---------- Exécution / vérification locale autonome ----------
class _LocalStubKnowledge:
    async def search(self, query: str, *, top: int = 3) -> list[dict[str, Any]]:
        return [{"source": "guide-acces-vpn.md", "score": 0.92}][:top]


class _LocalStubWorkIQ:
    async def whoami(self, call_headers: dict[str, str]) -> dict[str, Any]:
        return {"statusCode": 200, "id": "stub-caller" if call_headers else ""}


class _LocalStubGateway:
    async def run_e2e(self, *, run_id: str, reset: bool = True) -> list[dict[str, Any]]:
        return [
            {"step": "session_by_role", "ok": True, "status": 200},
            {"step": "unauthorized_queue_denied", "ok": True, "status": 403},
            {"step": f"idempotent_create_{run_id[:4]}", "ok": True, "status": 201},
            {"step": "cleanup_reset" if reset else "cleanup_skipped", "ok": True, "status": 200},
        ]


async def _self_test() -> int:
    os.environ["DEMO_RESET_ENABLED"] = "1"
    ctx = InvocationContext(
        model_deployment="demo-model",
        has_storage=True,
        knowledge=_LocalStubKnowledge(),
        workiq=_LocalStubWorkIQ(),
        gateway=_LocalStubGateway(),
        reset_demo=lambda: asyncio.sleep(0, result={"cleared": True}),
    )
    for task in INVOCATION_TASKS:
        code, resp = await handle_invocation({"task": task}, ctx, headers={"x-agent-foundry-call-id": "local-test"})
        if code != 200:
            print(f"KO  {task} -> HTTP {code} {resp}")
            return 1
        print(f"OK  {task} -> {json.dumps(resp, ensure_ascii=False)}")
    # Vérifie que la redaction masque bien un jeton Bearer.
    sample = redact_secrets("Erreur Bearer eyJhbGciOiJIUzI1NiJ9.payload12345.sig1234567890")
    assert "eyJhbG" not in sample and "[REDACTED]" in sample, sample
    print("Auto-test diagnostic_invocations : OK")
    return 0


if __name__ == "__main__":
    import argparse
    import sys

    parser = argparse.ArgumentParser(description="Auto-test local du routeur /invocations.")
    parser.add_argument("--self-test", action="store_true", help="Exécute les 6 tâches avec des bouchons locaux.")
    args = parser.parse_args()
    if args.self_test:
        sys.exit(asyncio.run(_self_test()))
    parser.print_help()
