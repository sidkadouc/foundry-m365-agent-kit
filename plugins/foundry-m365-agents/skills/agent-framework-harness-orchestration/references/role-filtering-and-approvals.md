# Filtrage des outils par rôle, approbations déterministes et secrets éphémères

## 1. Identité issue de l'activité, jamais du modèle

Dans un agent Teams / Microsoft 365 Copilot hébergé sur Foundry, l'identité (`oid`, `tid`, nom, rôle) est extraite exclusivement de l'activité vérifiée par l'hôte (`hosted_activity`) `[PROUVÉ: server.py]` :

- En environnement hébergé (`FOUNDRY_HOSTING_ENVIRONMENT`), le serveur contrôle `call_id`, `user_id` et la correspondance `original_subject` (OID/TID) entre le contexte d'invocation et l'expéditeur de l'activité `[PROUVÉ: server.py]`.
- Sous authentification Bot Service (`TEAMS_TENANT_AUTH=1`), le serveur vérifie que le locataire de l'activité correspond au locataire autorisé `[PROUVÉ: server.py]`.
- Aucun outil ne reçoit `user_id`, `role` ou `tenant_id` comme paramètre rempli par le modèle ; ces valeurs vivent dans la clôture (`Toolbox`) liée au tour courant `[PROUVÉ: tools.py]`.
- Pour un rôle strictement personnel (utilisateur final / nouvel arrivant), l'outil de lecture de son propre dossier ne prend **aucun paramètre** (ex. `mon_dossier()`) afin de rendre structurellement impossible l'interrogation d'un autre dossier `[PROUVÉ: tools.py, test_agentic_desks.py]`.

## 2. Défense en profondeur sur le filtrage d'outils

Ne jamais compter sur une seule couche de filtrage. Le POC empile **quatre vérifications indépendantes** `[PROUVÉ: harness.py, tools.py, approvals.py]` :

1. **Inscription par rôle** : seuls `READ_TOOLS[role]` (`approval_mode="never_require"`) et `WRITE_TOOLS[role]` (`approval_mode="always_require"`) sont passés à `create_harness_agent`.
2. **`FunctionMiddleware` (`RoleGuard`)** : intercepte chaque appel d'outil avant exécution ; si `context.function.name` n'appartient pas à `toolbox.allowed() | SKILL_TOOLS`, journalise un événement `agentic_tool_refused` et renvoie un refus textuel sans exécuter la fonction.
3. **Filtrage à la préparation (`toolbox.approve`)** : lors de la lecture de `response.user_input_requests`, toute fonction absente de `WRITE_TOOLS[role]` est rejetée.
4. **Double contrôle dans le gestionnaire d'approbations (`Approvals._issue` et `Approvals.execute`)** : vérifie que l'opération (`op`) est autorisée dans `OPS[role]` et que le propriétaire de la carte correspond à l'utilisateur qui clique.

À cela s'ajoute l'**isolation des données retournées** : la façade de lecture (`Portfolio(http, support=(role == "technician"))`) masque les notes internes et les attributs réservés au support avant même que le JSON n'entre dans la fenêtre de contexte du modèle `[PROUVÉ: portfolio.py, tools.py]`.

## 3. Approbations `always_require` : exécution déterministe hors modèle

### Ce que documente Agent Framework vs le choix d'architecture recommandé

La documentation officielle d'Agent Framework montre qu'un outil décoré `@tool(approval_mode="always_require")` interrompt l'exécution et remplit `response.user_input_requests` (chacun portant `function_call.name` et `function_call.arguments`), puis propose par défaut de renvoyer `to_function_approval_response(True/False)` au modèle sur la même session `[DOCUMENTÉ: https://learn.microsoft.com/en-us/agent-framework/agents/tools/tool-approval, vérifié 2026-12]`.

**Divergence délibérée et éprouvée en entreprise** : pour un canal Teams/Copilot, **ne pas renvoyer le clic de confirmation au modèle** `[PROUVÉ: ADR-007, harness.py, approvals.py]`. À la place :

1. Pendant le tour LLM, chaque `user_input_request` est intercepté dans `harness.py` et transmis à `toolbox.approve(name, args)`.
2. `Approvals` valide les arguments contre l'état courant du système métier (dossier existant, étape ouverte, format de date/e-mail, cohérence du motif métier via une règle déterministe comme `delay_reason_for()`), stocke la charge utile validée sous un jeton et retourne une **Adaptive Card** récapitulant exactement ce qui sera écrit.
3. Si toutes les préparations demandées par le modèle échouent aux contrôles métier (`notes` non vides et aucune carte émise), effectuer **une unique passe de retour** avec une note système (`[Note système : préparation refusée par les contrôles — ...]`) pour que le modèle explique proprement la raison sans inventer `[PROUVÉ: harness.py]`.
4. Au clic humain sur **Confirmer**, le serveur exécute directement `Approvals.execute(...)` en Python pur, sans nouvel appel LLM : latence faible, coût nul en jetons, zéro risque de reformulation ou d'hallucination des paramètres au moment d'écrire `[PROUVÉ: ADR-007, approvals.py, technician.py]`.

### Cycle de vie sécurisé du jeton de confirmation

