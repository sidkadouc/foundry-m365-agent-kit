---
name: mcp-business-gateway
description: Concevoir, sécuriser et exploiter une passerelle MCP métier sur Azure Container Apps (ACA) devant un système métier ou ITSM (transport Streamable HTTP JSON-RPC, double preuve d'identité par jeton Entra d'identité d'agent et en-tête utilisateur signé HMAC, validation JWKS, contrôle de rôles et filtrage côté serveur, stockage d'état Azure Blob derrière NSP avec gestion des conflits ETag 409/412, clés d'idempotence et migration bouchon vers API réelle).
---

# Passerelle MCP Métier sur Azure Container Apps (ACA)

Cette compétence fournit l'architecture de référence et les garde-fous éprouvés pour placer une **passerelle MCP sur Azure Container Apps (ACA)** entre vos agents (agent hébergé Microsoft Foundry / Teams, agent déclaratif Microsoft 365 Copilot) et un **système métier** (ITSM, ERP, SIRH, back-office interne).

Pour l'intégration réseau dans un VNet d'entreprise (sous-réseau `snet-aca`, DNS privé ACA, pare-feu hub, NSP stockage), consulter la compétence compagnon `foundry-toolbox-vnet`.

## Légende de certitude

- **`[PROUVÉ]`** : implémenté et validé en déploiement réel, tests unitaires et sondes E2E (`itsm_e2e`).
- **`[DOCUMENTÉ]`** : documentation officielle Microsoft Learn / spécifications MCP (vérifiées en décembre 2026).
- **`[DÉDUIT]`** : conséquence architecturale raisonnée (par ex. montée à plusieurs réplicas ou raccordement d'un backend cible non encore branché).

## Quand choisir une passerelle MCP sur ACA plutôt qu'un appel direct ?

Placer une passerelle MCP dédiée devant le système métier s'impose dès que l'une de ces conditions est vraie (`[PROUVÉ]` ADR-006) :

1. **Deux canaux consomment le même domaine métier** : un agent hébergé Teams/Foundry (appel applicatif par le code) et un agent déclaratif M365 Copilot (MCP App / widget interactif avec jeton délégué utilisateur) partagent un seul contrat d'opérations, filtré par type d'appelant.
2. **Contrôle d'accès et confidentialité non délégables au LLM** : résolution des rôles métier, refus des opérations interdites et suppression des champs internes (notes techniques, résumés internes) appliqués **côté serveur**.
3. **Isolation entre le LLM et les outils métier bruts** : le code de l'agent appelle des outils métier nommés via un client JSON-RPC minimal au lieu d'exposer le serveur MCP brut au modèle.
4. **Migration progressive bouchon → API réelle** : démarrer avec un simulateur en mémoire/in-process pour valider l'expérience utilisateur, puis brancher l'API métier réelle derrière la même interface sans modifier les prompts ni les outils de l'agent.

## Architecture de référence en un coup d'œil

```text
[Agent hébergé Foundry (snet-agent)]
   │  Bearer Entra (identité d'agent / MI)
   │  + X-<Domaine>-User (HMAC-SHA256 sur oid, ts, nonce, méthode, chemin, sha256(body))
   ▼
[Passerelle MCP sur ACA (snet-aca, stateless Streamable HTTP /mcp)]
   ├─ Auth Layer 1 : Validation JWT Entra RS256 (JWKS, aud, iss, tid, scp ou appid)
   ├─ Auth Layer 2 : Middleware ASGI anti-rejeu (skew ±120 s, nonce unique, corps ≤ 256 Kio)
   ├─ Filtrage outils par canal (`list_tools()` : outils agent vs outils Copilot)
   ├─ RBAC métier côté serveur + nettoyage (`sanitize`) en défense en profondeur
   ├─ État & idempotence : Azure Blob (MI + NSP ou PE) avec ETag (`If-Match` / `If-None-Match`)
   ▼
[Adaptateur métier (Protocol)]
   ├─ Phase pilote : MockAdapter in-process (zéro port réseau interne)
   └─ Phase cible  : TargetApiAdapter (HTTPS → pare-feu hub → VPN/ER → API métier réelle)
```

## Décisions structurantes et pièges critiques

| Décision / Piège | Constat réel | Règle à appliquer |
| --- | --- | --- |
| **Client JSON-RPC minimal vs `MCPStreamableHTTPTool`** | `MCPStreamableHTTPTool` expose les outils au LLM, ne signe pas le corps par utilisateur et entre en conflit de dépendances (`mcp>=2.2`) avec FastMCP (`[PROUVÉ]`) | Utiliser un client httpx JSON-RPC dédié (`stateless_http=True`, `json_response=True`) côté code agent |
| **Ne jamais faire confiance à l'agent sur le rôle utilisateur** | Un en-tête `oid` brut ou un rôle envoyé par l'agent est usurpable (`[PROUVÉ]` ADR-002/004) | Exiger **jeton Entra d'identité d'agent + en-tête utilisateur signé HMAC** ; résoudre le rôle côté passerelle uniquement |
| **Validation `audience` dans FastMCP** | `AuthSettings` compare par défaut la ressource à l'URL publique alors que l'audience Entra est `api://<app-id>` (`[PROUVÉ]`) | Désactiver `validate_token_resource` dans `AuthSettings` et valider `aud` explicitement dans le vérificateur JWT |
| **ACA interne et `ingress.external`** | Sur un environnement ACA `internal: true`, `ingress.external: false` bloque le trafic issu d'autres sous-réseaux (`snet-agent`) (`[PROUVÉ]`) | Positionner `ingress.external: true` même sur un environnement ACA interne (reste privé dans le VNet) |
| **Cache anti-rejeu des nonces en mémoire** | Si plusieurs réplicas ACA coexistent, un nonce vu sur le réplica A peut être rejoué sur le réplica B (`[PROUVÉ]` / `[DÉDUIT]`) | Maintenir `maxReplicas: 1` tant que le cache de nonces est en mémoire ; passer sur Redis/store partagé avant tout scale-out |
| **Conflits concurrents sur le stockage (HTTP 409/412)** | Des événements Teams simultanés (`installationUpdate`, `membersAdded`, premier message) provoquent des courses sur `PUT` Blob et des cartes en double (`[PROUVÉ]`) | Utiliser ETag (`If-Match` / `If-None-Match: *`), sérialiser par conversation (`asyncio.Lock`), réessayer sur 409 avec relecture |
| **Rejeu d'une écriture après timeout réseau** | Sans clé d'idempotence, un double-clic ou retry crée des tickets en double (`[PROUVÉ]`) | Exiger `Idempotency-Key` sur chaque création (`set_if_absent` atomique), ne jamais réessayer une écriture une fois partie sur le fil |
| **CORS du widget M365 Copilot** | L'hôte de rendu Copilot dérive son origine du hash SHA-256 du nom d'hôte MCP (`[PROUVÉ]` / `[DOCUMENTÉ]`) | Autoriser uniquement `https://<sha256(mcp_hostname)>.widget-renderer.usercontent.microsoft.com` |

## Parcours de conception et de validation (4 étapes)

### Étape 1 — Définir la table d'opérations et l'adaptateur métier
- Lister une table fermée d'opérations métier nommées (`OPERATIONS`) avec pour chacune : outil MCP, rôles autorisés (`ROLE_OPS`), nature lecture/écriture et champs sensibles à filtrer (`sanitize`).
- Implémenter le `Protocol` d'adaptateur (`role`, `call`, `reset`) d'abord en `MockAdapter` in-process (zéro port réseau exposé).

### Étape 2 — Verrouiller le transport et la double preuve d'identité
- Configurer FastMCP en `stateless_http=True`, `json_response=True`, `enable_dns_rebinding_protection=False` sur `/mcp`, plus une sonde `GET /healthz`.
- Activer `EntraTokenVerifier` (`RS256`, JWKS caché 1 h, `leeway=60 s`, distinction `user` vs `agent` par `scp` et liste blanche `AGENT_APP_IDS`).
- Monter `SignedUserMiddleware` en ASGI devant FastMCP (clé dérivée HMAC par domaine, chaîne canonique avec `sha256(body)`, skew `±120 s`, cache de nonces, plafond 256 Kio → `413`).
- Filtrer `list_tools()` dans `GatewayMCP` selon le type d'appelant.

### Étape 3 — Sécuriser la persistance, la concurrence et l'idempotence
- Configurer le compte de stockage Blob avec `allowSharedKeyAccess: false`, RBAC `Storage Blob Data Contributor` au grain conteneur sur l'identité managée ACA, et protection **NSP (`Enforced` / `SecuredByPerimeter`)** hors VNet ou **Private Endpoint `blob`** en VNet.
- Imposer `If-Match` / `If-None-Match: *` côté Blob, `expectedVersion` sur les mutations métier, et `Idempotency-Key` sur toute création (`409 idempotency_conflict` si payload divergent).
- Sérialiser par conversation (`asyncio.Lock`) côté agent pour éliminer les courses `409` à l'ouverture Teams.

### Étape 4 — Valider par tests de contrat avant et après bascule sur l'API réelle
- Exécuter la suite de contrat (rejets 401/403/409/413, anti-rejeu, `sanitize`, idempotence) sur `MockAdapter`, puis la **même suite** sur `TargetApiAdapter` sans toucher aux prompts ni aux outils de l'agent.
- Valider en environnement déployé via une sonde multi-rôles de bout en bout (type `itsm_e2e`) incluant refus 403 attendus et vérification d'absence de fuite interne (`[PROUVÉ]`).

## Contrôles de sécurité obligatoires avant mise en production (`[PROUVÉ]`)

Vérifier systématiquement ces 7 garde-fous avant toute exposition pilote ou production :
- **Rejet sans preuve complète** : un appel `/mcp` sans Bearer valide, avec un `appid` non listé dans `AGENT_APP_IDS`, ou avec un en-tête HMAC absent/expiré/rejoué/corps modifié échoue immédiatement en `401`.
- **Protection mémoire** : tout corps HTTP dépassant 256 Kio est rejeté en `413 too_large` par le middleware ASGI avant calcul du hash.
- **Cloisonnement des outils** : un jeton `agent` ne voit jamais les outils Copilot dans `list_tools()`, et un jeton délégué `user` ne peut pas invoquer les outils `itsm_*`.
- **Défense en profondeur** : `sanitize()` supprime les champs internes côté passerelle même si le backend les renvoie ; un `oid` inconnu reçoit `403`.
- **Stockage sans secret** : `allowSharedKeyAccess: false`, authentification Managed Identity, protection NSP (`Enforced` / `SecuredByPerimeter`) ou Private Endpoint `blob`.
- **Idempotence vérifiée** : même `Idempotency-Key` + même payload → référence identique sans doublon ; même clé + payload différent → `409 idempotency_conflict`.
- **Réplica et anti-rejeu** : `maxReplicas: 1` tant que le cache de nonces reste en mémoire (`minReplicas: 1` recommandé pour supprimer le cold start).

## Cartographie des guides détaillés

Charger uniquement le guide nécessaire à votre étape :

| Besoin | Guide à charger |
| --- | --- |
| Concevoir le transport `/mcp` sans état, `GatewayMCP`, le client JSON-RPC minimal, les retries lecture/écriture et les réglages ACA | [Architecture et transport MCP](references/architecture-and-transport.md) |
| Implémenter `EntraTokenVerifier`, le format canonique HMAC anti-rejeu, la matrice `ROLE_OPS` et le nettoyage `sanitize` | [Authentification : identité d'agent et en-tête utilisateur signé](references/auth-agent-identity-and-signed-user.md) |
| Configurer Blob + Managed Identity + NSP/PE, concurrence ETag, corriger le bug réel de conflit 409 et implémenter `Idempotency-Key` | [État sur Blob, NSP, conflits ETag et idempotence](references/state-blob-nsp-and-idempotency.md) |
| Remplacer le bouchon par l'API métier réelle sans toucher à l'agent et bâtir les tests de contrat / sonde E2E | [Migration du bouchon vers l'API réelle](references/mock-to-real-api-migration.md) |

## Compétences associées

- **`foundry-toolbox-vnet`** : déploiement de la passerelle dans un VNet entreprise (`snet-aca`, DNS privé ACA, pare-feu hub, NSP, ACR privé).
- **`microsoft-foundry`** : cycle de vie de l'agent hébergé Foundry qui consomme la passerelle.
