# Network Security Perimeter (NSP), exposition M365/Teams et arbitrage APIM

## 1. Stockage Blob derrière un Network Security Perimeter (NSP)

Dans de nombreuses souscriptions d'entreprise (et environnements de démonstration soumis à Azure Policy), une stratégie interdit `publicNetworkAccess: Enabled` sur les comptes de stockage, même lorsque le projet tourne hors VNet privé (`[PROUVÉ]`).

### Quand utiliser NSP vs Private Endpoint

| Mode de déploiement | Configuration Storage Account | Mécanisme réseau | Statut |
| --- | --- | --- | --- |
| **Public / démo sous Policy stricte** | `publicNetworkAccess: 'SecuredByPerimeter'`, `allowSharedKeyAccess: false` | Association à un **Network Security Perimeter** (`Microsoft.Network/networkSecurityPerimeters@2024-07-01`) en mode `accessMode: Enforced`, avec règle entrante autorisant les identités managées de la souscription (`subscriptions: [{ id: subscription().id }]`) | `[PROUVÉ]` / `[DOCUMENTÉ]` [NSP for Azure Storage](https://learn.microsoft.com/en-us/azure/storage/common/storage-network-security-perimeter) (oct. 2026) |
| **Entreprise isolé (VNet)** | `publicNetworkAccess: 'Disabled'`, `allowSharedKeyAccess: false` | **Private Endpoint** `blob` dans `snet-pe` + zone DNS privée `privatelink.` + `blob.core.windows.net` | `[PROUVÉ]` |

### Points d'attention NSP (`[DOCUMENTÉ]` oct. 2026 & `[PROUVÉ]`)

- En mode **`Enforced`**, les règles du périmètre **outrepassent** le pare-feu natif du compte de stockage et désactivent les exceptions implicites « trusted Microsoft services » : chaque source (souscription, préfixe IP, ressource membre du périmètre) doit être autorisée explicitement (`[DOCUMENTÉ]`).
- Le NSP n'affecte jamais le trafic transitant par un Private Endpoint (`[DOCUMENTÉ]`).
- Toujours coupler le NSP avec **Managed Identity + RBAC minimal** (`Storage Blob Data Contributor` au niveau du conteneur uniquement, `allowSharedKeyAccess: false`) (`[PROUVÉ]`).
- Un NSP peut également protéger Key Vault selon la même logique en mode hors VNet (`[DOCUMENTÉ]`).

## 2. Exposition Teams / Microsoft 365 depuis un Foundry privé (`enable_m365_public_endpoint`)

Microsoft 365 et Teams **ne supportent pas Private Link** pour appeler les endpoints d'agents : le canal Microsoft 365 doit joindre la route Activity sur Internet (`[DOCUMENTÉ]` [Publish agents to Microsoft 365 and Teams by using the REST API](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/publish-copilot-virtual-network), déc. 2026).

### Comment fonctionne `enable_m365_public_endpoint`

Sur un projet Foundry dont le compte conserve `publicNetworkAccess: Disabled`, activer `enable_m365_public_endpoint: true` dans la configuration du protocole Activity crée une **exception réseau strictement bornée** (`[DOCUMENTÉ]` / `[PROUVÉ]`) :

```json
{
  "agent_endpoint": {
    "protocol_configuration": {
      "responses": {},
      "activity": {
        "enable_m365_public_endpoint": true
      }
    }
  }
}
```

Garanties vérifiées (`[DOCUMENTÉ]` déc. 2026 & `[PROUVÉ]`) :
1. **Périmètre strict** : seule la route du protocole **Activity** devient joignable depuis Internet. Les APIs de gestion d'agent, `responses`, `invocations`, `A2A`, `MCP` et les autres APIs du projet restent **100 % privées**.
2. **Filtrage IP géré par Foundry** : toute requête issue d'une IP publique hors plages Azure Bot Service / Microsoft 365 est rejetée avant d'atteindre l'agent.
3. **Authentification et autorisation intactes** : une requête depuis une plage autorisée doit toujours passer la validation de jeton Bot Service / Entra ainsi que les contrôles `BotServiceTenant` / `BotServiceRbac`.
4. **Aucun ingress public dans votre VNet** : vous n'avez ni à réactiver PNA sur le compte Foundry, ni à ouvrir une IP publique sur le spoke.

### Publication par API REST (le portail ne marche pas en projet privé)

Sur un projet privé, la publication M365 depuis le portail Foundry n'est pas prise en charge (`[DOCUMENTÉ]` / `[PROUVÉ]`). Exécuter les appels depuis le VNet (runner/VPN) ou pendant la fenêtre IP temporaire :
1. `PATCH {project_endpoint}/agents/<nom>?api-version=v1` avec `enable_m365_public_endpoint: true`.
2. `POST .../microsoft365/publish` (ou génération du package Teams `POST .../microsoft365/zip`) puis import dans le centre d'administration Teams (`[DOCUMENTÉ]` / `[PROUVÉ]`).

## 3. Arbitrage API Management (APIM) — Phase 2 (ADR-003 / ADR-005)

Faut-il placer Azure API Management dès la phase 1 ? **Non par défaut**, sauf contrainte de sécurité explicite (`[PROUVÉ]` ADR-003, ADR-005).

| Critère | Sans APIM (Phase 1 recommandée) | Avec APIM (Phase 2 / contrainte entreprise) |
| --- | --- | --- |
| **Exposition Teams / Bot Service** | `enable_m365_public_endpoint: true` sur Foundry | APIM en frontal (`apimBotIngress`) terminant le trafic Bot Service avant de router en privé vers le Private Endpoint Foundry — **requis uniquement si la sécurité interdit toute exception publique sur Foundry** (`[DÉDUIT]` / `[PROUVÉ]` en Bicep) |
| **Appel au système métier sur site** | Passerelle MCP sur ACA dans `snet-aca` → Pare-feu hub → VPN/ExpressRoute → API métier | Passerelle MCP → APIM interne (`snet-apim`) → API métier : utile si l'entreprise impose déjà une passerelle API centrale (mTLS sortant, quotas, journalisation unifiée, gouvernance multi-consommateurs) (`[PROUVÉ]` ADR-003, ADR-004) |
| **Complexité & coût** | Minimale ; zéro sous-réseau/UDR APIM à maintenir | Coût mensuel significatif + sous-réseau dédié `snet-apim` + UDR spécifique gardant `ApiManagement` direct vers Internet (`[DOCUMENTÉ]` / `[PROUVÉ]`) |

### Garde-fous si APIM est retenu devant le système métier (`[PROUVÉ]` ADR-004)

- Valider systématiquement le jeton Entra entrant (`validate-jwt` : issuer, tenant, audience, `appid` autorisé).
- Authentifier APIM vers le backend par **Managed Identity** ou **mTLS** (jamais par clé statique partagée en clair).
- Si le backend métier repose sur une session Web/CSRF (ex. IIS), prévoir une exemption CSRF dédiée aux routes API authentifiées par la passerelle et transmettre un jeu d'en-têtes signés (`X-Gateway-*`) plutôt qu'un identifiant utilisateur non signé (`[PROUVÉ]` ADR-004).
