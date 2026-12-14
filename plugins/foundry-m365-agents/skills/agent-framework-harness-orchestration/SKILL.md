---
name: agent-framework-harness-orchestration
description: Orchestrer un agent multi-rôles avec Microsoft Agent Framework (agent-framework-core), create_harness_agent, Agent Skills (SkillsProvider), filtrage d'outils par rôle, approbations d'écriture approval_mode=always_require avec cartes Adaptive Cards, exécution déterministe hors modèle, historique court, notifications dans le fil, repli ORCHESTRATION_MODE=legacy et prévention des anti-patterns terrain.
---

# Orchestration agentique avec Microsoft Agent Framework (`create_harness_agent`)

Ce guide décrit l'architecture d'orchestration d'un agent métier multi-rôles (ex. coordinateur, opérateur support, utilisateur final) hébergé sur Microsoft Foundry et exposé dans Microsoft Teams / Microsoft 365 Copilot, en s'appuyant sur `agent-framework-core` (`create_harness_agent` et `SkillsProvider`) `[PROUVÉ: ADR-007, harness.py]`.

## Quand utiliser cette architecture

- **Adapter un assistant guidé par boutons vers le langage naturel** sans sacrifier la sécurité des écritures ni l'isolation par rôle `[PROUVÉ: ADR-007]`.
- **Encadrer strictement un modèle** : lecture libre dans le périmètre du rôle, zéro écriture sans clic humain explicite sur une carte de confirmation `[PROUVÉ: approvals.py, harness.py]`.
- **Limiter la dérive de prompt et la latence** en sortant les règles métier du prompt système pour les ranger dans des Agent Skills chargés à la demande `[PROUVÉ: prompts.py, skills/*/SKILL.md]` `[DOCUMENTÉ: https://learn.microsoft.com/en-us/agent-framework/agents/skills, vérifié 2026-12]`.
- **Garder une issue de secours immédiate** via un basculeur `ORCHESTRATION_MODE=legacy` en cas d'incident modèle ou de démo dégradée `[PROUVÉ: server.py]`.

## Flux d'un tour conversationnel et d'une écriture approuvée

```text
Message Teams / Copilot
   │
   ▼
Identité vérifiée (OID, TID, rôle depuis l'activité hôte — jamais du modèle)
   │
   ├─ Salutation simple / carte legacy ──► Parcours déterministe (sans LLM)
   │
   ▼
create_session() vierge + rejeu agentic-history:{oid} (8 échanges, TTL 12 h)
   │  + heartbeat "typing" toutes les 4 s + timeout 75 s
   ▼
create_harness_agent[role] (max_iterations=10, SkillsProvider sans scripts)
   │
   ├─ Outil lecture (never_require) ──► RoleGuard ──► Passerelle JSON-RPC signée
   │
   └─ Outil écriture (always_require) ──► user_input_requests (arrêt avant écriture)
                                              │
                                              ▼
                                  Approvals._issue() : contrôles métier,
                                  jeton 128 bits (TTL 15 min) + Adaptive Card
                                              │
                                    [Clic humain "Confirmer"]
                                              │
                                              ▼
                                  Approvals.execute() HORS MODÈLE :
                                  delete(jeton) -> revalidation version/règles
                                  -> écriture idempotente (uuid5)
                                  -> cache ":done" expurgé des secrets
```

## Règles d'or non négociables

