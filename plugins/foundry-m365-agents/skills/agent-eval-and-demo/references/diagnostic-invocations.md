# Conception de tâches `/invocations` de diagnostic

## 1. Pourquoi des tâches `/invocations` dédiées

Sur un agent hébergé Microsoft Foundry, l'accès direct au conteneur est limité et tester manuellement chaque dépendance (modèle, base documentaire, intégration Microsoft 365 / Work IQ, passerelle métier, messagerie, calendrier) depuis Teams est lent et peu fiable `[PROUVÉ: server.py]`.

Le point d'entrée `POST /invocations` du protocole Foundry permet d'exposer une table explicite `INVOCATION_TASKS` de tâches d'exploitation et de diagnostic, **strictement séparées des outils accessibles au modèle de langage** `[PROUVÉ: server.py]`.

### Comment les déclencher de façon fiable

Utiliser le CLI `azd` qui gère automatiquement l'authentification et la session d'invocation (là où un appel REST brut sans contexte approprié peut échouer en HTTP `403`) `[PROUVÉ: tools/reset-demo.ps1, server.py]` :

```powershell
azd ai agent invoke <nom-agent> --protocol invocations '{"task":"pilot_status"}'
```

## 2. Catalogue des tâches de diagnostic éprouvées

| Tâche (`task`) | Rôle opérationnel | Effet de bord | Ce qu'elle prouve |
| --- | --- | --- | --- |
| `pilot_status` | Santé globale et compteurs | Aucun (lecture seule) | État du mode (`agentic`/`legacy`), connectivité passerelle, présence des références de conversation Teams par rôle, taux d'autonomie (ex. part de questions résolues sans ticket) `[PROUVÉ: server.py, docs/demo.md]`. |
| `model_probe` | Connectivité au déploiement LLM | Aucun | Vérifie que le conteneur authentifie bien le client modèle Foundry (Managed Identity / RBAC) et obtient une réponse `[PROUVÉ: server.py]`. |
| `knowledge_probe` | Vérification de la base de connaissances | Aucun | Lance une requête de contrôle et retourne uniquement le nombre de correspondances et les noms des documents cités `[PROUVÉ: server.py]`. |
| `workiq_probe` / `workiq_ask_probe` | Connectivité Work IQ / recherche M365 | Aucun | Vérifie que le jeton et l'outil M365 répondent ; renvoie uniquement un booléen de correspondance et une taille en caractères `[PROUVÉ: server.py]`. |
| `mail_probe` | Connectivité envoi e-mail délégué | Vérifie configuration / essai contrôlé | Diagnostique si la capacité d'envoi ou le repli brouillon est actif `[PROUVÉ: server.py]`. |
| `calendar_probe` | Test bout-en-bout de création d'événement | **Auto-nettoyé** : crée puis annule immédiatement un événement test | Prouve que la création d'invitation Outlook fonctionne réellement (avec `event_id` retourné) sans laisser de trace dans l'agenda `[PROUVÉ: server.py]`. |
| `itsm_e2e` | Test d'intégration de la passerelle métier | Contrôlé / isolé | Vérifie bout en bout : refus RBAC (HTTP `403` attendu pour un rôle non autorisé), clé d'idempotence, isolation des notes internes entre rôles `[PROUVÉ: server.py]`. |
| `agentic_eval` | Campagne d'évaluation du modèle déployé | Crée des dossiers si `seed: true` (reset requis ensuite) | Mesure les scénarios en langage libre + `writesWithoutApproval: 0` + 0 fuite de secret `[PROUVÉ: server.py, evaluation.py]`. |
| `pilot_reset` | Remise à zéro complète avant démo | Supprime les dossiers de démo + états dérivés | Retourne la preuve explicite d'état vide (ex. `arrivalsLeft: []`) tout en préservant les références de conversation Teams `[PROUVÉ: server.py, tools/reset-demo.ps1]`. |
| `onboarding_sweep` / `day_one` / `demo_advance` | Déclencheurs contrôlés de routines | Envoie les alertes proactives ou avance l'horloge de démo | Permet de tester et démontrer les routines périodiques et le passage au jour J à la demande sans attendre 24 h `[PROUVÉ: server.py, test_agentic_desks.py]`. |