| Propriété | Implémentation éprouvée | Raison |
| --- | --- | --- |
| **Génération du jeton** | `secrets.token_hex(16)` (128 bits d'entropie) | Imprévisible, non forgeable depuis une carte cliente `[PROUVÉ: approvals.py]`. |
| **Clé de stockage** | `agentic-approval:{tenant}:{owner}:{token}` | Lie le jeton au locataire et à l'OID propriétaire ; un autre utilisateur ne peut pas confirmer la carte `[PROUVÉ: approvals.py]`. |
| **Durée de vie (TTL)** | `900 s` (15 min) en interactif ; `3 jours` pour une carte issue d'une alerte proactive | Empêche l'exécution tardive d'une action périmée `[PROUVÉ: approvals.py]`. |
| **Consommation atomique** | `await cards.delete(key)` **avant** l'appel d'écriture aval | Empêche deux clics rapprochés de lancer deux écritures `[PROUVÉ: approvals.py]`. |
| **Clé d'idempotence** | `uuid.uuid5(NAMESPACE_URL, f"agentic:{tenant}:{token}")` (et UUID dérivé par élément en lot) | Protège le système aval contre tout doublon réseau `[PROUVÉ: approvals.py]`. |
| **Rejeu sur double-clic** | Résultat stocké sous `{key}:done` (TTL court) après masquage des secrets | Un second clic renvoie le résultat lisible au lieu d'une erreur opaque `[PROUVÉ: approvals.py]`. |
| **Revalidation au clic** | Vérification de version (`expectedVersion` -> HTTP 409) et des préconditions métier (ex. cases de procédure toutes cochées `chk_* == "true"`, créneau inchangé) | Refuse l'écriture si le dossier a évolué entre l'aperçu et le clic `[PROUVÉ: approvals.py, technician.py]`. |
| **Annulation explicite** | Action `CANCEL` supprime la clé et renvoie une confirmation neutre | Permet de fermer proprement une carte sans laisser de jeton actif `[PROUVÉ: approvals.py]`. |

### Traitement des erreurs de service externe lors du clic

Distinguer trois issues lors d'un appel externe (ex. création d'invitation calendrier ou envoi d'e-mail via une intégration Microsoft 365) `[PROUVÉ: approvals.py, test_agentic_desks.py]` :

- **Succès vérifié** (identifiant d'événement ou d'envoi retourné) : confirmer l'envoi dans la réponse.
- **Refus de politique / service non configuré** (`PolicyDenied`) : indiquer explicitement qu'aucun envoi n'est parti et proposer un repli sûr (ex. lien de composition prérempli ou brouillon).
- **Résultat incertain** (`Uncertain` / délai dépassé) : ne jamais affirmer que c'est envoyé ni proposer un lien qui risquerait un doublon ; demander une vérification manuelle `[PROUVÉ: test_agentic_desks.py]`.

## 4. Gestion des secrets éphémères (ex. code d'accès temporaire / TAP)

Lorsqu'une action métier doit manipuler un secret à durée limitée (tel qu'un Temporary Access Pass simulé ou un jeton de démarrage) `[PROUVÉ: catalog.py, approvals.py, test_agentic_desks.py]` :

1. **Génération tardive** : ne jamais générer le secret pendant le tour LLM ni à la préparation de la carte ; le créer avec `secrets.choice` uniquement à l'intérieur de `Approvals.execute()` après le clic humain.
2. **Affichage unique et effacement mémoire** : afficher le secret une seule fois à l'opérateur (mention explicite « affiché une seule fois ») si l'envoi délégué n'est pas disponible, puis écraser les variables locales (`secret = ""`, `mail = ""`) dès la fin du traitement.
3. **Purge avant mise en cache `:done`** : appliquer une expression régulière de caviardage (`SHOWN_ONCE`) avant d'écrire `{key}:done` afin qu'un double-clic ne réaffiche jamais le secret.
4. **Zéro trace persistée** : n'écrire dans les commentaires du ticketing qu'un marqueur non secret (ex. « identifiants transmis au destinataire »), ne jamais l'injecter dans `agentic-history`, et ne jamais le journaliser.
5. **Preuve automatisée** : couvrir ces 4 invariants par test unitaire (inspection de `caplog`, du stockage mémoire `cards._data`, des commentaires créés et du texte de second clic) ainsi que par le détecteur `SECRET` du harnais d'évaluation `[PROUVÉ: test_agentic_desks.py, evaluation.py]`.

## Ce qui reste à qualifier

- **Rotation et chiffrement au repos des cartes stockées** : vérifier les garanties de chiffrement et de purge automatique du stockage hôte (`FoundryStorage` ou magasin alternatif) selon la sensibilité des champs placés dans les cartes `[DÉDUIT: vérifiable via la documentation de conformité Foundry et revue d'architecture sécurité]`.
- **Véritable émission TAP Microsoft Graph en production** : dans le POC, le TAP est simulé ; en production, exiger une autorisation Graph à privilège minimal dédiée et ne jamais afficher le TAP réel dans le texte Teams si une remise hors bande est possible `[DÉDUIT: vérifiable par revue Entra ID / Graph]`.

## Sources

- `ADR-007-orchestration-agentique.md`, `src/agent/agentic/harness.py`, `src/agent/agentic/tools.py`, `src/agent/agentic/approvals.py`, `src/agent/agentic/catalog.py`, `src/agent/agentic/portfolio.py`, `src/agent/hosting/server.py`, `tests/test_agentic_desks.py` (`[PROUVÉ]`).
- `https://learn.microsoft.com/en-us/agent-framework/agents/tools/tool-approval` (`[DOCUMENTÉ, vérifié 2026-12]`).
