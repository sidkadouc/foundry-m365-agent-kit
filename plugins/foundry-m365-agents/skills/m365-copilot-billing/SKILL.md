---
name: m365-copilot-billing
description: "Qualifier, gouverner et estimer la facturation Copilot Credits (usage-based billing, spending policies, billing policy, PAYG, prépayé P3/capacity packs), la consommation Work IQ (Tool/Context/Chat API), les plafonds par groupe Entra, la latence de remontée de consommation et le modèle de coût combiné Azure Foundry + M365 avant un POC ou un pilote client."
---

# Facturation Microsoft 365 Copilot Credits et gouvernance des coûts (Work IQ + Foundry)

## Quand utiliser ce skill

Utiliser ce skill avant tout POC, pilote ou passage en production impliquant :
- **Work IQ API** (MCP, REST ou A2A) et sa facturation à l'usage en **Copilot Credits** (prépayé P3 / capacity packs et pay-as-you-go Azure) ;
- la mise en place de **spending policies** par groupe Entra pour isoler et plafonner un pilote sans surprise budgétaire ;
- le suivi de consommation via **M365 Admin Center → Copilot → Cost Management** ou l'API Graph `/beta/copilot/costManagement` ;
- le chiffrage combiné des **deux factures** (Copilot Credits M365 + infrastructure Azure Foundry / compute / LLM / AI Search / VNet).

Pour les aspects techniques Work IQ (protocoles, OAuth, permissions, Agent 365 Calendar/Mail), voir le skill `workiq-integration`.

## Règles d'or

1. **Work IQ est facturé en Copilot Credits à l'usage** — pas par SKU séparé ni licence par utilisateur ; il puise d'abord dans les crédits prépayés (capacity packs / P3), puis bascule en pay-as-you-go Azure `[DOCUMENTÉ]` (https://www.microsoft.com/en-us/licensing/news/work-iq-general-availability ; https://learn.microsoft.com/en-us/copilot/implement/usage-based-billing-manage-copilot-credits, vérifié 2026-12).
2. **C'est toujours l'utilisateur appelant qui consomme**, jamais l'application Entra ni l'agent Foundry `[PROUVÉ]` (labo Work IQ `billing_results.json`).
3. **Portée réelle des spending policies Work IQ : tout le tenant ou groupes Entra uniquement.** Il est **impossible** de plafonner Work IQ par agent Foundry, par app registration ou directement par utilisateur isolé `[PROUVÉ]` (labo Work IQ `billing_results.json`).
4. **Règle de préséance : la politique la plus permissive gagne.** Une politique globale « Tous les utilisateurs » sans limite annule tout plafond posé sur un groupe pilote `[PROUVÉ]` (labo Work IQ) `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/copilot/implement/usage-based-billing-manage-copilot-credits, vérifié 2026-12).
5. **Plafonds en crédits, pas en devise, et non temps réel.** Les limites s'expriment en *Copilot Credits* et la remontée de consommation observée présente un retard de **~4 jours** : prévoir des alertes préventives et une marge de dépassement `[PROUVÉ]` (labo Work IQ `billing_results.json`).
6. **Toujours budgéter les deux factures séparément** : (a) **Copilot Credits M365** (Work IQ / Copilot Studio) et (b) **consommation Azure** (hébergement Foundry, jetons LLM, ACR, observabilité, AI Search, optionnellement réseau privé VNet / pare-feu) `[PROUVÉ]` (POC `docs/securite/couts.md`).

## Repères de coûts rapides

| Poste | Unité / modèle | Ordre de grandeur | Certitude |
| --- | --- | --- | --- |
| Work IQ **Tool API** (`fetch`, écritures) | Fixe par appel | **0,1 Copilot Credit / appel** | `[DOCUMENTÉ]` `[DÉDUIT]` |
| Work IQ **Chat / Context API** (`ask`, `retrieve`, REST, A2A) | Variable par requête | Dépend de la complexité (à mesurer en pilote) | `[DOCUMENTÉ]` |
| **Socle Azure minimal** (POC public, heures ouvrées) | Compute Foundry + LLM + ACR + logs | **~40 à 60 $/mois** (agent 24/7 : +~68 $/mois) | `[PROUVÉ]` (POC `couts.md`) |
| **Options entreprise VNet** | Private Endpoints + ACR Premium + pare-feu hub | +~80 à 120 $/mois (hors APIM et hors pare-feu dédié ~0,55 $/h) | `[PROUVÉ]` (POC `couts.md`, ckpt 190) |

## Procédure de cadrage FinOps en étapes

1. **Vérifier le prérequis commercial du tenant** : activer la facturation basée sur l'usage dans **M365 Admin Center → Copilot → Cost Management** (crédits prépayés P3/capacity packs et/ou abonnement Azure PAYG) et vérifier la présence du service `workIQ` dans la politique applicable `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/copilot/plan/usage-based-billing-overview-copilot-credits, vérifié 2026-12).
2. **Concevoir l'isolation par groupe Entra (si budget dédié requis)** :
   - Créer un groupe de sécurité Entra pour les utilisateurs pilotes ;
   - Associer une *spending policy* de type `selectedGroupsSpendingPolicy` incluant uniquement `workIQ` ;
   - **Vérifier qu'aucune politique « Tous les utilisateurs » plus permissive ne couvre `workIQ`** `[PROUVÉ]` (labo Work IQ).
