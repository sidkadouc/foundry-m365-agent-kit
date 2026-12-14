# Arbres de décision opérationnels

Ce document rassemble les **5 arbitrages structurants** d'un projet d'agent hébergé Microsoft Foundry exposé dans Teams et Microsoft 365 Copilot. Chaque branche renvoie vers les preuves (`[PROUVÉ]`, `[DOCUMENTÉ]`, `[DÉDUIT]`) et vers la skill correspondante.

---

## 1. Protocole d'agent : Activity natif vs Responses traduit

*Skill de référence : [`foundry-hosted-agent-m365`](../plugins/foundry-m365-agents/skills/foundry-hosted-agent-m365/SKILL.md).*

```text
Votre agent dans Teams / M365 Copilot a-t-il besoin d'au moins UN de ces comportements ?
  • Cartes adaptatives interactives (Action.Submit / Action.Execute, ex. approbation)
  • Streaming progressif dans Teams 1:1
  • Accueil à l'installation ou notifications proactives 1:1
  • Identité Entra vérifiée directe (aadObjectId, tenantId) dans le code
  │
  ├── OUI ──► Activity natif (`azure-ai-agentserver-activity`, `activity` 2.0.0)
  │           + route `POST /invocations` (`invocations` 1.0.0) pour sondes/routines/eval
  │           [PROUVÉ] [DOCUMENTÉ]
  │
  └── NON (texte simple uniquement, sans carte interactive ni proactif)
              ──► Agent Responses + traduction de canal suffisante [DOCUMENTÉ]
```

**Piège à éviter** : publier un agent Responses vers Teams **ne le convertit pas** en Activity natif `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/azure/foundry/agents/concepts/native-activity-adapter, vérifié 2026-12). Déclarer `activity` et `invocations` à la fois sous `container.protocols` et `agentEndpoint.protocols` dans `azure.yaml` `[PROUVÉ]`.

---

## 2. Mode réseau : Public (avec NSP) vs Entreprise VNet isolé

*Skill de référence : [`foundry-toolbox-vnet`](../plugins/foundry-m365-agents/skills/foundry-toolbox-vnet/SKILL.md).*

> **Décision irréversible** : l'injection VNet (`networkInjections`) doit être posée **dès la création du compte Foundry** ; l'ajout après coup impose la suppression et la purge du compte `[PROUVÉ]`.

```text
La sécurité / conformité impose-t-elle un projet Foundry sans accès public (VNet + PE) ?
  │
  ├── NON (POC / démo rapide)
  │     └── Mode Public (`publicNetworkAccess: Enabled`)
  │         • Azure Policy bloque-t-elle PNA sur Storage Account ?
  │             ├── OUI ──► Storage `SecuredByPerimeter` + NSP (`Enforced`) + MI [PROUVÉ]
  │             └── NON ──► Storage standard avec `allowSharedKeyAccess: false` + MI [PROUVÉ]
  │         • Déploiement via `azd deploy` (avec `GODEBUG=http2client=0`) [PROUVÉ]
  │         • Toolboxes Foundry OAuth2 utilisables pour Work IQ [PROUVÉ]
  │
  └── OUI (Mode entreprise isolé)
        └── `publicNetworkAccess: Disabled` + `networkInjections` (plage 10.x.x.x,
            JAMAIS 192.168.0.0/24) + Private Endpoints + DNS privé + pare-feu hub sans TLS MITM
            • Build ACR privé ──► ACR Task avec identité managée (`AcrPush`) ou runner VNet [PROUVÉ]
            • Work IQ ──► Mode direct PKCE (`WORKIQ_MODE=direct`) obligatoire [DOCUMENTÉ] [PROUVÉ]
            • Ingress Teams / M365 (pas de Private Link M365 [DOCUMENTÉ]) :
                ├── Exception bornée acceptée ──► `enable_m365_public_endpoint: true` (PATCH REST)
                │   sur la route Activity uniquement (filtrage IP Bot Service) [DOCUMENTÉ] [PROUVÉ]
                └── Zéro exception sur Foundry ──► Frontal APIM (`snet-apim` + UDR dédiée) [DÉDUIT]
