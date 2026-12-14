# Carte des connaissances — Kit `foundry-m365-agents`

Cette carte recense chaque **skill**, **agent spécialiste**, **template**, **document** et **outil** du kit `foundry-m365-agents`, et définit la frontière exacte avec la skill socle **`microsoft-foundry`**.

## 1. Complémentarité avec `microsoft-foundry` (ne pas dupliquer)

Le kit `foundry-m365-agents` **complète** la skill générique `microsoft-foundry` sans la réécrire :

| Domaine | Skill `microsoft-foundry` (socle générique) | Kit `foundry-m365-agents` (couche Teams / M365 / Entreprise) |
| --- | --- | --- |
| **Provisionnement & modèles** | Création de projet Foundry, choix/déploiement de modèles, quotas, régions, RBAC générique, `azd` guidance | Topologie **VNet entreprise irréversible**, DNS privé (`create`/`existing`/`policy`), pare-feu hub, NSP stockage, ACR privé (`foundry-toolbox-vnet`) |
| **Hébergement d'agent** | Scaffold générique, `azd deploy`, invocation standard, routines, troubleshooting logs | **Protocole Activity natif (`activity` 2.0.0) + `/invocations` (`1.0.0`)**, dev local (`expectReplies`, Playground), publication Teams/`msteams:COPILOT`, purge sessions, streaming, proactif 1:1 (`foundry-hosted-agent-m365`) |
| **Outils & Microsoft 365** | Connexions génériques, prompt agent standard | **Work IQ** (MCP/REST/A2A/mode direct PKCE), permissions `WorkIQAgent.Ask`, politique tenant lecture seule, **Agent 365 Calendar/Mail MCP**, carte « Autoriser » (`workiq-integration`) |
| **Orchestration applicative** | Harness managé Foundry, Prompt Optimizer | **`create_harness_agent` (`agent-framework-core`) multi-rôles**, `SkillsProvider` sans scripts, filtrage 4 couches, cartes `always_require` **hors modèle**, historique court, plan B `legacy` (`agent-framework-harness-orchestration`) |
| **Intégration système métier** | — | **Passerelle MCP sur Azure Container Apps (ACA)**, double preuve Entra + HMAC anti-rejeu, Blob ETag/NSP, `Idempotency-Key`, migration bouchon → API réelle (`mcp-business-gateway`) |
| **FinOps & gouvernance M365** | — | **Copilot Credits**, `spending policies` par groupe Entra, règle de préséance, latence ~4 jours, chiffrage combiné M365 + Azure (`m365-copilot-billing`) |
| **Qualité, démo & hygiène** | Évaluations continues, traces, jeux de données Foundry | **Évaluation déployée en langage libre (`agentic_eval`)**, sondes `/invocations` assainies, reset démo déterministe, garde d'anonymisation pré-commit (`agent-eval-and-demo`) |

## 2. Les 7 skills du plugin (`plugins/foundry-m365-agents/skills/`)