1. **Un harnais dédié par rôle, options risquées coupées** — Instancier un `create_harness_agent` par rôle avec `disable_file_memory=True`, `disable_web_search=True`, `disable_todo=True`, `disable_mode=True`, `disable_tool_auto_approval=True`, `harness_instructions=""` et `default_options={"store": False}` `[PROUVÉ: harness.py]`.
2. **Consignes système courtes, métier dans les Agent Skills** — Limiter `agent_instructions` aux garde-fous transverses et à la mission du rôle ; porter les procédures, règles d'échéances et formulations dans `SkillsProvider.from_paths(...)` sans `script_runner` `[PROUVÉ: prompts.py, harness.py]` `[DOCUMENTÉ: https://learn.microsoft.com/en-us/agent-framework/agents/skills, vérifié 2026-12]`.
3. **Défense en profondeur sur les rôles et l'identité** — L'identité provient uniquement de l'activité Teams/Foundry vérifiée (`hosted_activity`), jamais d'un argument du modèle. Vérifier le rôle à 4 niveaux : inscription des outils, `FunctionMiddleware` (`RoleGuard`), préparation de la carte et exécution du clic `[PROUVÉ: server.py, harness.py, tools.py, approvals.py]`.
4. **Écritures en `approval_mode="always_require"` exécutées hors modèle** — Ne pas renvoyer la réponse d'approbation au modèle : convertir `response.user_input_requests` en carte Adaptive Card munie d'un jeton à usage unique (TTL + clé d'idempotence `uuid5`), supprimer le jeton avant d'appeler l'API aval et revalider l'état au clic `[PROUVÉ: ADR-007, approvals.py]`.
5. **Secrets éphémères jamais persistés** — Générer tout code temporaire uniquement au clic de confirmation, l'afficher une seule fois, l'effacer des variables locales et le purger avant mise en cache `:done` ; zéro trace en historique, commentaire, carte ou journal `[PROUVÉ: approvals.py, catalog.py, test_agentic_desks.py]`.
6. **Un tour = une session neuve + historique court persisté** — Créer une session vierge à chaque tour (`agent.create_session()`), rejouer une fenêtre bornée (8 échanges / 12 h) depuis le `ConversationStore` de l'hôte (avec retry HTTP 409) et injecter chaque notification proactive via `note()` pour éviter l'amnésie `[PROUVÉ: harness.py, storage.py, technician.py]`.
7. **Frontière claire entre déterministe et agentique** — Les synthèses quotidiennes, balayages de risques, contrôles de concurrence et transports signés restent déterministes (sans appel LLM) ; le modèle se concentre sur la compréhension et la synthèse en langage naturel `[PROUVÉ: ADR-007, digest.py, hr_desk.py]`.
8. **Zéro carte non demandée et zéro phrase suggérée** — Ne préparer une carte de confirmation que pour une action explicitement demandée ; ne jamais conclure les réponses ou notifications par des commandes à recopier `[PROUVÉ: prompts.py, digest.py]`.

## Arbre de décision rapide

| Situation | Approche recommandée | Référence |
| --- | --- | --- |
| Configurer `create_harness_agent` et organiser les règles métier | Harnais par rôle + `SkillsProvider` sans scripts exécutables | [harness-and-agent-skills.md](references/harness-and-agent-skills.md) |
| Exposer des outils de lecture/écriture sensibles et des secrets éphémères | Filtrage 4 couches + `FunctionMiddleware` + cartes `always_require` hors modèle | [role-filtering-and-approvals.md](references/role-filtering-and-approvals.md) |
| Gérer la mémoire entre tours, les alertes proactives et le plan B | Session neuve/tour + historique court persisté + `ORCHESTRATION_MODE=legacy` | [history-notifications-and-legacy-fallback.md](references/history-notifications-and-legacy-fallback.md) |
| Choisir entre `MCPStreamableHTTPTool` natif et passerelle dédiée, réduire la latence | Transport JSON-RPC signé + routines sans LLM + heartbeat `typing` | [deterministic-boundaries-and-transport.md](references/deterministic-boundaries-and-transport.md) |
| Éviter doublons de cartes, conflits 409, amnésie ou cartes non demandées | Appliquer les garde-fous issus des incidents réels de terrain | [real-world-antipatterns.md](references/real-world-antipatterns.md) |

## Pièges critiques à anticiper dès la conception

- **Conflit `FoundryStorageConflictError` (HTTP 409)** lors des événements simultanés d'installation Teams (`installationUpdate` + `membersAdded`) : sérialiser les tours par `asyncio.Lock` et réessayer `4` fois avec temporisation croissante `[PROUVÉ: storage.py]`.
- **Sessions Foundry épinglées sur l'ancienne révision** après un `azd deploy` : supprimer les sessions obsolètes (`DELETE .../endpoint/sessions/{id}?api-version=v1`) et préchauffer chaque profil par `bonjour` `[PROUVÉ: tools/refresh-teams-sessions.ps1]`.
- **Seuil de confort Copilot (~15 s)** : un prompt court + Agent Skills ciblés + heartbeat `typing` toutes les 4 s évitent l'avertissement de traitement prolongé `[PROUVÉ: harness.py, prompts.py]`.
- **Double alerte entre signalement manuel et routine périodique** : enregistrer la clé de déduplication dès le signalement manuel et exclure les étapes déjà signalées dans le balayage des risques `[PROUVÉ: hr_desk.py]`.

## Carte des références

- [references/harness-and-agent-skills.md](references/harness-and-agent-skills.md) — Paramétrage complet de `create_harness_agent` (options activées/désactivées et justifications), `SkillsProvider`, divulgation progressive et consignes courtes.
- [references/role-filtering-and-approvals.md](references/role-filtering-and-approvals.md) — Filtrage multi-couches par rôle, identité issue de l'activité Teams, cycle de vie des cartes `always_require`, jeton unique/TTL/idempotence, revalidation au clic et gestion des secrets éphémères.
- [references/history-notifications-and-legacy-fallback.md](references/history-notifications-and-legacy-fallback.md) — Exécution sans état par tour, rejeu d'historique court sur `FoundryStorage`, injection des notifications proactives (`note`) et bascule `ORCHESTRATION_MODE=legacy`.
- [references/deterministic-boundaries-and-transport.md](references/deterministic-boundaries-and-transport.md) — Pourquoi ne pas exposer un `MCPStreamableHTTPTool` brut sur une passerelle signée, routines proactives sans LLM, gestion des délais, `max_iterations` et heartbeat Teams.
- [references/real-world-antipatterns.md](references/real-world-antipatterns.md) — Catalogue des anti-patterns rencontrés sur le terrain (conflits 409, triples messages d'accueil, cartes non demandées, phrases suggérées, amnésie, sessions épinglées) avec symptôme et correctif.

## Checklist de démarrage rapide

- [ ] Vérifier la version d'`agent-framework-core` installée (`1.27.0` stable sur PyPI `[DOCUMENTÉ: https://pypi.org/project/agent-framework-core/, vérifié 2026-12]`, aucun drapeau `--pre` requis).
- [ ] Créer un dictionnaire explicite `READ_TOOLS[role]`, `WRITE_TOOLS[role]` et `SKILLS[role]` sans outil générique partagé à privilèges excessifs `[PROUVÉ: tools.py, harness.py]`.
- [ ] Désactiver `file_memory`, `web_search`, `todo`, `mode` et `tool_auto_approval` dans `create_harness_agent` `[PROUVÉ: harness.py]`.
- [ ] Attacher un `FunctionMiddleware` de contrôle de rôle et journaliser chaque refus `[PROUVÉ: harness.py]`.
- [ ] Brancher l'exécution des cartes sur un gestionnaire déterministe (suppression du jeton avant écriture, clé d'idempotence `uuid5`, relecture `:done` expurgée) `[PROUVÉ: approvals.py]`.
- [ ] Persister l'historique court dans le `ConversationStore` de l'hôte (avec retries sur HTTP 409) et injecter chaque notification proactive dans le fil `[PROUVÉ: storage.py, harness.py, technician.py]`.
- [ ] Conserver une variable d'environnement `ORCHESTRATION_MODE=legacy` testée pour revenir au parcours déterministe en un redéploiement `[PROUVÉ: server.py]`.

## Ce qui reste à qualifier

- **Évolution des options `create_harness_agent` entre `1.26` et `1.27.0`** : le POC de référence a été validé sur `agent-framework-core` `1.26` `[PROUVÉ: ADR-007]`, tandis que PyPI publie `1.27.0` `[DOCUMENTÉ: https://pypi.org/project/agent-framework-core/, vérifié 2026-12]`. Vérifier les signatures exactes lors d'une montée de version (ex. `disable_load_skill_approval` vs `auto_approval_rules=[SkillsProvider.read_only_tools_auto_approval_rule]`).
- **Compaction automatique vs rejeu d'historique court** : dans le schéma « 1 tour = 1 session neuve », la compaction interne du harnais n'intervient qu'à l'intérieur d'un tour à nombreux appels d'outils `[DÉDUIT: vérifiable par test de charge multi-appels avec journalisation des jetons]`.
- **Sessions multi-tours persistantes gérées côté serveur (`store: True`)** : non retenues ici afin de garder la maîtrise de la résidence et de la purge des données personnelles `[PROUVÉ: ADR-007, harness.py]` ; à qualifier selon la conformité de chaque client.

## Sources

- POC de référence (lecture seule) : `ADR-007-orchestration-agentique.md`, `src/agent/agentic/harness.py`, `approvals.py`, `tools.py`, `prompts.py`, `catalog.py`, `digest.py`, `storage.py`, `technician.py`, `hr_desk.py`, `hosting/server.py`, `tests/test_agentic_desks.py`.
- Microsoft Learn — Harness (`create_harness_agent`) : `https://learn.microsoft.com/en-us/agent-framework/concepts/harness` (`[DOCUMENTÉ, vérifié 2026-12]`).
- Microsoft Learn — Agent Skills (`SkillsProvider`) : `https://learn.microsoft.com/en-us/agent-framework/agents/skills` (`[DOCUMENTÉ, vérifié 2026-12]`).
- Microsoft Learn — Tool Approval (`approval_mode="always_require"`) : `https://learn.microsoft.com/en-us/agent-framework/agents/tools/tool-approval` (`[DOCUMENTÉ, vérifié 2026-12]`).
- PyPI — `agent-framework-core` : `https://pypi.org/project/agent-framework-core/` (`[DOCUMENTÉ, vérifié 2026-12]`).
