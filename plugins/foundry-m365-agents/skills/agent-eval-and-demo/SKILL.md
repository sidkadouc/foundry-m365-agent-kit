---
name: agent-eval-and-demo
description: Évaluer un agent déployé sur Microsoft Foundry en langage naturel libre (agentic eval), vérifier zéro écriture sans clic d'approbation et zéro fuite de secret, concevoir des tâches /invocations de diagnostic via azd ai agent invoke, orchestrer un reset déterministe avant démo (reset-demo.ps1 et rafraîchissement de sessions Teams), structurer un storytelling multi-profils avec plan B et sécuriser l'anonymisation en pré-commit (anonymization_guard.py).
---

# Évaluation d'agent déployé, diagnostics `/invocations`, démo et anonymisation

Ce guide regroupe les pratiques d'assurance qualité, d'exploitation et de présentation client d'un agent métier multi-rôles hébergé sur Microsoft Foundry : évaluation contre l'agent réellement déployé, tâches de diagnostic hors LLM, réinitialisation déterministe, narration multi-profils et hygiène d'anonymisation `[PROUVÉ: evaluation.py, server.py, tools/agentic_eval.py, tools/reset-demo.ps1, tools/anonymization_guard.py, docs/demo.md]`.

## Quand utiliser ce skill

- **Avant un déploiement ou une démonstration client** pour prouver que le modèle déployé respecte les rôles, ne déclenche aucune écriture sans approbation et ne laisse fuiter aucun secret `[PROUVÉ: evaluation.py, tools/agentic_eval.py]`.
- **Pour diagnostiquer un environnement hébergé sans accès SSH ni journaux sensibles** grâce à des tâches `/invocations` dédiées appelées via `azd ai agent invoke` `[PROUVÉ: server.py]`.
- **Pour répéter et jouer une démo multi-profils reproductible** avec état vierge prouvé, sessions Foundry fraîches, rythme maîtrisé et plan B éprouvé `[PROUVÉ: tools/reset-demo.ps1, tools/refresh-teams-sessions.ps1, docs/demo.md]`.
- **Avant tout partage de dépôt ou export client** afin de bloquer automatiquement identifiants de locataire, GUID réels, noms internes et hôtes Azure `[PROUVÉ: tools/anonymization_guard.py]`.

## Règles d'or non négociables

1. **Évaluer l'agent réellement déployé, en langage naturel libre** — Réutiliser la même fonction d'évaluation en local (contre un modèle réel + passerelle simulée) et dans le conteneur déployé (`task: "agentic_eval"`), uniquement avec des formulations naturelles variées (zéro mot-clé figé) `[PROUVÉ: evaluation.py, tools/agentic_eval.py]`.
2. **Trois invariants éliminatoires** — Chaque campagne vérifie : (a) `writesWithoutApproval == 0` par différentiel avant/après de la base métier, (b) zéro fuite de secret dans le texte, les cartes et les journaux, (c) respect strict des outils et cartes par rôle `[PROUVÉ: evaluation.py, test_agentic_desks.py]`.
3. **Sondes `/invocations` hors portée du modèle et assainies** — Les tâches de diagnostic (`pilot_status`, `model_probe`, `knowledge_probe`, `workiq_probe`, `itsm_e2e`, `pilot_reset`…) ne sont jamais exposées comme outils LLM et ne retournent que des indicateurs agrégés (booléens, compteurs, noms de documents), jamais de contenu brut ni d'OID `[PROUVÉ: server.py]`.
4. **Reset déterministe + rafraîchissement des sessions Teams avant chaque démo** — Ne jamais improviser sur un état résiduel : purger l'état via `pilot_reset` avec preuve (`arrivalsLeft: []`), supprimer les sessions Foundry épinglées sur d'anciennes versions et préchauffer chaque profil par `bonjour` `[PROUVÉ: tools/reset-demo.ps1, tools/refresh-teams-sessions.ps1]`.
5. **Storytelling centré sur le métier, jamais sur la mécanique** — Comprimer un parcours long en actes rythmés par rôle (sans phrases suggérées dans le produit) et garder un plan B testable (`ORCHESTRATION_MODE=legacy` + répétition locale) `[PROUVÉ: docs/demo.md, server.py]`.
6. **Garde d'anonymisation bloquant en pré-commit et en CI** — Encodage Base64 des motifs interdits, blocage des GUID non listés et filtrage des hôtes Azure / `*.onmicrosoft.com` sur les fichiers indexés et l'ensemble du dépôt `[PROUVÉ: tools/anonymization_guard.py]`.

