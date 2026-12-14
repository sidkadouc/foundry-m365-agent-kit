# Latence de consommation et modèle de coûts combiné (Work IQ + Azure Foundry)

Évaluer le coût d'un agent Microsoft Foundry connecté à Work IQ suppose d'additionner **deux postes indépendants** (facture Copilot Credits M365 + facture Azure) et de tenir compte du caractère **asynchrone** du comptage des crédits.

## Latence de remontée de consommation observée

Sur le tenant réel du labo (tests exécutés le `2026-12-07`), l'endpoint Graph `GET /beta/copilot/costManagement/userBalances/{oid}/serviceBalances/workIQ` a retourné `[PROUVÉ]` (labo Work IQ `billing_results.json`) :

- `usedQuantity: 88.8` (crédits) ;
- `usageAsOfDateTime: "2026-12-03T16:56:00Z"` — soit un **retard d'environ 4 jours** ;
- Après plusieurs dizaines d'appels `fetch`, `ask`, `retrieve`, REST et A2A exécutés pendant la session, le compteur est resté **strictement figé à `88.8`** sur toute la durée du test.

### Conséquences opérationnelles pour les projets clients

1. **Les plafonds ne sont pas des coupe-circuit temps réel** : un pic soudain (boucle de prompts, outil appelé en rafale, test de charge) peut dépasser le plafond mensuel avant que le système ne coupe l'accès `[PROUVÉ]` (labo Work IQ) ; d'où l'existence même de la catégorie *unbilled overage* dans les rapports mensuels `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/api/admin-settings/cost-management/overview, vérifié 2026-12).
2. **Protections applicatives recommandées** :
   - Préférer `fetch` (`0,1` crédit fixe) à `ask` (variable) pour les lectures structurées connues (`/me`, `/me/calendarView`, recherche d'un utilisateur) `[DÉDUIT]` (vérifiable en comparant les rapports quotidiens `usageReports` avant/après) ;
   - Mettre en cache en mémoire les lectures stables pendant le tour ou la session (ex. identité `/me`, disponibilité déjà consultée) ;
   - Configurer des alertes de politique tôt (ex. **50 %** et **80 %** du plafond mensuel) et des limites par utilisateur raisonnables pour absorber le décalage de remontée `[DOCUMENTÉ]` `[DÉDUIT]`.
3. **Recette FinOps** : ne jamais conclure qu'un appel Work IQ « ne consomme rien » parce que le tableau de bord Cost Management reste immobile le jour même ; contrôler le rapport quotidien après consolidation (J+1 à J+4) `[PROUVÉ]`.

## Modèle de coût combiné : socle Azure Foundry + Copilot Credits M365

Les ordres de grandeur ci-dessous proviennent du chiffrage catalogue public Azure (région Europe, en USD, hors remises EA/MCA) établi pour un agent hébergé Foundry exposé dans Teams avec un serveur MCP métier `[PROUVÉ]` (POC `docs/securite/couts.md`, checkpoint 190). **Toujours confirmer avec la calculatrice Azure et le contrat client.**

### Poste A — Socle minimal (phase 1 / POC ou pilote public)

Estimation globale : **~40 à 60 $/mois** pour un usage modéré (~50 conversations/jour en heures ouvrées), hors Copilot Credits Work IQ `[PROUVÉ]` (POC `docs/securite/couts.md`) :

| Ressource Azure | Modèle de facturation | Ordre de grandeur mensuel |
| --- | --- | --- |
| Compte et projet **Microsoft Foundry** | Gratuit (facturation à l'usage des ressources consommées) | `0 $` |
| **Hébergement de l'agent Foundry** (compute conteneur) | `0,0994 $/vCPU-h` + `0,0118 $/GiB-h` (pour 1 vCPU / 2 GiB) | **~22 $/mois** (8 h × 22 j ouvrés) ; **~90 $/mois** si actif 24/7 |
| **Modèle LLM** (ex. `gpt-4.1-mini` en déploiement standard) | Au million de jetons (entrée + sortie) | **~15 à 25 $/mois** (~30 M jetons/mois) |
| **Azure Container Registry (Basic)** | Forfait fixe | **~5 $/mois** |
| **Log Analytics + Application Insights** | 5 GiB/mois inclus ; plafonner à 1 GiB/jour en garde-fou | **0 à 10 $/mois** |
| **Azure AI Search** (si indexation documentaire complémentaire à Work IQ) | Niveau `Free` (50 Mo) ou `Basic` (si indexeur SharePoint / volume) | **0 $** (`Free`) ; **~75 $/mois** (`Basic`) |
| **Application Insights / Key Vault** (secrets) | À l'opération | **< 1 $/mois** |

### Poste B — Surcoûts du mode entreprise isolé (VNet + accès public coupé)

À ajouter au socle minimal lorsque le client exige une isolation réseau complète `[PROUVÉ]` (POC `docs/securite/couts.md`, `docs/securite/connectivite.md`, checkpoint 190) :

| Option d'architecture | Ordre de grandeur mensuel | Remarque |
| --- | --- | --- |
| **Private Endpoints** (Foundry, Key Vault, ACR, AI Search…) | **~7 à 8 $/mois** par endpoint | Prévoir 3 à 5 endpoints selon le périmètre |
| **Zones DNS privées + trafic VNet peering** | **~1 à 2 $/zone** + **< 5 $/mois** | Généralement mutualisés avec le hub client |
| **ACR Premium** (requis pour Private Endpoint ACR) | **~50 $/mois** | Remplace ACR Basic |
| **Azure Container Apps** (serveur MCP métier / pont `/workiq/login`) | À la seconde active (consommation) | Faible en pilote, variable selon trafic |
| **Azure Firewall** (filtrage FQDN sortant) | **Mutualisé (hub existant)** ; ou **~0,55 $/h (~400 $/mois)** si dédié pour un test isolé | Ne **jamais** laisser un pare-feu de test dédié tourner inutilement `[PROUVÉ]` (checkpoint 190) |
| **Azure API Management** (optionnel, si gouvernance API exigée) | Dev `~48 $`, Basic v2 `~150 $`, Standard v2 `~700 $`, Premium v2 `~2 800 $/mois` | Non indispensable si l'agent appelle directement ACA MCP interne |

### Poste C — Copilot Credits M365 (Work IQ)

- **Indépendant de la facture Azure Foundry** (imputé sur les packs prépayés M365 puis, en cas de dépassement, sur l'abonnement Azure PAYG rattaché à la *spending policy*).
- **Facteurs de variabilité** :
  1. Proportion de requêtes `ask` / `retrieve` (coût **variable** selon complexité et corpus) vs `fetch` (`0,1` crédit fixe) ;
  2. Nombre d'utilisateurs actifs dans les groupes couverts par la politique ;
  3. Fréquence des relances / conversations multi-tours et présence éventuelle d'autres services IA gouvernés sur la même politique (`cowork`, `sharePointCopilot`, etc.).
- **Règle de dimensionnement** : chiffrer un budget **plafond** en pilote via une `selectedGroupsSpendingPolicy` dédiée, puis recalibrer après 2 à 4 semaines d'usage réel à partir des rapports `usageReports` (une fois la latence absorbée) `[DÉDUIT]` (vérification par export quotidien `/beta/copilot/costManagement/usageReports`).

## Leviers simples d'optimisation des coûts

1. **Ne pas doubler Work IQ et AI Search inutilement** : si Work IQ couvre déjà la base documentaire SharePoint avec respect natif des ACL, éviter un niveau AI Search `Basic` (~75 $/mois) sauf besoin d'index spécifique hors M365 `[DÉDUIT]` (à valider sur la qualité des réponses `ask` vs index dédié).
2. **Arrêter les ressources hors heures ouvrées en phase POC** (agent hébergé, environnement de test pare-feu) : divise le compute d'hébergement par ~4 (~22 $ vs ~90 $/mois) `[PROUVÉ]` (POC `docs/securite/couts.md`).
3. **Borner la télémétrie** : quota quotidien sur Log Analytics (`1 GiB/jour`) et zéro journalisation de corps d'e-mails ou de documents complets `[PROUVÉ]` (POC `docs/securite/couts.md`).
4. **Choisir le modèle adapté à chaque tâche** : utiliser un modèle compact (`gpt-4.1-mini` ou équivalent) pour l'orchestration et le formatage, et réserver les appels Work IQ `ask` aux vraies questions documentaires M365 `[PROUVÉ]`.
