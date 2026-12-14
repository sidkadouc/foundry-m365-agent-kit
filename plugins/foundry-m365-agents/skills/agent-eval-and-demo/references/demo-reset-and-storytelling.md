# Reset déterministe, rafraîchissement des sessions et storytelling de démo

## 1. Zéro improvisation : le reset déterministe avant chaque démo

Une démonstration agentique échoue presque toujours pour l'une de ces deux raisons évitables : un **état résiduel** (ancien dossier, alerte déjà marquée envoyée, historique pollué) ou une **session hébergée épinglée** sur une version antérieure du code `[PROUVÉ: tools/reset-demo.ps1, tools/refresh-teams-sessions.ps1]`.

### Script `reset-demo.ps1` : ce qu'il nettoie et ce qu'il préserve

Le script invoque `{"task":"pilot_reset"}` via `azd ai agent invoke <agent> --protocol invocations` et vérifie le retour JSON `[PROUVÉ: tools/reset-demo.ps1, server.py, commit e174b15]` :

- **Purge** :
  - Tous les dossiers créés pendant les essais (hors fixtures statiques éventuelles).
  - Les historiques conversationnels (`agentic-history:{oid}`) de tous les profils.
  - Les clés de déduplication d'alertes (`hr-alert:...`), de synthèses quotidiennes (`digest:...`), de jetons de cartes d'approbation (`agentic-approval:...`) et le lien d'incarnation du rôle utilisateur final (`newcomer-link:...`) `[PROUVÉ: server.py, commit 731439e, test_agentic_desks.py]`.
- **Préserve** :
  - Les références de conversation Teams enregistrées à l'installation, afin que les notifications proactives arrivent immédiatement dans les fils ouverts sans réinstaller l'application `[PROUVÉ: server.py, tools/reset-demo.ps1]`.
- **Preuve obligatoire en sortie** :
  - Le script affiche et contrôle que la file est vide (`arrivalsLeft: []`) ; si la passerelle métier possède un état mémoire propre, un commutateur optionnel `-RestartMcp` redémarre sa révision Container Apps `[PROUVÉ: tools/reset-demo.ps1]`.

### Rafraîchissement des sessions Teams après chaque `azd deploy`

