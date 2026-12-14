# Copilot Credits, spending policies et portées prouvées

Depuis la disponibilité générale de Work IQ (juin 2026), l'accès aux API Work IQ (MCP, REST, A2A) est facturé à l'usage en **Copilot Credits** — la monnaie commune aux expériences IA Microsoft 365 et Copilot Studio — sans licence ni SKU Work IQ par utilisateur `[DOCUMENTÉ]` (https://www.microsoft.com/en-us/licensing/news/work-iq-general-availability, vérifié 2026-12).

## Consommation Work IQ vs licences Microsoft 365 Copilot

- **Voie Work IQ API (MCP / REST / A2A)** : exige la **facturation basée sur l'usage en Copilot Credits** (et une spending policy couvrant `workIQ`), pas une licence de connecteur `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/work-iq, vérifié 2026-12).
- **Voie connecteurs M365 tiers / classiques** : peut exiger une licence Microsoft 365 Copilot par utilisateur selon le connecteur `[DOCUMENTÉ]` (vérifié 2026-12).
- **Ordre d'imputation des crédits** : une spending policy consomme **toujours les crédits prépayés en premier** (capacity packs ou *Copilot Credit Pre-purchase Plan* P3), puis bascule sur la facturation Azure **pay-as-you-go** (PAYG) si rattachée à un abonnement Azure `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/copilot/implement/usage-based-billing-manage-copilot-credits, vérifié 2026-12).
- **Imputation départementale** : un Global Admin ou Billing Admin peut associer une méthode de facturation ou un abonnement Azure différent à chaque spending policy `[DOCUMENTÉ]` (vérifié 2026-12).
- **Cas particulier Foundry Autopilot vs Routines** : la facturation PAYG Copilot Credits ne remplace pas un siège *Frontier* si le scénario utilise Foundry Autopilot ; les *Foundry Routines* fonctionnent sans siège Frontier `[PROUVÉ]` (checkpoints 64–65).

## Barème de consommation Work IQ par famille d'appel

| Famille d'API Work IQ | Outils / protocoles correspondants | Consommation en Copilot Credits | Niveau de certitude |
| --- | --- | --- | --- |
| **Work IQ Chat API** | MCP `ask`, REST `/chat`, A2A `SendMessage` | **Variable** (selon complexité : léger / moyen / lourd) | `[DOCUMENTÉ]` (microsoft.com/licensing/news/work-iq-general-availability, vérifié 2026-12) |
| **Work IQ Context API** | MCP `retrieve` (recherche sémantique RAG) | **Variable** | `[DOCUMENTÉ]` pour Context API ; `[DÉDUIT]` pour l'affectation exacte de `retrieve` (à confirmer dans les rapports `usageReports` du tenant) |
| **Work IQ Tool API** | Lectures directes (`fetch`, `fetch_blob`, `call_function`, `search_paths`, `get_schema`, `list_agents`) et écritures (`create_entity`, `update_entity`, `delete_entity`, `do_action`) | **Fixe : 0,1 Copilot Credit / appel** | `[DOCUMENTÉ]` pour Tool API ; `[DÉDUIT]` pour le mapping outil par outil (à vérifier dans `usageReports`) |

## Portée prouvée des spending policies (API Graph + console)

Les tests directs sur l'API Graph `/beta/copilot/costManagement/spendingPolicies` (14 appels vérifiés sur tenant réel) et dans **M365 Admin Center → Copilot → Cost Management** prouvent les limites exactes de granularité `[PROUVÉ]` (labo Work IQ `billing_results.json`) :

| Cible testée | Résultat observé | Message exact / détail |
| --- | --- | --- |
| **Tout le tenant** (`allUsersSpendingPolicy`) | ✅ Supporté | Politique par défaut du tenant (`unlimited` ou plafonnée) |
| **Groupe de sécurité Entra** (`selectedGroupsSpendingPolicy`) | ✅ HTTP 204 | Affectation via `assignedGroups/$ref` vers `/groups/{id}` |
| **Groupe Microsoft 365** (`selectedGroupsSpendingPolicy`) | ✅ HTTP 204 | Également accepté comme groupe cible |
| **Utilisateur individuel** (`selectedUsersSpendingPolicy` ou `/users/{id}`) | ❌ HTTP 400 / 404 | `Invalid OData type specified` ; `The request is malformed or incorrect.` ; `assignedGroupNotFound`. Contournement documenté : placer l'utilisateur dans un groupe de sécurité `[DOCUMENTÉ]` |
| **Agent Foundry / App registration / Service principal** | ❌ HTTP 400 | `selectedAgents` / `selectedApplications` / `selectedServicePrincipals` → `Invalid OData type specified` ; affectation SP/App → `This API is not supported for AAD accounts (no addressUrl for Microsoft.AIFinOps,False).` |
| **Service `workIQ` filtré par app** (`workIQ:<appId>`, `agent:<nom>`) | ❌ HTTP 400 | `invalidService` : `... is not a recognized governable AI service.` |
| **Console : onglet « Resources »** | ❌ Non applicable à Foundry | Grisé à l'édition d'une politique existante ; à la création, la recherche répond *« No agents or services were found in your organization »* (réservé aux agents Copilot Studio / environnements Power Platform) |

### Services gouvernables observés sur le tenant (`serviceId`)

Liste constatée sur une politique réelle : `cowork`, `workIQ`, `opal`, `teamsInterpreter`, `managedApps`, `teamsPhoneAgent`, `intelligentCallDelegation`, `sharePointCopilot`, `oneDriveCopilot` `[PROUVÉ]` (labo Work IQ `billing_results.json`).

## Plafonds, préséance et comportement à la limite

### Plafonds en Copilot Credits

- Les limites sont exprimées **exclusivement en crédits** (`unit: "copilotCredit"`), jamais en euros ou en dollars :
  - `periodLimit` : plafond mensuel global de la politique ;
  - `perUserLimit` : plafond mensuel par utilisateur (optionnel).
- **Écart console vs API** : la console M365 recommande / impose un minimum (ex. **2 000 crédits / utilisateur / mois**) `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/copilot/implement/usage-based-billing-manage-copilot-credits, vérifié 2026-12), tandis que l'API Graph beta a accepté la création d'une politique avec `perUserLimit = 1` (HTTP 201) `[PROUVÉ]` (labo Work IQ).

### Règle de préséance quand un utilisateur appartient à plusieurs politiques

Si un utilisateur est couvert par plusieurs spending policies pour le même service (`workIQ`), **une seule politique complète lui est attribuée**, dans l'ordre suivant `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/copilot/implement/usage-based-billing-manage-copilot-credits, vérifié 2026-12) :
1. **Plafond par utilisateur (`perUserLimit`) le plus élevé** (une politique sans limite par utilisateur utilise son plafond global, donc `unlimited` vaut l'infini) ;
2. En cas d'égalité, **plafond global (`periodLimit`) le plus élevé** ;
3. En cas d'égalité, **politique la plus récemment créée**.

> **Conséquence critique pour un pilote** : tant qu'une politique « Tous les utilisateurs » sans plafond couvre `workIQ`, **aucune politique de groupe plafonnée ne s'appliquera**. Pour isoler financièrement un pilote Work IQ : créer un groupe de sécurité dédié + une `selectedGroupsSpendingPolicy` plafonnée, et retirer `workIQ` de toute politique globale plus permissive `[PROUVÉ]` (labo Work IQ).

### Mouvements de groupe et atteinte du plafond

- **Changement de groupe en cours de mois** : la consommation déjà effectuée suit l'utilisateur (zéro remise à zéro en changeant de groupe ou en supprimant la politique) `[DOCUMENTÉ]` (vérifié 2026-12).
- **Atteinte de la limite** : l'utilisateur perd l'accès au service pour le reste du mois calendaire (remise à zéro le 1er du mois à 00:00 UTC) et ne bascule pas automatiquement sur une autre politique ; il peut soumettre une demande de crédits (`creditRequests`), approuvable par un Global Admin, Billing Admin ou AI Admin `[DOCUMENTÉ]` (vérifié 2026-12). Le code HTTP exact côté Work IQ (attendu `403`) reste à confirmer en direct sur un groupe isolé.

### Points d'entrée Graph pour le diagnostic FinOps (`/beta/copilot/costManagement`)

Rôles requis : *Global Admin* ou *Billing Admin* pour créer des politiques en délégué ; *AI Admin* / *FinOps Reader* / *Global Reader* pour le suivi et le diagnostic `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/api/admin-settings/cost-management/overview, vérifié 2026-12) :
- `GET /tenantCreditBalance` : solde instantané par méthode de facturation ;
- `GET /spendingPolicies` : liste des politiques, limites et services couverts ;
- `GET /userBalances/{oid}/serviceBalances/workIQ` : politique retenue pour l'utilisateur, crédit consommé, `usageAsOfDateTime`, `isConsumptionAllowed` et `accessDecisionReason` ;
- `GET /usageReports/...` : ventilation quotidienne par utilisateur, groupe de sécurité, service, et mensuelle par classe de financement (prépayé, PAYG, dépassement non facturé).