Chaque skill suit le principe de **divulgation progressive** : un `SKILL.md` synthétique (règles d'or, triage, procédure) renvoyant vers des `references/*.md` focalisés.

| Skill | Rôle principal | Références détaillées (`references/`) |
| --- | --- | --- |
| [`foundry-hosted-agent-m365`](../plugins/foundry-m365-agents/skills/foundry-hosted-agent-m365/SKILL.md) | Hôte double protocole Activity + `/invocations`, dev local, publication Teams/Copilot, sessions et proactif 1:1 | `activity-protocol-and-invocations.md`, `local-dev-and-testing.md`, `teams-and-copilot-publishing.md`, `deployment-sessions-and-pitfalls.md`, `proactive-and-shared-state.md` |
| [`workiq-integration`](../plugins/foundry-m365-agents/skills/workiq-integration/SKILL.md) | Work IQ (MCP/REST/A2A/direct PKCE), permissions déléguées, Agent 365 Calendar/Mail MCP, OAuth Teams | `protocols-mcp-rest-a2a-direct.md`, `permissions-and-tenant-policy.md`, `agent365-calendar-mail-mcp.md`, `oauth-consent-and-teams-flow.md`, `troubleshooting-errors.md` |
| [`foundry-toolbox-vnet`](../plugins/foundry-m365-agents/skills/foundry-toolbox-vnet/SKILL.md) | Toolboxes Foundry (versions, connexions) et isolation VNet entreprise (PE, DNS, pare-feu hub, NSP, ACR privé) | `toolboxes-versions-and-connections.md`, `vnet-limitations-and-workarounds.md`, `private-network-dns-and-hub.md`, `nsp-and-m365-ingress.md`, `enterprise-deployment-checklist.md` |
| [`agent-framework-harness-orchestration`](../plugins/foundry-m365-agents/skills/agent-framework-harness-orchestration/SKILL.md) | Harnais `create_harness_agent` multi-rôles, Agent Skills, approbations `always_require` hors modèle, repli `legacy` | `harness-and-agent-skills.md`, `role-filtering-and-approvals.md`, `history-notifications-and-legacy-fallback.md`, `deterministic-boundaries-and-transport.md`, `real-world-antipatterns.md` |
| [`mcp-business-gateway`](../plugins/foundry-m365-agents/skills/mcp-business-gateway/SKILL.md) | Passerelle MCP métier sur ACA (FastMCP stateless, Entra + HMAC, Blob + NSP/ETag, idempotence, migration API) | `architecture-and-transport.md`, `auth-agent-identity-and-signed-user.md`, `state-blob-nsp-and-idempotency.md`, `mock-to-real-api-migration.md` |
| [`m365-copilot-billing`](../plugins/foundry-m365-agents/skills/m365-copilot-billing/SKILL.md) | Facturation Copilot Credits, `spending policies` par groupe Entra, latence de conso et modèle de coût combiné | `copilot-credits-and-policies.md`, `consumption-latency-and-cost-model.md`, `client-qualification-checklist.md` |
| [`agent-eval-and-demo`](../plugins/foundry-m365-agents/skills/agent-eval-and-demo/SKILL.md) | Évaluation déployée `agentic_eval`, sondes `/invocations`, reset démo, storytelling multi-profils et anonymisation | `deployed-agent-evaluation.md`, `diagnostic-invocations.md`, `demo-reset-and-storytelling.md`, `anonymization-and-hygiene.md` |

## 3. Les 4 agents spécialistes (`plugins/foundry-m365-agents/com.github.copilot/agents/`)

| Agent | Quand l'invoquer | Skills mobilisées en priorité |
| --- | --- | --- |
| [`foundry-m365-architect`](../plugins/foundry-m365-agents/com.github.copilot/agents/foundry-m365-architect.agent.md) | Cadrage, rédaction d'ADR, choix d'architecture, qualification client, estimation des deux factures | Toutes les 7 skills du kit + `microsoft-foundry` |
| [`workiq-specialist`](../plugins/foundry-m365-agents/com.github.copilot/agents/workiq-specialist.agent.md) | Intégration Work IQ (MCP/REST/A2A/PKCE), Agent 365 Calendar/Mail MCP, consentement Teams, spending policies | `workiq-integration`, `m365-copilot-billing`, `foundry-toolbox-vnet`, `foundry-hosted-agent-m365`, `microsoft-foundry` |
| [`foundry-enterprise-network-reviewer`](../plugins/foundry-m365-agents/com.github.copilot/agents/foundry-enterprise-network-reviewer.agent.md) | Audit VNet/Zero Trust, DNS privé, pare-feu hub, NSP, ACR privé, `enable_m365_public_endpoint` vs APIM, sécurité passerelle ACA | `foundry-toolbox-vnet`, `mcp-business-gateway`, `foundry-hosted-agent-m365`, `workiq-integration`, `microsoft-foundry` |
| [`agent-delivery-engineer`](../plugins/foundry-m365-agents/com.github.copilot/agents/agent-delivery-engineer.agent.md) | Implémentation, tests locaux, déploiement `azd`, purge sessions Teams, sondes `/invocations`, `agentic_eval`, reset démo | `foundry-hosted-agent-m365`, `agent-framework-harness-orchestration`, `mcp-business-gateway`, `agent-eval-and-demo`, `microsoft-foundry` |

## 4. Documentation transverse (`docs/`)

| Document | Usage |
| --- | --- |
| [`docs/knowledge-map.md`](knowledge-map.md) | Vue d'ensemble du kit, cartographie des composants et frontière avec `microsoft-foundry` |
| [`docs/decision-trees.md`](decision-trees.md) | 5 arbres de décision opérationnels (protocole, réseau, Work IQ/Agent 365, passerelle MCP, orchestration) |
| [`docs/client-qualification.md`](client-qualification.md) | Checklist complète de qualification client avant POC et avant pilote (7 axes) |
| [`docs/glossary.md`](glossary.md) | Définitions concises des concepts, protocoles et sigles utilisés dans le kit |

## 5. Templates réutilisables (`templates/`)

| Fichier | Rôle |
| --- | --- |
| [`templates/README.md`](../templates/README.md) | Guide d'adaptation des gabarits dans un nouveau projet |
| [`templates/infra-minimal/azure.yaml`](../templates/infra-minimal/azure.yaml) | Déclaration double protocole (`activity` 2.0.0 + `invocations` 1.0.0) sans variables réservées |
| [`templates/infra-minimal/main.bicep`](../templates/infra-minimal/main.bicep) | Socle Bicep paramétrable (mode public avec NSP ou mode entreprise VNet) |
| [`templates/infra-minimal/public.bicepparam`](../templates/infra-minimal/public.bicepparam) | Paramètres Bicep pour un POC/pilote public |
| [`templates/infra-minimal/enterprise.bicepparam`](../templates/infra-minimal/enterprise.bicepparam) | Paramètres Bicep pour un déploiement entreprise isolé VNet |
| [`templates/scripts/setup_workiq.py`](../templates/scripts/setup_workiq.py) | Provisionnement des connexions OAuth2/`UserEntraToken` et promotion `default_version` des toolboxes |
| [`templates/scripts/refresh-teams-sessions.ps1`](../templates/scripts/refresh-teams-sessions.ps1) | Suppression des sessions Foundry épinglées sur d'anciennes révisions après `azd deploy` |
| [`templates/scripts/reset-demo.ps1`](../templates/scripts/reset-demo.ps1) | Réinitialisation déterministe pré-démo via `/invocations` (`pilot_reset`) avec preuve d'état vierge |
| [`templates/agent/diagnostic_invocations.py`](../templates/agent/diagnostic_invocations.py) | Squelette de route `POST /invocations` et sondes de diagnostic assainies hors portée LLM |
| [`templates/eval/agentic_eval.py`](../templates/eval/agentic_eval.py) | Gabarit d'évaluation en langage naturel libre (`writesWithoutApproval == 0`, zéro fuite de secret) |

## 6. Outils de qualité et serveur MCP embarqué

- **Serveur MCP officiel** ([`plugins/foundry-m365-agents/mcp.json`](../plugins/foundry-m365-agents/mcp.json)) : `microsoft-learn` (`https://learn.microsoft.com/api/mcp`) pour vérifier en temps réel les évolutions des fonctionnalités en preview.
- **Garde d'anonymisation** ([`tools/anonymization_guard.py`](../tools/anonymization_guard.py) + [`tools/guid_allowlist.txt`](../tools/guid_allowlist.txt)) : bloque les motifs sensibles encodés en Base64, les GUID non autorisés, les domaines `*.onmicrosoft.com` et les hôtes Azure non placeholders.
- **Validateur structurel** ([`tools/validate_kit.py`](../tools/validate_kit.py)) : vérifie les manifestes JSON, les front matters YAML, la taille des `SKILL.md`, les liens Markdown relatifs et les références croisées.
- **Hook pré-commit** ([`.githooks/pre-commit`](../.githooks/pre-commit)) : exécute automatiquement les deux outils avant chaque commit (`git config core.hooksPath .githooks`).

## 7. Parcours de lecture recommandés

- **Architecte / Avant-vente** : [`decision-trees.md`](decision-trees.md) → [`client-qualification.md`](client-qualification.md) → agent `foundry-m365-architect` → `m365-copilot-billing`.
- **Développeur agent (démarrage local)** : `foundry-hosted-agent-m365` (dont `local-dev-and-testing.md`) → `agent-framework-harness-orchestration` → `mcp-business-gateway` → `templates/`.
- **Ingénieur Sécurité / Réseau** : [`decision-trees.md`](decision-trees.md) (§ 2–4) → agent `foundry-enterprise-network-reviewer` → `foundry-toolbox-vnet` → `workiq-integration`.
- **Responsable Recette / Démo** : `agent-eval-and-demo` → `templates/eval/agentic_eval.py` → `templates/scripts/refresh-teams-sessions.ps1` et `reset-demo.ps1`.