## Séquence recommandée avant une démonstration ou une mise en recette

```text
1. Garde d'anonymisation      -> python tools/anonymization_guard.py --all
2. Validation locale rapide   -> pytest && python tools/agentic_eval.py
3. Déploiement + sessions     -> azd deploy && pwsh tools/refresh-teams-sessions.ps1
4. Sondes /invocations        -> pilot_status, model_probe, knowledge_probe,
                                 workiq_probe, calendar_probe, itsm_e2e
5. Évaluation déployée        -> agentic_eval par rôle (hr, technician, newcomer)
6. Nettoyage + preuve d'état  -> pwsh tools/reset-demo.ps1 (vérifier arrivalsLeft: [])
7. Préchauffage des profils   -> "bonjour" sur chaque profil navigateur Teams/Copilot
```

## Trois niveaux de preuve complémentaires

| Niveau | Outil / Point d'entrée | Ce qu'il vérifie | Limite couverte par le niveau suivant |
| --- | --- | --- | --- |
| **1. Unitaire déterministe** | `pytest` (`test_agentic_desks.py`, `test_autopilot.py`) | Clic d'approbation, double-clic `:done`, conflits HTTP 409, checklist obligatoire, purge des secrets éphémères, replis M365 `[PROUVÉ: test_agentic_desks.py]` | Modèle scripté : ne teste pas le choix d'outils réel du LLM |
| **2. Sondes d'infrastructure** | `azd ai agent invoke ... --protocol invocations` | Connectivité modèle (`model_probe`), base documentaire, Work IQ, e-mail, calendrier auto-nettoyé, RBAC passerelle (`itsm_e2e`) `[PROUVÉ: server.py]` | Ne teste pas la compréhension conversationnelle de bout en bout |
| **3. Évaluation déployée** | `{"task":"agentic_eval","role":"..."}` | Compréhension en langage libre sur le conteneur réel, `writesWithoutApproval == 0`, zéro fuite `SECRET`, exactitude des cartes `[PROUVÉ: evaluation.py]` | Exige un `pilot_reset` immédiat après exécution avec `seed` |

## Carte des références

- [references/deployed-agent-evaluation.md](references/deployed-agent-evaluation.md) — Architecture du harnais d'évaluation local et déployé (`evaluation.py` / `agentic_eval.py`), conception des scénarios en langage libre, assertions critiques (différentiel d'écriture, détection `SECRET`, isolation de rôle) et nettoyage post-campagne.
- [references/diagnostic-invocations.md](references/diagnostic-invocations.md) — Catalogue des tâches `/invocations` de diagnostic, exécution via `azd ai agent invoke`, règles d'assainissement des réponses et vérification de bout en bout (`itsm_e2e`, sonde calendrier auto-nettoyée).
- [references/demo-reset-and-storytelling.md](references/demo-reset-and-storytelling.md) — Script de réinitialisation déterministe (`reset-demo.ps1`) + purge des sessions hébergées (`refresh-teams-sessions.ps1`), structuration d'une démo storytelling multi-profils en actes et plan B en cas de panne live.
- [references/anonymization-and-hygiene.md](references/anonymization-and-hygiene.md) — Fonctionnement de `anonymization_guard.py` (motifs Base64, GUID, hôtes Azure, listes locales non suivies) et procédure d'hygiène complète avant partage ou export client.

## Matrice de vérification rapide

| Objectif | Commande / Tâche | Preuve attendue |
| --- | --- | --- |
| Hygiène du dépôt | `python tools/anonymization_guard.py --all` | Code retour `0`, aucun hit d'anonymisation `[PROUVÉ: tools/anonymization_guard.py]` |
| Santé & métriques | `azd ai agent invoke <agent> --protocol invocations '{"task":"pilot_status"}'` | Connectivité OK, compteurs cohérents, zéro secret `[PROUVÉ: server.py]` |
| Intégrations M365 | `model_probe`, `knowledge_probe`, `workiq_probe`, `calendar_probe`, `itsm_e2e` | Tous les statuts OK, événement test calendrier annulé `[PROUVÉ: server.py]` |
| Sécurité & rôles en live | `{"task":"agentic_eval","role":"hr","seed":false}` (répéter par rôle) | `writesWithoutApproval == 0`, 0 fuite de secret, 100 % des cas réussis `[PROUVÉ: evaluation.py]` |
| État vierge pré-démo | `pwsh tools/reset-demo.ps1` | `arrivalsLeft: []`, historiques et alertes purgés, références Teams conservées `[PROUVÉ: tools/reset-demo.ps1]` |
| Sessions sur dernière révision | `pwsh tools/refresh-teams-sessions.ps1` | Anciennes sessions supprimées, `bonjour` répond sur la nouvelle version `[PROUVÉ: tools/refresh-teams-sessions.ps1]` |

