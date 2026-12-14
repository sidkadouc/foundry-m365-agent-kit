# Checklist de qualification client (avant POC et avant pilote)

Utiliser cette liste lors de l'atelier de cadrage avec les équipes **M365 Admin**, **Entra / Sécurité**, **Azure / Réseau** et **FinOps** avant d'activer Work IQ ou de dimensionner un pilote. Chaque question évite un blocage découvert trop tard en déploiement.

## 1. Licences et modèle commercial M365

- [ ] **Usage-based billing Copilot Credits** : la facturation basée sur l'usage est-elle déjà activée dans **M365 Admin Center → Copilot → Cost Management** ? Qui détient le rôle *Global Admin* ou *Billing Admin* pour l'activer si nécessaire ? `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/copilot/plan/usage-based-billing-overview-copilot-credits, vérifié 2026-12)
- [ ] **Mode de financement retenu** : le tenant dispose-t-il de crédits prépayés (*Copilot Credit Pre-purchase Plan* P3 ou *capacity packs*), d'un abonnement Azure PAYG dédié, ou d'une combinaison prépayé + PAYG ? `[DOCUMENTÉ]` (vérifié 2026-12)
- [ ] **Prix unitaire contractuel** : quel est le tarif contractuel du Copilot Credit dans le contrat du client (MCA / EA) afin de convertir tout budget en €/$ vers un plafond en **crédits** ? `[PROUVÉ]` (labo Work IQ — API et console en crédits uniquement)
- [ ] **Licences annexes** : le scénario repose-t-il uniquement sur Work IQ API (facturé en Copilot Credits, sans licence Work IQ séparée) ou aussi sur des connecteurs M365 / fonctionnalités exigeant une licence **Microsoft 365 Copilot** ou **Frontier** (ex. Foundry Autopilot) ? `[DOCUMENTÉ]` `[PROUVÉ]` (checkpoint 64)

## 2. Politiques de dépenses (*Spending Policies*) et isolation budgétaire

- [ ] **Existence d'une politique « Tous les utilisateurs »** : existe-t-il aujourd'hui une `allUsersSpendingPolicy` couvrant `workIQ` (en illimité ou avec un plafond élevé) ? *Rappel : la politique la plus permissive l'emporte toujours sur une politique de groupe* `[PROUVÉ]` (labo Work IQ) `[DOCUMENTÉ]` (vérifié 2026-12).
- [ ] **Groupe Entra pilote** : quel groupe de sécurité Entra (ou groupe M365) délimite les utilisateurs autorisés à consommer Work IQ pour le POC / pilote ? *Rappel : pas de ciblage par agent Foundry, ni par app registration, ni par utilisateur isolé hors groupe* `[PROUVÉ]` (labo Work IQ `billing_results.json`).
- [ ] **Cohabitation avec d'autres services IA** : la politique pilote doit-elle gouverner **uniquement `workIQ`** ou d'autres services (`cowork`, `sharePointCopilot`, etc.) ? Confirmer la **désactivation de `Auto-apply new services`** sur la politique dédiée `[DOCUMENTÉ]` (vérifié 2026-12).
- [ ] **Plafonds et alertes** : quels plafonds mensuels fixer en crédits (`periodLimit` global et `perUserLimit` par personne, en tenant compte du plancher console recommandé de 2 000 crédits/utilisateur) ? Qui reçoit les alertes e-mail (ex. 50 % et 80 %) et qui traite les `creditRequests` (*AI Admin*, *Billing Admin* ou *Global Admin*) ? `[DOCUMENTÉ]` (vérifié 2026-12)
- [ ] **Acceptation du décalage de comptage** : l'équipe FinOps a-t-elle validé que la remontée de consommation n'est **pas temps réel** (~4 jours observés en labo) et qu'une marge de dépassement (*overage*) doit être anticipée ? `[PROUVÉ]` (labo Work IQ `billing_results.json`)

## 3. Sécurité, gouvernance Work IQ et prérequis tenant

- [ ] **Provisionnement Work IQ** : un *Global Admin* (via PIM) peut-il créer le principal de service Work IQ (`az ad sp create --id <workiq-app-id>`) et accorder le consentement admin sur `WorkIQAgent.Ask` ? `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/work-iq/enable-work-iq, vérifié 2026-12)
- [ ] **Politique d'écriture Work IQ** : l'organisation confirme-t-elle le maintien de **Allow write actions = Disabled** (lecture seule) sur Work IQ MCP ? Si des invitations Outlook ou e-mails sont attendus, valide-t-elle le recours aux serveurs MCP Agent 365 (`McpServers.Calendar.All` / `McpServers.Mail.All`) ou à de simples brouillons/liens Outlook ? `[PROUVÉ]` (labo Work IQ, POC `setup_workiq.py`)
- [ ] **Frontière de conformité et résidence** : le client a-t-il validé le flux de données entre le projet Azure Foundry (région Azure) et Microsoft 365 / Work IQ (rappelé dans l'avertissement Learn sur la frontière de conformité Azure) ? `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/work-iq, vérifié 2026-12)
- [ ] **Topologie multi-tenant** : tous les utilisateurs pilotes appartiennent-ils au même tenant Entra que l'application ? Sinon (organisation parent/filiale), prévoir une app `AzureADMultipleOrgs` et une connexion sur le tenant d'origine `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/work-iq/api-overview, vérifié 2026-12).

## 4. Infrastructure Azure, réseau et pilotage FinOps

- [ ] **Mode de déploiement** : phase 1 publique (~40–60 $/mois Azure hors crédits) ou mode entreprise isolé VNet dès le pilote (Private Endpoints, ACR Premium, pare-feu hub mutualisé, mode direct PKCE obligatoire pour Work IQ) ? `[PROUVÉ]` (POC `docs/securite/couts.md`, `docs/securite/connectivite.md`)
- [ ] **Plage d'utilisation** : l'agent hébergé tourne-t-il uniquement en heures ouvrées ou 24/7 (facteur ~4 sur le compute d'hébergement) ? `[PROUVÉ]` (POC `docs/securite/couts.md`)
- [ ] **Imputation et étiquetage** : quel abonnement Azure et quels tags FinOps (`project`, `environment`, `cost-center`) portent (1) le projet Foundry et (2) l'instrument PAYG de la spending policy ? `[DÉDUIT]` (à aligner avec la politique d'étiquetage Azure du client)
- [ ] **Revue de mi-pilote (S+2 à S+4)** : qui extrait les rapports Graph `/beta/copilot/costManagement/usageReports` (rôle *Global Reader* / *FinOps* / *AI Admin* + `CopilotCostManagement.Read.All` ou permission granulaire) et les rapproche des coûts Azure pour établir le coût réel par utilisateur actif et par requête ? `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/microsoft-365/copilot/extensibility/api/admin-settings/cost-management/overview, vérifié 2026-12)

