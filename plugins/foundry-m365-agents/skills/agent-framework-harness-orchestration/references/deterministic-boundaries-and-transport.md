# Frontière déterministe / agentique, transport outils et maîtrise de la latence

## 1. Pourquoi ne pas brancher `MCPStreamableHTTPTool` brut sur une passerelle métier

Microsoft Agent Framework fournit un adaptateur client MCP natif (`MCPStreamableHTTPTool`), tentant pour relier un serveur MCP externe directement au harnais. Dans un déploiement d'entreprise avec passerelle métier, le POC a explicitement **écarté** ce branchement direct pour trois raisons vérifiées `[PROUVÉ: ADR-007]` :

1. **Exposition excessive d'outils génériques** : brancher le serveur MCP en direct exposerait au modèle des outils bruts aux paramètres libres (ex. commutateur `support=true`, identifiants internes, champs techniques non filtrés par rôle) au lieu d'outils métier étroits et typés `[PROUVÉ: ADR-007]`.
2. **Signature cryptographique par requête et identité utilisateur** : la passerelle exige une signature HMAC calculée sur le corps exact de chaque requête accompagnée de l'en-tête d'identité utilisateur authentifié (`ADR-006`). Le client MCP natif ne signe pas chaque corps avec cette enveloppe personnalisée `[PROUVÉ: ADR-007]`.
3. **Conflit de dépendances SDK** : la version du client MCP intégrée au framework exigeait `mcp>=2.2`, incompatible avec le SDK utilisé par le serveur MCP du projet au moment de l'intégration `[PROUVÉ: ADR-007]`.

### Patron retenu : outils Python par rôle + transport JSON-RPC réutilisé

- Exposer au harnais des fonctions `@tool` Python **orientées métier et par rôle** (lecture en `never_require`, écriture en `always_require`) qui appellent la passerelle via le client JSON-RPC signé existant `[PROUVÉ: ADR-007, tools.py]`.
- **Réutiliser le client HTTP** (`httpx.AsyncClient`) au sein du tour pour éviter l'ouverture TLS répétée `[PROUVÉ: ADR-007]`.
- **Politique de nouvelles tentatives asymétrique** :
  - *Lectures* : jusqu'à 3 tentatives sur erreur transitoire `[PROUVÉ: ADR-007]`.
  - *Écritures* : nouvelle tentative **uniquement si la requête n'a jamais quitté le client** (erreur de connexion avant envoi), combinée à la clé d'idempotence `uuid5` côté approbation `[PROUVÉ: ADR-007, approvals.py]`.

## 2. Ce qui doit rester 100 % déterministe (sans appel LLM)

Tout ce qui n'exige pas d'interprétation de langage naturel libre gagne à rester en code déterministe : zéro coût de jetons, temps d'exécution en millisecondes, comportement testable de façon exacte `[PROUVÉ: digest.py, hr_desk.py, approvals.py]` :

| Capacité | Implémentation | Pourquoi hors LLM |
| --- | --- | --- |
| **Synthèse quotidienne proactive (`digest.py`)** | `build_digest(http, role, today)` + déduplication journalière `digest:{tenant}:{oid}:{day}` après 8 h en semaine | Sortie stable, aucun risque d'omission de dossier critique, zéro coût en jetons `[PROUVÉ: digest.py, technician.py]`. |
| **Balayage proactif des risques (`_risk_sweep`)** | `critical_risks(detail, today)` compare jalons dépassés + ruptures de stock vs date de commande limite, dédupliqué par `hr-alert:{tenant}:{ticket}:{key}` | Détection exhaustive, pas de fausse alerte, pas de double alerte si le support a déjà signalé le retard `[PROUVÉ: hr_desk.py, commit b2a49c4]`. |
| **Préparation proactive d'une carte d'action** | `Approvals.prepare_risk_mail(...)` construit la carte e-mail manager dès la détection du risque | L'opérateur valide en un clic sans rédiger ni copier de commande `[PROUVÉ: hr_desk.py, approvals.py]`. |
| **Validation métier des paramètres d'écriture** | Règles `delay_reason_for()`, format date ISO, contrôle de version `expectedVersion`, checklist `chk_*` | Corrige ou bloque toute incohérence proposée par le modèle avant écriture `[PROUVÉ: approvals.py, commit b2a49c4]`. |
| **Salutations simples (`bonjour`, `aide`, `menu`)** | Regex `GREETINGS` -> carte d'accueil avec amorces cliquables (`imBack`) | Réponse instantanée (< 200 ms) sans consommer de tour modèle `[PROUVÉ: technician.py]`. |