## 3. Règles de sécurité des tâches `/invocations`

1. **Liste blanche stricte (`INVOCATION_TASKS`)** : toute valeur `task` absente de la table renvoie une erreur claire ; ne jamais exécuter de fonction dynamique depuis la charge utile `[PROUVÉ: server.py]`.
2. **Jamais exposées au LLM** : aucune de ces tâches n'apparaît dans `READ_TOOLS` ou `WRITE_TOOLS` ; un utilisateur Teams ne peut ni les invoquer ni les déclencher par injection de prompt `[PROUVÉ: tools.py, server.py]`.
3. **Sorties systématiquement assainies** :
   - Retourner des booléens (`ok`, `matched`), des compteurs (`chars`, `checked`, `alerted`), des codes de statut HTTP et des noms de fichiers publics — **jamais** d'extrait brut d'e-mail M365, de contenu documentaire sensible, d'OID, de jeton ou de secret `[PROUVÉ: server.py]`.
4. **Auto-nettoyage des sondes actives** : toute sonde qui crée un objet externe (comme `calendar_probe`) doit exécuter sa suppression/annulation dans un bloc `finally` afin de ne pas polluer le locataire `[PROUVÉ: server.py]`.
5. **Idempotence des déclencheurs** : un déclencheur comme `day_one` appelé deux fois de suite ne doit accueillir l'utilisateur final qu'une seule fois (`welcomeSent: false, alreadyWelcomed: true` au second appel) `[PROUVÉ: test_agentic_desks.py]`.

## 4. Exemple de sortie assainie et ordre de diagnostic en cas d'incident

Exemple de structure JSON renvoyée par des sondes bien assainies (aucune donnée personnelle ni contenu brut) `[PROUVÉ: server.py]` :

```json
{
  "task": "pilot_status",
  "mode": "agentic",
  "gateway": "ok",
  "conversations": { "coordinator": true, "support": true, "end_user": true },
  "autonomy": { "questions": 5, "tickets": 1 }
}
```

```json
{
  "task": "knowledge_probe",
  "ok": true,
  "hits": 2,
  "documents": ["acces-distant-vpn.md", "premiers-pas.md"]
}
```

Face à un agent qui ne répond plus ou échoue dans Teams, exécuter les sondes de la plus simple à la plus intégrée `[DÉDUIT: vérifiable par temps de diagnostic réduit sur incident]` :

1. `pilot_status` — vérifie que le conteneur répond, que les références Teams sont connues et quel `ORCHESTRATION_MODE` est actif.
2. `model_probe` — isole un problème RBAC / quota / déploiement LLM de tout problème métier.
3. `itsm_e2e` — isole la signature HMAC, le réseau vers la passerelle et les règles de rôle.
4. `knowledge_probe` / `workiq_probe` / `calendar_probe` / `mail_probe` — isole l'intégration M365 défaillante sans toucher au parcours principal.

## Ce qui reste à qualifier

- **Contrôle d'accès aux tâches destructrices (`pilot_reset`, `demo_advance`) en production** : ces tâches conviennent à un environnement POC ou de démonstration ; en production, les désactiver par variable d'environnement (ex. `ALLOW_DEMO_TASKS=0`) afin d'interdire tout reset ou décalage de date `[DÉDUIT: vérifiable par revue de sécurité avant mise en production]`.
- **Timeout HTTP d'`azd ai agent invoke`** : sur une campagne `agentic_eval` complète, paginer par rôle ou via `offset`/`limit` si la passerelle impose un plafond de durée `[PROUVÉ: evaluation.py]`.

## Sources

- `src/agent/hosting/server.py`, `src/agent/agentic/evaluation.py`, `tools/reset-demo.ps1`, `tests/test_agentic_desks.py`, `docs/demo.md` (`[PROUVÉ]`).