3. **Convertir le budget monétaire en Copilot Credits** : traduire le plafond mensuel souhaité (€/$) en crédits selon le tarif contractuel du client, fixer `periodLimit` (global) et `perUserLimit` (par personne), puis configurer les seuils d'alerte e-mail (administrateurs à 50 %/80 % + notifications utilisateurs) `[PROUVÉ]` `[DOCUMENTÉ]`.
4. **Désactiver « Auto-apply new services » sur les politiques ciblées** afin d'éviter que de futurs services Copilot n'entament le quota du pilote sans validation FinOps `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/copilot/implement/usage-based-billing-manage-copilot-credits, vérifié 2026-12).
5. **Chiffrer le socle Azure et planifier la revue de mi-pilote (S+2 à S+4)** : additionner le socle Azure (phase minimale vs VNet) et croiser les exports Azure Cost Management avec `/beta/copilot/costManagement/usageReports` une fois la latence de consolidation passée `[PROUVÉ]` (POC `docs/securite/couts.md`, labo Work IQ).

## Pièges essentiels

- L'option console « Resources » d'une spending policy ne liste **ni** les agents Foundry **ni** les app registrations (réservée aux agents Copilot Studio / environnements Power Platform) `[PROUVÉ]` (labo Work IQ).
- La console impose un plancher (ex. 2 000 crédits/utilisateur/mois) alors que l'API Graph beta accepte `perUserLimit = 1` — arbitrer avec l'équipe FinOps et les recommandations produit `[PROUVÉ]` (labo Work IQ) `[DOCUMENTÉ]` (vérifié 2026-12).
- Changer un utilisateur de groupe Entra en cours de mois **ne remet pas à zéro** sa consommation du mois : son historique est reporté sur la nouvelle politique `[DOCUMENTÉ]` (vérifié 2026-12).
- La facturation PAYG en Copilot Credits **ne remplace pas** une licence Frontier si le projet envisage des fonctionnalités qui l'exigent (ex. Foundry Autopilot) ; les Foundry Routines fonctionnent sans Frontier `[PROUVÉ]` (checkpoints 64–65).
- L'API Cost Management Graph retourne des **crédits uniquement**, jamais de prix en devise, de facture ni de prévision d'achat `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/api/admin-settings/cost-management/overview, vérifié 2026-12).
- En POC Azure, oublier le coût permanent d'un **Azure Firewall dédié** (~0,55 $/h si créé pour un banc de test) ou d'un agent hébergé laissé actif 24/7 (~90 $/mois au lieu de ~22 $/mois en heures ouvrées) fausse le budget `[PROUVÉ]` (POC `docs/securite/couts.md`, checkpoint 190).

## Dépannage rapide

| Symptôme | Cause | Action |
| --- | --- | --- |
| Le plafond du groupe pilote n'est pas appliqué | Politique « Tous les utilisateurs » illimitée ou plafond supérieur active sur `workIQ` | Retirer `workIQ` de la politique globale ou abaisser son plafond sous celui du groupe |
| `400 Invalid OData type specified` à la création Graph | Type `selectedAgents`, `selectedUsers` ou `selectedApplications` passé à l'API | Utiliser `selectedGroupsSpendingPolicy` et y affecter un groupe Entra (Sécurité ou M365) |
| `400 … is not a recognized governable AI service` | Tentative de cibler `workIQ:<appId>` ou `agent:<nom>` | Utiliser le `serviceId` exact `workIQ` (seul identifiant Work IQ accepté) |
| La conso reste figée à 0 ou à une ancienne date après des tests | Latence asynchrone du reporting (`usageAsOfDateTime` en retard de plusieurs jours) | Attendre la consolidation ; vérifier `usageAsOfDateTime` sur `userBalances` et les rapports quotidiens |
| Utilisateur bloqué (HTTP 403) en cours de mois | Plafond de crédits de la politique atteint | Diagnostiquer `userBalances/{oid}/serviceBalances/workIQ` ; traiter une `creditRequest` ou ajuster le plafond |

## Références détaillées

- [Copilot Credits, spending policies et portées prouvées](references/copilot-credits-and-policies.md)
- [Latence de consommation et modèle de coûts combiné (Work IQ + Azure Foundry)](references/consumption-latency-and-cost-model.md)
- [Checklist de qualification client (avant POC et avant pilote)](references/client-qualification-checklist.md)

## Ce qui reste à qualifier

- **Comportement exact au franchissement du plafond Work IQ en direct** : le labo n'a pas pu déclencher le blocage réel (politique globale illimitée + latence de ~4 jours) ; la coupure jusqu'au 1er du mois et le code HTTP 403 restent `[DOCUMENTÉ]` à confirmer sur un groupe isolé.
- **Consommation réelle en crédits des requêtes `ask` et `retrieve`** selon le volume documentaire du client : les appels directs coûtent `0,1` crédit fixe (`Tool API`), mais `ask` et `retrieve` sont **variables** — mesurer sur un échantillon de 100 questions métier réelles pendant le pilote.
- **Barème contractuel exact** du client (prix unitaire du Copilot Credit en MCA/EA, packs P3 existants, remises Azure).

## Sources

- Labo Work IQ sur tenant réel (2026-12-07) : 14 tests API Graph `/beta/copilot/costManagement` (`billing_results.json`) et vérifications console M365 Admin Center.
- POC assistant métier Foundry/Teams (`docs/securite/couts.md`, checkpoints 64–65, 190).
- Microsoft Learn & Licensing (vérifié 2026-12) : [Work IQ GA & Copilot Credits](https://www.microsoft.com/en-us/licensing/news/work-iq-general-availability), [Usage-based billing overview](https://learn.microsoft.com/en-us/copilot/plan/usage-based-billing-overview-copilot-credits), [Manage spending policies](https://learn.microsoft.com/en-us/copilot/implement/usage-based-billing-manage-copilot-credits), [Cost Management Graph API overview](https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/api/admin-settings/cost-management/overview), [Foundry Work IQ prerequisites](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/work-iq).