## 5. Matrice des décisions à acter avant le feu vert

| Décision | Propriétaire côté client | Critère de validation (« Go ») |
| --- | --- | --- |
| Activation `usage-based billing` + rattachement P3 / PAYG | Global Admin / Billing Admin | `GET /beta/copilot/costManagement/tenantCreditBalance` retourne un solde / instrument actif `[DOCUMENTÉ]` |
| Isolation budgétaire du pilote Work IQ | AI Admin + Entra Admin | Groupe Entra pilote créé, `selectedGroupsSpendingPolicy` créée avec `workIQ` seul, `Auto-apply new services = Off`, et `workIQ` retiré de toute `allUsersSpendingPolicy` illimitée `[PROUVÉ]` |
| Plafonds en crédits et alertes | FinOps + Sponsor métier | Budget €/mois converti en `periodLimit` + `perUserLimit` (crédits), destinataires d'alertes configurés (50 % / 80 %), marge prévue pour le retard de ~4 jours `[PROUVÉ]` |
| Provisionnement Work IQ & politique lecture seule | Global Admin (PIM) + Sécurité | Principal de service Work IQ provisionné, consentement admin `WorkIQAgent.Ask` accordé, `Allow write actions = Disabled` vérifié `[PROUVÉ]` |
| Budget Azure (POC public vs entreprise VNet) | Cloud Architect + FinOps | Mode réseau choisi, plafond Log Analytics `1 GiB/jour`, politique d'arrêt hors heures ouvrées (et destruction de tout pare-feu de test dédié) `[PROUVÉ]` |

## 6. Données minimales à mesurer pendant le pilote

Pour bâtir le business case de généralisation après 2 à 4 semaines d'usage réel (après absorption de la latence de reporting) `[DÉDUIT]` (à collecter via Cost Management + Azure Cost Management) :

1. **Nombre d'utilisateurs actifs hebdomadaires** dans le groupe Entra pilote et distribution de la consommation par utilisateur (médiane vs p95).
2. **Ratio d'appels** `fetch` (`0,1` crédit fixe) vs `ask` / `retrieve` (crédits variables) et coût moyen constaté d'une conversation métier complète.
3. **Coût Azure consolidé** sur la période (compute Foundry, jetons LLM, réseau privé éventuel) rapporté au nombre de tâches métier traitées.
4. **Incidents de plafond ou demandes de crédits** (`creditRequests`) afin d'ajuster `perUserLimit` avant l'élargissement à d'autres départements.