## 3. Maîtrise de la latence, des délais et de l'expérience Copilot / Teams

Dans Microsoft 365 Copilot, au-delà d'environ **15 secondes** sans réponse finale, l'interface peut afficher un avertissement de traitement prolongé (« *may still be processing* ») `[PROUVÉ: retour terrain POC]`. Les mesures observées sur un agent hébergé montrent environ **5 à 6 s** de démarrage à froid de session hébergée + **~11 s** pour un tour complet à plusieurs appels d'outils `[PROUVÉ: retour terrain POC]`.

### Leviers éprouvés pour rester fluide

1. **Heartbeat de saisie (`typing`) toutes les 4 secondes** : une tâche asynchrone envoie périodiquement une activité `typing` tant que `agent.run()` tourne, rassurant l'utilisateur dans Teams/Copilot `[PROUVÉ: harness.py]`.
2. **Délai maximal borné par tour (`AGENTIC_TURN_TIMEOUT = 75 s`)** : envelopper `agent.run()` dans `asyncio.wait_for(...)` et retourner un message d'erreur clair plutôt que de laisser la connexion pendre `[PROUVÉ: harness.py]`.
3. **Boucle d'outils bornée (`max_iterations = 10`)** : évite qu'un modèle hésitant n'enchaîne des relectures redondantes `[PROUVÉ: harness.py]`.
4. **Prompt court + skills ciblés** : réduire la taille des consignes système et éviter les instructions qui poussent le modèle à charger plusieurs skills ou lectures inutiles pour une question simple `[PROUVÉ: commit 731439e]`.
5. **Préchauffage avant démo / après déploiement** : envoyer un `bonjour` depuis chaque profil après un redéploiement pour initialiser la session hébergée hors temps critique `[PROUVÉ: tools/refresh-teams-sessions.ps1]`.

### Exemple de patron heartbeat + délai borné

```python
async def run_bounded_turn(agent, messages, session, send_typing, timeout_s: float = 75.0):
    stop = asyncio.Event()

    async def heartbeat():
        while not stop.is_set():
            await send_typing()
            try:
                await asyncio.wait_for(stop.wait(), timeout=4.0)
            except TimeoutError:
                pass

    pulse = asyncio.create_task(heartbeat())
    try:
        return await asyncio.wait_for(agent.run(messages, session=session), timeout=timeout_s)
    finally:
        stop.set()
        await asyncio.gather(pulse, return_exceptions=True)
```

*Source du patron : `src/agent/agentic/harness.py` (`AGENTIC_TURN_TIMEOUT = 75`, intervalle `4.0 s`) `[PROUVÉ]`.*

## Ce qui reste à qualifier

- **Réévaluation de `MCPStreamableHTTPTool`** : lorsque l'écosystème `mcp` converge et si le serveur MCP cible n'exige pas de signature HMAC personnalisée par corps de requête (ou accepte un `httpx.AsyncClient` personnalisé avec hook de signature), `MCPStreamableHTTPTool` peut redevenir pertinent pour des outils en lecture seule `[DÉDUIT: vérifiable par test d'intégration sur la version cible d'agent-framework-core]`.
- **Streaming de réponse dans Teams / Copilot** : le POC utilise un retour complet par tour avec heartbeat `typing` ; le streaming progressif côté Activity SDK peut réduire la latence perçue mais impose de gérer les cartes d'approbation émises en fin de tour `[DÉDUIT: vérifiable par prototype Activity SDK]`.

## Sources

- `ADR-007-orchestration-agentique.md`, `src/agent/agentic/harness.py`, `src/agent/agentic/digest.py`, `src/agent/agentic/approvals.py`, `src/agent/technician.py`, `src/agent/hr_desk.py`, `tools/refresh-teams-sessions.ps1`, commits `731439e` et `b2a49c4`, retours terrain POC (`[PROUVÉ]`).