Sur Microsoft Foundry, une session d'agent hébergé reste attachée à la version d'agent sur laquelle elle a démarré (même lorsqu'elle est `idle`). Après tout déploiement `[PROUVÉ: tools/refresh-teams-sessions.ps1]` :

1. Lister les sessions ouvertes de l'agent hébergé et supprimer celles qui pointent vers une ancienne version via `DELETE .../endpoint/sessions/{id}?api-version=v1`.
2. Ouvrir chaque profil navigateur Teams / Copilot et envoyer `bonjour` **avant l'arrivée de l'audience** : cela recrée la session sur la nouvelle version et évite les 5 à 6 s de démarrage à froid en direct `[PROUVÉ: tools/refresh-teams-sessions.ps1, retour terrain POC]`.

> **Piège PowerShell vérifié** : ne jamais glisser d'apostrophe typographique (`’`) dans une chaîne délimitée par apostrophes simples dans un script `.ps1` (incident réel corrigé dans le commit `bb337f7`) ; privilégier l'ASCII strict dans les scripts de démo `[PROUVÉ: commit bb337f7]`.

## 2. Structurer un storytelling multi-profils efficace

Une démo d'agent multi-rôles doit raconter une **histoire métier continue** plutôt qu'un catalogue technique de fonctionnalités `[PROUVÉ: docs/demo.md]`.

### Patron éprouvé : 5 actes, 3 profils, 20 minutes

| Élément | Pratique éprouvée | Bénéfice face au client |
| --- | --- | --- |
| **3 profils navigateurs distincts** | Un profil par rôle (ex. coordinateur, opérateur support, utilisateur final), fenêtres prêtes côte à côte ou onglets nommés | Rend immédiatement tangibles la séparation des rôles et les notifications croisées en temps réel `[PROUVÉ: docs/demo.md]`. |
| **Compression temporelle maîtrisée** | Utiliser des dates relatives réalistes (ex. un dossier proche de l'échéance critique à J-7/J-5) et les déclencheurs `/invocations` (`onboarding_sweep`, `day_one`) | Compresse un processus d'un mois en 20 minutes sans tricher sur la logique de détection `[PROUVÉ: docs/demo.md, server.py]`. |
| **Langage naturel libre (zéro commande)** | Saisir des phrases courtes et naturelles ; aucune phrase suggérée affichée par l'assistant | Prouve l'autonomie réelle du harnais + Agent Skills au lieu d'un arbre de menus déguisé `[PROUVÉ: docs/demo.md, commit 731439e]`. |
| **Preuve humaine dans la boucle** | Montrer au moins une lecture libre, une carte d'approbation annulée ou modifiée, une confirmation avec écriture vérifiée et une protection de secret affiché une seule fois | Rassure immédiatement la sécurité et les métiers sur la gouvernance `[PROUVÉ: docs/demo.md, approvals.py]`. |
| **Encadré « Ce que ça change » par acte** | Conclure chaque acte par une phrase d'impact concret pour le rôle concerné et terminer par un indicateur chiffré (`pilot_status`, ex. part d'autonomie 80/20 sans ticket) | Ancre la valeur métier au lieu de s'arrêter à l'effet « waouh » `[PROUVÉ: docs/demo.md]`. |

### Séquence type en 5 actes (généralisable à tout domaine)

1. **Acte 1 — Déclaration & orchestration initiale (rôle coordinateur)** : création en langage naturel (même en lot), vérification par carte d'approbation, notification proactive instantanée au rôle support.
2. **Acte 2 — Préparation guidée & maîtrise du contexte (rôle support)** : réponse « prépare son dossier » (prouve la mémoire de la notification), consultation des procédures et stocks sans écriture intempestive, validation contrôlée d'une étape.
3. **Acte 3 — Détection proactive de risque & escalade en un clic** : déclenchement du balayage (`onboarding_sweep`), alerte ciblée avec impact sur l'échéance et carte d'information prête à confirmer (sans double alerte).
4. **Acte 4 — Sécurité & actions sensibles (secret éphémère + calendrier)** : envoi d'identifiants avec code temporaire jamais persisté, proposition de créneau et invitation Outlook vérifiée.
5. **Acte 5 — Autonomie de l'utilisateur final (`day_one`) & bilan chiffré** : réponse sourcée dans la base documentaire (zéro ticket créé), puis création de ticket prérempli lorsqu'un vrai blocage survient, conclue par `pilot_status` `[PROUVÉ: docs/demo.md]`.

## 3. Plan B en cas de panne en direct

Préparer et tester les trois filets de sécurité **la veille**, jamais 5 minutes avant la réunion `[PROUVÉ: docs/demo.md, server.py]` :

1. **Dégradation du modèle LLM / latence excessive** : basculer `ORCHESTRATION_MODE=legacy` et redéployer (ou disposer d'un slot/environnement de secours) pour dérouler l'ensemble du scénario métier via les cartes déterministes `[PROUVÉ: server.py, ADR-007]`.
2. **Échec d'un connecteur externe M365 (e-mail ou calendrier)** : s'appuyer sur les replis natifs prévus dans le code (affichage unique du code temporaire / brouillon ou lien de composition prérempli), ce qui devient même une preuve positive de résilience face au client `[PROUVÉ: approvals.py, test_agentic_desks.py]`.
3. **Répétition locale hors ligne** : garder `pytest` et `tools/agentic_eval.py` prêts ainsi que des captures d'écran propres de chaque acte si le réseau de salle bloque Teams `[DÉDUIT: pratique standard de sécurisation de démonstration]`.

## Ce qui reste à qualifier

- **Synchronisation des horloges / fuseaux horaires** : dans le POC, les calculs de jalons et l'ouverture de la synthèse après 8 h utilisent un fuseau fixe (`Europe/Paris`) `[PROUVÉ: technician.py]` ; paramétrer le fuseau si la démo ou le déploiement cible d'autres géographies.

## Sources

- `tools/reset-demo.ps1`, `tools/refresh-teams-sessions.ps1`, `docs/demo.md`, `src/agent/hosting/server.py`, `src/agent/agentic/approvals.py`, `tests/test_agentic_desks.py`, commits `bb337f7`, `731439e`, `e174b15`, retours terrain POC (`[PROUVÉ]`).
