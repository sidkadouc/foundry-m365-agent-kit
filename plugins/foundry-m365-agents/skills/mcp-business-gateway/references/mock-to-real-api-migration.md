# Migration du bouchon vers l'API métier réelle sans toucher à l'agent

L'objectif central de la passerelle MCP métier est de permettre une **transition transparente** entre un simulateur de démonstration/pilote et le système métier réel (ITSM, ERP, back-office sur site ou SaaS), **sans modifier ni les prompts, ni les définitions d'outils de l'agent, ni le widget Copilot** (`[PROUVÉ]` ADR-004, ADR-006).

## 1. Contrat d'interface stable (`BusinessAdapter` / `ItsmAdapter`)

Isoler toute connaissance du système aval derrière un `Protocol` minimal de 3 méthodes (`[PROUVÉ]`) :

```python
from dataclasses import dataclass
from typing import Any, Protocol


@dataclass(frozen=True)
class BackendResult:
    status: int
    body: dict[str, Any] | list[Any] | None


class BusinessAdapter(Protocol):
    async def role(self, oid: str) -> str | None:
        """Résout le rôle métier autorisé pour cet oid Entra (None = inconnu -> 403)."""
        ...

    async def call(
        self,
        oid: str,
        operation: str,
        path: str,
        query: dict[str, Any] | None = None,
        body: dict[str, Any] | None = None,
        idempotency_key: str | None = None,
    ) -> BackendResult:
        """Exécute une opération métier normalisée et retourne un statut + payload JSON."""
        ...

    async def reset(self) -> None:
        """Réinitialise l'état (actif uniquement sur le bouchon en environnement de démo)."""
        ...
```

### Table fixe d'opérations nommées (`OPERATIONS`) (`[PROUVÉ]`)

Déclarer dans la passerelle une table fermée d'opérations métier nommées (ex. 13 opérations couvrant consultation de profil/dossiers, suivi, création de demande, commentaires, préparation, validation d'étape, déclaration d'arrivée). Chaque entrée associe :
- le **nom d'outil MCP** exposé à l'agent (`<domaine>_<action>`) ;
- la **méthode et route logique** ;
- les **rôles autorisés** (`ROLE_OPS`) ;
- le caractère **lecture** vs **écriture** (idempotence obligatoire sur les créations) ;
- le besoin éventuel de **nettoyage (`sanitize`)** des champs internes en réponse.

## 2. Comparatif : `MockAdapter` vs `TargetApiAdapter`