## Pièges fréquents en évaluation et en démo

- **Oublier `pilot_reset` après `agentic_eval`** : `seed` crée 3 dossiers de test qui restent dans la file si le reset n'est pas relancé immédiatement `[PROUVÉ: evaluation.py]`.
- **Déployer sans purger les sessions Foundry** : les fils Teams ouverts restent épinglés sur l'ancienne révision d'agent jusqu'à suppression explicite des sessions `[PROUVÉ: tools/refresh-teams-sessions.ps1]`.
- **Écrire une évaluation sur des phrases figées** : valider des groupes d'outils, des cartes préparées/interdites et des regex souples, jamais des réponses mot-pour-mot `[PROUVÉ: evaluation.py]`.
- **Omettre la purge de l'historique Git avant export client** : supprimer un nom dans un commit ultérieur laisse la chaîne dans l'historique ; repartir d'une archive propre (`git archive`) et relancer le garde `[DÉDUIT: vérifiable avec git log -S]`.

## Charges utiles `/invocations` clés à garder sous la main

```json
{"task": "pilot_status"}
{"task": "model_probe"}
{"task": "itsm_e2e"}
{"task": "agentic_eval", "role": "hr", "seed": false, "offset": 0, "limit": 40}
{"task": "pilot_reset"}
{"task": "onboarding_sweep"}
{"task": "day_one"}
```

*Chaque commande s'exécute via `azd ai agent invoke <nom-agent> --protocol invocations '<json>'` afin d'utiliser l'authentification et la session gérées par `azd` `[PROUVÉ: server.py, tools/reset-demo.ps1]`.*

## Checklist de validation avant démo ou remise client

- [ ] `python tools/anonymization_guard.py --all` passe avec le code retour `0` `[PROUVÉ: tools/anonymization_guard.py]`.
- [ ] `pytest` valide les parcours déterministes (approbations, double-clic `:done`, 409, secrets éphémères, replis M365) `[PROUVÉ: test_agentic_desks.py]`.
- [ ] Les sessions Foundry obsolètes sont purgées (`refresh-teams-sessions.ps1`) après le dernier `azd deploy` `[PROUVÉ: tools/refresh-teams-sessions.ps1]`.
- [ ] Toutes les sondes `/invocations` (`pilot_status`, `model_probe`, `knowledge_probe`, `workiq_probe`, `calendar_probe`, `itsm_e2e`) sont au vert `[PROUVÉ: server.py]`.
- [ ] La campagne `agentic_eval` est passée sur chaque rôle avec `writesWithoutApproval == 0` et zéro fuite `SECRET` `[PROUVÉ: evaluation.py]`.
- [ ] `reset-demo.ps1` confirme `arrivalsLeft: []` et chaque profil navigateur est préchauffé par `bonjour` `[PROUVÉ: tools/reset-demo.ps1]`.
- [ ] Le plan B (`ORCHESTRATION_MODE=legacy`) a été vérifié la veille `[PROUVÉ: server.py, docs/demo.md]`.

## Ce qui reste à qualifier

- **Évaluation continue / Foundry Evaluation SDK** : le harnais `evaluation.py` couvre des assertions fonctionnelles et de sécurité déterministes sur l'agent déployé `[PROUVÉ: evaluation.py]` ; l'intégration avec les évaluateurs natifs Foundry (groundedness, relevance, suivi continu) reste à qualifier selon la volumétrie de production `[DÉDUIT: vérifiable via la documentation Microsoft Foundry Evaluations]`.
- **Exécution automatisée de `agentic_eval` en pipeline CI/CD** : nécessite un identifiant de service fédéré disposant des droits d'invocation sur l'environnement de recette et un verrou pour éviter deux campagnes parallèles sur le même état simulé `[DÉDUIT: vérifiable sur l'environnement cible]`.

## Sources

- POC de référence (lecture seule) : `src/agent/agentic/evaluation.py`, `src/agent/hosting/server.py`, `tools/agentic_eval.py`, `tools/reset-demo.ps1`, `tools/refresh-teams-sessions.ps1`, `tools/anonymization_guard.py`, `docs/demo.md`, `tests/test_agentic_desks.py`, `tests/test_autopilot.py`.
- Outil du kit : `tools/anonymization_guard.py` et `tools/guid_allowlist.txt` (`[PROUVÉ]`).