```

---

## 3. Intégration Microsoft 365 : Work IQ (MCP/REST/A2A/PKCE) vs Agent 365 Mail/Calendar MCP

*Skills de référence : [`workiq-integration`](../plugins/foundry-m365-agents/skills/workiq-integration/SKILL.md) et [`m365-copilot-billing`](../plugins/foundry-m365-agents/skills/m365-copilot-billing/SKILL.md).*

```text
Quel est le besoin Microsoft 365 de l'agent ?
  │
  ├── 1. Lecture M365 (SharePoint, OneDrive, Teams, Outlook, agendas, /me)
  │     • Scope unique : `WorkIQAgent.Ask` (délégué + consentement admin) [PROUVÉ]
  │     • Politique tenant Work IQ : `Allow write actions = Disabled` [PROUVÉ]
  │     │
  │     ├── Agent hébergé dans Foundry PUBLIC (Teams + CLI)
  │     │     ──► Work IQ MCP via Toolbox OAuth2 en 1er (`allowed_tools: ["fetch", "ask"]`)
  │     │         + passthrough `UserEntraToken` en 2e (hors Teams) [PROUVÉ]
  │     │
  │     ├── Agent hébergé dans Foundry ISOLÉ (VNet) ou contrôle strict des secrets
  │     │     ──► Work IQ MCP en mode direct PKCE (`WORKIQ_MODE=direct`, `/workiq/login` sur ACA)
  │     │         via pare-feu hub HTTPS 443 vers `workiq.svc.cloud.microsoft` [PROUVÉ]
  │     │
  │     ├── Backend Q&A pur garanti sans écriture (jeton utilisateur déjà acquis)
  │     │     ──► Work IQ REST (`/rest/beta/copilot/conversations`) [PROUVÉ] [DOCUMENTÉ]
  │     │
  │     └── Délégation multi-agent vers un agent Work IQ spécifique
  │           ──► Work IQ A2A v1.0 (`A2A-Version: 1.0`), en annulant systématiquement
  │               tout `TASK_STATE_INPUT_REQUIRED` (`confirmation_required`) [PROUVÉ]
  │
  └── 2. Écritures Outlook (vraies invitations agenda ou e-mails au nom de l'utilisateur)
        • NE PAS activer `Allow write actions` sur Work IQ (portée tout le tenant) [PROUVÉ]
        ├── Envoi réel requis (avec carte d'approbation humaine `always_require`)
        │     ──► Serveurs MCP Agent 365 (`mcp_CalendarTools` / `mcp_MailTools`)
        │         scopes `McpServers.Calendar.All` / `McpServers.Mail.All`,
        │         repli brouillon (`CreateDraftMessage`) ou lien Outlook pré-rempli [PROUVÉ]
        │         (à isoler derrière un adaptateur — statut preview / backward compatibility
        │          à re-vérifier selon GA des politiques Work IQ par agent [DOCUMENTÉ])
        └── Simple assistance sans envoi automatisé
              ──► Liens de composition Outlook pré-remplis / brouillons uniquement [PROUVÉ]
```

---

## 4. Accès au système métier : Passerelle MCP sur ACA vs appel direct / toolbox

*Skill de référence : [`mcp-business-gateway`](../plugins/foundry-m365-agents/skills/mcp-business-gateway/SKILL.md).*

```text
L'agent accède-t-il à un système métier interne (ITSM, SIRH, ERP) avec au moins UN de ces besoins ?
  • Contrôle de rôle et suppression de champs confidentiels (`sanitize`) côté serveur
  • Double consommateur (agent hébergé Teams + agent déclaratif M365 Copilot / MCP App)
  • Propagation fiable de l'utilisateur Teams (non transmise par une toolbox Foundry)
  • Migration progressive d'un bouchon (`MockAdapter`) vers l'API réelle sans modifier l'agent
  │
  ├── OUI ──► Passerelle MCP dédiée sur Azure Container Apps (`snet-aca`, FastMCP stateless)
  │           • Double preuve : Bearer Entra (identité d'agent) + en-tête utilisateur signé HMAC
  │           • Client JSON-RPC httpx minimal côté agent (pas `MCPStreamableHTTPTool` brut)
  │           • En ACA interne : `ingress.external: true` et `maxReplicas: 1` (cache nonces RAM)
  │           [PROUVÉ]
  │
  └── NON (API publique / SaaS sans logique de rôle par utilisateur Teams, agent prompt simple)
        ──► Toolbox Foundry MCP / OpenAPI (avec `allowed_tools` + promotion `default_version`)
            Note : en VNet, un outil externe en toolbox exige un capability host projet [DOCUMENTÉ]
```

---

## 5. Orchestration : Harness Agent Framework vs mode `legacy` déterministe

*Skill de référence : [`agent-framework-harness-orchestration`](../plugins/foundry-m365-agents/skills/agent-framework-harness-orchestration/SKILL.md).*

```text
Faut-il comprendre des demandes en langage naturel multi-rôles et synthétiser des réponses ?
  │
  ├── OUI (nominal)
  │     └── Harness `create_harness_agent` (`agent-framework-core`) par rôle
  │         • Options risquées coupées (`file_memory`, `web_search`, `todo`, `mode`, auto-approval)
  │         • Règles métier dans `SkillsProvider` (sans `script_runner`)
  │         • Écritures en `approval_mode="always_require"` exécutées HORS MODÈLE au clic
  │         • 1 tour = 1 session neuve + rejeu historique court (8 échanges / 12 h)
  │         • Routines périodiques et synthèses quotidiennes conservées en code déterministe
  │         [PROUVÉ] [DOCUMENTÉ]
  │
  └── NON / Plan B (incident modèle, quota épuisé, démo de secours, action strictement guidée)
        └── Bascule `ORCHESTRATION_MODE=legacy` (parcours déterministe guidé par cartes/boutons)
            sans modifier l'hôte Activity ni la passerelle métier [PROUVÉ]
```

---

## 6. Synthèse des combinaisons recommandées

| Profil de déploiement | Protocole | Réseau | Work IQ / Outlook | Système métier | Orchestration |
| --- | --- | --- | --- | --- | --- |
| **A. POC rapide (heures ouvrées)** | Activity 2.0 + `/invocations` | Public (+ NSP si Policy) | Toolbox OAuth2 (`WorkIQAgent.Ask`) + Agent 365 MCP | Passerelle ACA (`MockAdapter`) | `create_harness_agent` + plan B `legacy` |
| **B. Pilote / Entreprise isolé** | Activity 2.0 + `/invocations` | VNet + PE + DNS privé + Hub FW + `enable_m365_public_endpoint` | Mode direct PKCE (`WORKIQ_MODE=direct`) + Agent 365 MCP | Passerelle ACA interne (`TargetApiAdapter`) | `create_harness_agent` + `always_require` hors modèle |
| **C. Secours / Dégradé** | Activity 2.0 + `/invocations` | Inchangé | Liens Outlook / repli gracieux | Passerelle ACA inchangée | `ORCHESTRATION_MODE=legacy` (zéro LLM) |