| Dimension | `MockAdapter` (phase pilote / CI) | `TargetApiAdapter` (phase production) |
| --- | --- | --- |
| **Exécution** | Application ASGI appelée **in-process** dans le conteneur ACA : **zéro port réseau exposé** portant un en-tête `X-User-Object-Id` non signé (`[PROUVÉ]`) | Client `httpx.AsyncClient` vers l'API réelle via `snet-aca` → Pare-feu hub (TCP 443) → VPN / ExpressRoute (ou SaaS autorisé) (`[PROUVÉ]` / `[DÉDUIT]`) |
| **Persistance** | Azure Blob Storage (Managed Identity + NSP ou PE) ou mémoire en tests unitaires (`[PROUVÉ]`) | Système métier cible (la passerelle conserve uniquement un stockage léger pour les clés d'idempotence si l'API cible ne supporte pas nativement l'idempotence) (`[DÉDUIT]`) |
| **Authentification aval** | Aucune (in-process) | Au choix selon l'API cible : **Managed Identity Entra** (jeton Bearer), **compte de service / OAuth client credentials** (secret dans Key Vault), ou **mTLS** via APIM phase 2 (`[PROUVÉ]` ADR-004) |
| **Mappage d'identité** | Table d'alias `oid -> rôle` en configuration de démo | Résolution `oid` → compte/groupe métier via annuaire Entra (groupes de sécurité) ou API utilisateurs du système cible (`[DÉDUIT]`) |
| **Traduction des données** | Payload déjà au format du contrat canonique | Mapping champs API cible ↔ schéma canonique de la passerelle + conservation de **`sanitize()`** en défense en profondeur (`[PROUVÉ]`) |
| **Réinitialisation (`reset`)** | Active en mode démo (`reset-demo`) | **Désactivée / refusée (`403` ou `405`)** sur l'adaptateur réel (`[PROUVÉ]` / `[DÉDUIT]`) |

## 3. Ce qui NE change PAS lors de la bascule (`[PROUVÉ]`)

Lorsque vous basculez une variable de configuration (ex. `BACKEND_MODE=mock` → `BACKEND_MODE=target` + `TARGET_API_BASE_URL` + secret Key Vault) :
- **Zéro changement** dans le code de l'agent hébergé ni dans `McpItsmClient` / `McpItsmTransport`.
- **Zéro changement** dans les prompts système, compétences d'agent ou cartes adaptatives de confirmation.
- **Zéro changement** dans la double authentification (jeton Entra agent + en-tête HMAC utilisateur).
- **Zéro changement** dans les outils exposés à M365 Copilot ni dans le manifeste Teams.

## 4. Points de vigilance spécifiques aux API métier d'entreprise (`[PROUVÉ]` ADR-004 & `[DÉDUIT]`)

1. **API conçue pour un navigateur (session Windows / IIS + jeton CSRF)** : si le système cible exige des cookies de session et une protection CSRF, ne jamais tenter d'émuler une session navigateur dans la passerelle ; convenir avec l'équipe du système cible d'une route API authentifiée par jeton Entra / compte de service / mTLS avec exemption CSRF dédiée (`[PROUVÉ]` ADR-004).
2. **Auditabilité de l'utilisateur final** : lorsqu'un compte de service technique est utilisé vers le backend, journaliser systématiquement côté passerelle (`oid`, `operation`, horodatage, référence créée, résultat HTTP) et transmettre un champ d'audit / demandeur dans le payload métier si l'API cible le permet (`[PROUVÉ]` ADR-002/004).
3. **Gestion des codes d'erreur métier** : traduire les erreurs de l'API cible (`400`, `403`, `404`, `409`, `422`, `502`/`503`) en codes structurés homogènes sans jamais remonter de stacktrace, de jeton ou de message SQL brut au modèle ou à l'utilisateur (`[PROUVÉ]`).
4. **Concurrence et pagination** : vérifier si l'API cible renvoie une version/ETag sur ses tickets ; sinon, limiter les mutations concurrentes dans la passerelle et documenter la fenêtre de fraîcheur (`[DÉDUIT]`).

## 5. Tests de contrat et sonde E2E (`itsm_e2e`) (`[PROUVÉ]`)

Pour garantir qu'un `TargetApiAdapter` (ou toute évolution du `MockAdapter`) respecte exactement le contrat attendu par l'agent, exécuter la **même suite de tests de contrat** sur les deux adaptateurs (`[PROUVÉ]`) :

1. **Authentification & anti-rejeu** :
   - Rejet sans Bearer (`401`), rejet d'un `appid` applicatif non autorisé (`401`), rejet d'un en-tête HMAC manquant, expiré (> 120 s), rejoué (même nonce) ou altéré sur le corps (`401`), rejet d'un corps > 256 Kio (`413`).
2. **Contrôle de rôles & isolation** :
   - Compte inconnu → `403`.
   - Collaborateur demandant `support=true`, `internal=true` ou le dossier d'un autre utilisateur → `403`.
   - Absence totale de champs internes (`assistantSummary`, commentaires internes) dans les réponses collaborateur/RH (`sanitize`).
3. **Cycle métier multi-rôles (sonde `itsm_e2e`)** :
   - Déclaration / lecture multi-rôles (RH → technicien → collaborateur).
   - Rejeu d'une création avec la même `Idempotency-Key` → retourne la **même** référence sans doublon ; même clé avec payload différent → `409 idempotency_conflict`.
   - Mutation avec `expectedVersion` obsolète → `409`.
   - En environnement de démo/test : nettoyage final (`reset`) vérifié.
