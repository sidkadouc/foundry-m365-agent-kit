# Foundry M365 Agent Kit (`foundry-m365-agents`)

Kit réutilisable pour **GitHub Copilot CLI** et **GitHub Copilot App** (plugin Agent Plugins 1.0 : **7 skills**, **4 agents spécialistes**, **4 guides d'architecture**, **10 templates** et **outils de validation/anonymisation**) permettant à une équipe projet de concevoir, développer et tester **en local**, déployer, sécuriser et exploiter un **agent hébergé Microsoft Foundry** exposé dans **Microsoft Teams** et **Microsoft 365 Copilot**.

> **Complémentaire de `microsoft-foundry`** : ce kit ne duplique pas le socle générique Foundry (création de projet standard, déploiement de modèles, quotas, RBAC générique, traces standards), pour lequel il renvoie à la skill `microsoft-foundry`. Il capitalise exclusivement les décisions, modes opératoires et pièges terrain propres à **Activity natif + Teams/Copilot**, **Work IQ**, **Agent 365 Calendar/Mail MCP**, **Toolboxes & VNet entreprise**, **Harness Agent Framework**, **Passerelle MCP sur ACA**, **Copilot Credits** et **Évaluation/Démo**.

---

## Ce que couvre le kit

- **Développement et tests en local (sans Azure)** : pyramide de tests locaux (`pytest` mode `scripted`, `POST /activity/messages` en `deliveryMode: "expectReplies"` sur `localhost:8088`, `POST /invocations`, Microsoft 365 Agents Playground et `azd ai agent run`) `[PROUVÉ]` `[DOCUMENTÉ]`.
- **Hébergement Foundry double protocole** : `ActivityAgentServerHost` (`activity` 2.0.0) + `POST /invocations` (`invocations` 1.0.0), publication `Shared`/`Tenant`, spécificités `msteams:COPILOT`, streaming dédupliqué, proactif 1:1, purge de sessions Teams après `azd deploy`, contournement `GODEBUG=http2client=0` `[PROUVÉ]`.
- **Microsoft Work IQ & Agent 365 MCP** : choix MCP / REST / A2A / **mode direct PKCE (`workiq-direct`)**, scope minimal `WorkIQAgent.Ask`, politique tenant `Allow write actions = Disabled`, séparation des écritures Outlook via `mcp_CalendarTools` / `mcp_MailTools`, carte « Autoriser » dans Teams `[PROUVÉ]` `[DOCUMENTÉ]`.
- **Réseau entreprise (VNet / Privé) & Toolboxes** : injection VNet irréversible (`networkInjections`), plan d'adressage `10.x.x.x` (hors `192.168.0.0/24`), DNS privé (`create`/`existing`/`policy`), pare-feu hub sans inspection TLS, NSP (`SecuredByPerimeter`/`Enforced`), build sur ACR privé (ACR Task avec identité managée), `enable_m365_public_endpoint` vs APIM `[PROUVÉ]` `[DOCUMENTÉ]`.
- **Orchestration multi-rôles sécurisée** : `create_harness_agent` (`agent-framework-core`), `SkillsProvider` sans scripts, filtrage 4 couches, approbations `always_require` exécutées **hors modèle**, historique court, repli déterministe `ORCHESTRATION_MODE=legacy` `[PROUVÉ]`.
- **Passerelle MCP métier sur Azure Container Apps** : FastMCP `stateless_http`, double preuve d'identité (Bearer Entra d'identité d'agent + en-tête utilisateur signé HMAC anti-rejeu), filtrage `sanitize`, Blob + ETag/NSP, `Idempotency-Key`, migration bouchon → API réelle `[PROUVÉ]`.
- **FinOps Copilot Credits & Qualité** : `spending policies` par groupe Entra (règle de préséance, latence ~4 jours), modèle à deux factures (M365 + Azure), évaluation déployée en langage libre (`agentic_eval`), sondes `/invocations`, reset démo déterministe et garde d'anonymisation pré-commit `[PROUVÉ]` `[DOCUMENTÉ]`.

---

## Contenu complet du dépôt

### 1. Skills du plugin (`plugins/foundry-m365-agents/skills/`)

| Skill | Périmètre | Lien |
| --- | --- | --- |
| `foundry-hosted-agent-m365` | Protocole Activity natif + `/invocations`, dev local, publication Teams/Copilot, sessions, streaming, proactif 1:1 | [`SKILL.md`](plugins/foundry-m365-agents/skills/foundry-hosted-agent-m365/SKILL.md) |
| `workiq-integration` | Work IQ (MCP/REST/A2A/direct PKCE), permissions `WorkIQAgent.Ask`, politique tenant, Agent 365 Calendar/Mail MCP, OAuth Teams | [`SKILL.md`](plugins/foundry-m365-agents/skills/workiq-integration/SKILL.md) |
| `foundry-toolbox-vnet` | Toolboxes Foundry (`default_version`, `allowed_tools`), VNet entreprise, PE, DNS privé, pare-feu hub, NSP, ACR privé, `enable_m365_public_endpoint` | [`SKILL.md`](plugins/foundry-m365-agents/skills/foundry-toolbox-vnet/SKILL.md) |
| `agent-framework-harness-orchestration` | `create_harness_agent`, `SkillsProvider`, filtrage 4 couches, cartes `always_require` hors modèle, historique court, plan B `legacy` | [`SKILL.md`](plugins/foundry-m365-agents/skills/agent-framework-harness-orchestration/SKILL.md) |
| `mcp-business-gateway` | Passerelle MCP métier sur ACA (FastMCP stateless, Entra + HMAC, Blob ETag/NSP, `Idempotency-Key`, migration API réelle) | [`SKILL.md`](plugins/foundry-m365-agents/skills/mcp-business-gateway/SKILL.md) |
| `m365-copilot-billing` | Facturation Copilot Credits, `spending policies` par groupe Entra, latence ~4 j, chiffrage combiné M365 + Azure | [`SKILL.md`](plugins/foundry-m365-agents/skills/m365-copilot-billing/SKILL.md) |
| `agent-eval-and-demo` | Évaluation déployée (`agentic_eval`), sondes `/invocations`, reset démo, storytelling multi-profils et anonymisation | [`SKILL.md`](plugins/foundry-m365-agents/skills/agent-eval-and-demo/SKILL.md) |

### 2. Agents spécialistes (`plugins/foundry-m365-agents/com.github.copilot/agents/`)

| Agent | Rôle | Lien |
| --- | --- | --- |
| `foundry-m365-architect` | Arbitrages d'architecture, ADR, qualification client et estimation à deux factures (M365 + Azure) | [`foundry-m365-architect.agent.md`](plugins/foundry-m365-agents/com.github.copilot/agents/foundry-m365-architect.agent.md) |
| `workiq-specialist` | Protocoles Work IQ (MCP/REST/A2A/PKCE), Agent 365 Calendar/Mail MCP, OAuth Teams et Copilot Credits | [`workiq-specialist.agent.md`](plugins/foundry-m365-agents/com.github.copilot/agents/workiq-specialist.agent.md) |
| `foundry-enterprise-network-reviewer` | Audit VNet/Zero Trust, DNS privé, pare-feu hub, NSP, ACR privé, ingress M365 et sécurité passerelle ACA | [`foundry-enterprise-network-reviewer.agent.md`](plugins/foundry-m365-agents/com.github.copilot/agents/foundry-enterprise-network-reviewer.agent.md) |
| `agent-delivery-engineer` | Implémentation, tests locaux, déploiement, purge sessions Teams, sondes `/invocations`, `agentic_eval` et reset démo | [`agent-delivery-engineer.agent.md`](plugins/foundry-m365-agents/com.github.copilot/agents/agent-delivery-engineer.agent.md) |

### 3. Documentation transverse (`docs/`)

- [`docs/knowledge-map.md`](docs/knowledge-map.md) — Carte des connaissances, rôle de chaque composant et frontière avec `microsoft-foundry`.
- [`docs/decision-trees.md`](docs/decision-trees.md) — 5 arbres de décision opérationnels (protocole, réseau, Work IQ/Agent 365, passerelle MCP, orchestration).
- [`docs/client-qualification.md`](docs/client-qualification.md) — Checklist complète de qualification client avant POC et avant pilote (7 axes).
- [`docs/glossary.md`](docs/glossary.md) — Glossaire concis des concepts clés et acronymes.

### 4. Templates réutilisables (`templates/`)

- [`templates/README.md`](templates/README.md) — Guide d'adaptation des gabarits.
- Infrastructure minimale : [`templates/infra-minimal/azure.yaml`](templates/infra-minimal/azure.yaml), [`templates/infra-minimal/main.bicep`](templates/infra-minimal/main.bicep), [`templates/infra-minimal/public.bicepparam`](templates/infra-minimal/public.bicepparam), [`templates/infra-minimal/enterprise.bicepparam`](templates/infra-minimal/enterprise.bicepparam).
- Scripts d'exploitation : [`templates/scripts/setup_workiq.py`](templates/scripts/setup_workiq.py), [`templates/scripts/refresh-teams-sessions.ps1`](templates/scripts/refresh-teams-sessions.ps1), [`templates/scripts/reset-demo.ps1`](templates/scripts/reset-demo.ps1).
- Squelettes agent & qualité : [`templates/agent/diagnostic_invocations.py`](templates/agent/diagnostic_invocations.py), [`templates/eval/agentic_eval.py`](templates/eval/agentic_eval.py).

### 5. Manifestes, serveur MCP et outils de contrôle

- Manifestes plugin : [`.github/plugin/marketplace.json`](.github/plugin/marketplace.json), [`plugins/foundry-m365-agents/plugin.json`](plugins/foundry-m365-agents/plugin.json), [`plugins/foundry-m365-agents/mcp.json`](plugins/foundry-m365-agents/mcp.json) (serveur MCP `microsoft-learn`).
- Contrôles automatisés : [`tools/anonymization_guard.py`](tools/anonymization_guard.py), [`tools/guid_allowlist.txt`](tools/guid_allowlist.txt), [`tools/validate_kit.py`](tools/validate_kit.py), [`.githooks/pre-commit`](.githooks/pre-commit).

---

## Installation

### Option A — Depuis GitHub (marketplace plugin GitHub Copilot CLI)

Dans une session **GitHub Copilot CLI** :

```text
/plugin marketplace add <owner>/<repo>
/plugin install foundry-m365-agents@foundry-m365-agent-kit
```

### Option B — Installation en local dans GitHub Copilot CLI (sans publication distante)

Idéal pour contribuer au kit, travailler hors ligne ou tester en environnement fermé :

```powershell
# 1. Cloner le dépôt en local
git clone <url-du-depot> foundry-m365-agent-kit
cd foundry-m365-agent-kit
```

Puis, en ligne de commande **GitHub Copilot CLI** (ou en session interactive via `/plugin ...`), enregistrer votre clone local comme marketplace (via `.github/plugin/marketplace.json`) ou monter le plugin à la volée pour tester `[PROUVÉ]` :

```powershell
# Méthode 1 (recommandée) : ajouter le répertoire cloné comme marketplace local puis installer
copilot plugin marketplace add <chemin-local-du-clone>
copilot plugin install foundry-m365-agents@foundry-m365-agent-kit
copilot plugin enable foundry-m365-agents@foundry-m365-agent-kit

# Vérifier l'installation (le statut doit être enabled)
copilot plugin list

# Méthode 2 (test ponctuel sans installation persistante) : montage direct avec --plugin-dir
copilot --plugin-dir <chemin-local-du-clone>\plugins\foundry-m365-agents --agent foundry-m365-agents:foundry-m365-architect
```

*Alternative projet autonome* : copier les dossiers souhaités de `plugins/foundry-m365-agents/skills/` et `plugins/foundry-m365-agents/com.github.copilot/agents/` dans le répertoire `.github/` de votre projet cible (les liens relatifs internes à chaque skill restent valides).

### Option C — Utilisation dans GitHub Copilot App

La **GitHub Copilot App** partage la configuration de plugins **GitHub Copilot CLI** (format **Agent Plugins 1.0**, avec `com.github.copilot/agents/*.agent.md`, `skills/` et `mcp.json`). Une fois le plugin installé via l'Option A ou l'Option B, aucune copie de fichiers dans `.github/` n'est nécessaire `[PROUVÉ]` :

1. **Activer le plugin** : vérifier dans **Customize > Installed** (ou via `copilot plugin list`) que `foundry-m365-agents@foundry-m365-agent-kit` est bien activé (`enabled`). Si le plugin apparaît `disabled`, l'activer depuis l'interface ou via `copilot plugin enable foundry-m365-agents@foundry-m365-agent-kit` `[PROUVÉ]`.
2. **Sélectionner un agent spécialiste** : ouvrir une nouvelle session de projet dans l'application et choisir l'agent souhaité dans le sélecteur d'agents. Les identifiants exposés par un plugin sont préfixés par le nom du plugin `[PROUVÉ]` :
   - `foundry-m365-agents:foundry-m365-architect`
   - `foundry-m365-agents:workiq-specialist`
   - `foundry-m365-agents:foundry-enterprise-network-reviewer`
   - `foundry-m365-agents:agent-delivery-engineer`
3. **Skills et MCP automatiques** : dès l'activation du plugin, les **7 skills** du kit et le serveur MCP **`microsoft-learn`** (`plugins/foundry-m365-agents/mcp.json`) sont chargés dans les sessions de l'application `[PROUVÉ]`.
4. **Dépannage rapide** : si un agent renvoie `No such agent`, vérifier que le plugin n'est pas `(disabled)` dans **Customize > Installed** / `copilot plugin list`, et utiliser le nom qualifié `foundry-m365-agents:<nom-agent>` lors des invocations `--agent` `[PROUVÉ]`.

### Activer le hook Git pré-commit et valider le kit en local

```powershell
# Activer le hook .githooks/pre-commit (anonymisation + validation structurelle)
git config core.hooksPath .githooks

# Vérifier manuellement l'anonymisation et l'intégrité du kit
python tools/anonymization_guard.py --all
python tools/validate_kit.py
```

Pour ajouter des termes propres à votre organisation/client sans les commiter, créer un fichier local non suivi `tools/anonymization_extra.txt` (un motif par ligne) `[PROUVÉ]`.

---

## Développer et tester un agent en local (avant tout déploiement Azure)

Avant de lancer un `azd deploy`, suivre la pyramide locale détaillée dans [`local-dev-and-testing.md`](plugins/foundry-m365-agents/skills/foundry-hosted-agent-m365/references/local-dev-and-testing.md) `[PROUVÉ]` `[DOCUMENTÉ]` :

1. **Tests unitaires et contrat** : `pytest` (mode modèle `scripted`, stockage mémoire + test explicite de conflit HTTP `409` `FoundryStorageConflictError`).
2. **Serveur Activity local sur `localhost:8088`** : envoyer un tour synchrone avec `"deliveryMode": "expectReplies"` sur `POST http://localhost:8088/activity/messages` et tester `POST http://localhost:8088/invocations`.
3. **Émulation de canal** : lancer `azd ai agent run` (ouvre **Microsoft 365 Agents Playground**, prérequis Node.js) et pointer vers `http://localhost:8088/activity/messages` pour vérifier les Adaptive Cards et le streaming.

---

## Exemples d'invocation concrets

### Invoquer les agents spécialistes

> En CLI (`--agent`) ou dans la **GitHub Copilot App**, utiliser l'identifiant qualifié `foundry-m365-agents:<nom-agent>` (par ex. `foundry-m365-agents:foundry-m365-architect`).

```text
@foundry-m365-architect
Nous lançons un pilote d'assistant métier dans Teams et M365 Copilot pour 80 utilisateurs
avec un Foundry en VNet isolé, lecture SharePoint/Outlook via Work IQ et création de tickets
dans notre ITSM interne. Produis l'ADR d'architecture, la checklist Go/No-Go et l'estimation
des deux factures (Copilot Credits + Azure).
```

```text
@workiq-specialist
Notre agent Foundry isolé en VNet doit interroger SharePoint/agendas via Work IQ et envoyer
des invitations Outlook après validation utilisateur, sans ouvrir "Allow write actions" sur
tout le tenant. Quel transport et quelles permissions Entra configurer, et comment isoler
le budget Copilot Credits du groupe pilote ?
```

```text
@foundry-enterprise-network-reviewer
Audite notre template Bicep VNet (publicNetworkAccess: Disabled, snet-agent, snet-aca,
ACR privé, pare-feu hub) avant le premier provisionnement et vérifie notre exposition
Teams via enable_m365_public_endpoint et notre passerelle MCP sur ACA interne.
```

```text
@agent-delivery-engineer
Aide-moi à câbler un agent double protocole Activity + /invocations avec create_harness_agent,
cartes always_require exécutées hors modèle, tests locaux expectReplies, déploiement azd,
purge des sessions Teams et campagne agentic_eval avant démo.
```

### Mobiliser directement une skill ciblée

- *« Utilise la skill `foundry-hosted-agent-m365` pour corriger un `400 invalid_payload` sur `azd deploy`, un `EOF` HTTP/2 et des réponses en double dans Teams. »*
- *« Utilise la skill `workiq-integration` pour diagnostiquer `Connection resolution failed … getuseraccesstoken` dans Teams et câbler la carte Autoriser. »*
- *« Utilise la skill `foundry-toolbox-vnet` pour diagnostiquer un `tools/list` qui sert encore l'ancienne liste d'outils et préparer un build sur ACR privé. »*
- *« Utilise la skill `agent-framework-harness-orchestration` pour ajouter un nouveau rôle avec `SkillsProvider`, `FunctionMiddleware` et carte `always_require`. »*
- *« Utilise la skill `mcp-business-gateway` pour implémenter `SignedUserMiddleware` HMAC anti-rejeu et la gestion d'idempotence `Idempotency-Key`. »*
- *« Utilise la skill `m365-copilot-billing` pour configurer une `selectedGroupsSpendingPolicy` sur `workIQ` sans qu'elle soit annulée par la politique globale. »*
- *« Utilise la skill `agent-eval-and-demo` pour écrire des sondes `/invocations` assainies et automatiser `reset-demo.ps1`. »*

---

## Niveaux de certitude et limites connues

Chaque affirmation non triviale du kit porte une étiquette explicite (date de référence : **décembre 2026**) :

- **`[PROUVÉ]`** : comportement observé et validé sur un déploiement réel ou en labo sur un vrai tenant (avec source courte).
- **`[DOCUMENTÉ]`** : documentation officielle Microsoft Learn (URL + `vérifié 2026-12`).
- **`[DÉDUIT]`** : conséquence architecturale raisonnée non encore mesurée directement (accompagnée de la méthode de vérification).

### Points ouverts et fonctionnalités en preview à re-vérifier

Avant de figer une architecture en production, vérifier sur le tenant cible et via le serveur MCP `microsoft-learn` intégré :

1. **Serveurs MCP Agent 365 (`mcp_CalendarTools` / `mcp_MailTools`) vs politiques Work IQ par agent** : annoncés en *backward compatibility* sur Learn alors qu'ils restent le seul moyen prouvé d'écrire dans Outlook sans ouvrir `Allow write actions` à tout le tenant ; isoler l'appel derrière un adaptateur `[PROUVÉ]` `[DOCUMENTÉ]`.
2. **Stabilisation de `WorkIQ.Read` / `WorkIQ.Act` et reprise A2A `confirmation_required`** : erreurs serveur observées sur `WorkIQ.Read`/`WorkIQ.Act` et format de reprise A2A non documenté (`-32602`) `[PROUVÉ]`.
3. **Exposition Teams bout en bout sur Foundry 100 % privé** (`enable_m365_public_endpoint: true`) et **consentement interactif PKCE** (`workiq-direct`) : à revalider en client Teams réel sur chaque tenant cible `[PROUVÉ]` `[DOCUMENTÉ]`.
4. **Copilot Credits** : comportement exact du blocage HTTP 403 au franchissement d'un plafond (latence de reporting ~4 jours observée en labo) et coût variable réel de `ask`/`retrieve` sur le volume documentaire du client `[PROUVÉ]` `[DOCUMENTÉ]`.
5. **Évolutions SDK et cold start** : signatures `create_harness_agent` (`agent-framework-core` `1.26` → `1.27.0`), snapshots mémoire Foundry (`enable_memory_snapshot: true`, preview) et timeout de confort Microsoft 365 Copilot (~15 s) `[PROUVÉ]` `[DOCUMENTÉ]`.

---

## Licence

MIT — voir [`plugins/foundry-m365-agents/plugin.json`](plugins/foundry-m365-agents/plugin.json).


