# Authentification : double preuve d'identité et contrôle de rôles

La passerelle MCP applique une **double preuve d'identité** inspirée de la défense en profondeur (ADR-002, ADR-004, ADR-006) : qui appelle (couche 1 : jeton Entra) et au nom de quel utilisateur Teams vérifié (couche 2 : en-tête utilisateur signé HMAC) (`[PROUVÉ]`).

## 1. Couche 1 — Validation du jeton Entra ID (`EntraTokenVerifier`)

Chaque requête vers `/mcp` présente un en-tête `Authorization: Bearer <jwt>` validé par `EntraTokenVerifier` (`[PROUVÉ]`) :

- **Algorithme et clés** : `RS256` uniquement, clés publiques récupérées sur le endpoint JWKS Entra v2 du tenant cible et mises en cache **1 heure** (rechargement forcé sur `kid` inconnu).
- **Tolérance d'horloge** : `leeway = 60 s`.
- **Revendications obligatoires** : `exp`, `iat`, `aud`, `iss` (émetteur v2 du tenant attendu), `tid` (strictement égal au tenant configuré), `oid`.
- **Piège FastMCP `AuthSettings` (`[PROUVÉ]`)** : FastMCP vérifie par défaut que la ressource du jeton égale l'URL publique du serveur MCP. Or l'audience d'une application Entra exposée en API est de la forme `api://<client-id>`. Il faut donc configurer `validate_token_resource=False` dans `AuthSettings` et vérifier `aud` strictement dans `EntraTokenVerifier`.

### Distinction des deux profils de jetons (`[PROUVÉ]`)

| Profil | Critère dans le JWT | Vérification stricte | Identité retenue |
| --- | --- | --- | --- |
| **Utilisateur délégué (M365 Copilot)** | Présence du claim `scp` contenant le scope métier requis (ex. `Tickets.Self`) | `tid` + `aud` + `scp` | `kind = "user"`, `subject = oid` du JWT (aucun en-tête utilisateur secondaire requis ni accepté) |
| **Identité d'agent (agent hébergé Foundry)** | Absence de `scp` (jeton applicatif `client_credentials` / Managed Identity / Agent Identity) | `azp` ou `appid` **doit** appartenir à la liste blanche `AGENT_APP_IDS` (et, si configuré, `oid` dans `AGENT_OBJECT_IDS`) | `kind = "agent"` ; tout autre jeton applicatif est rejeté (`Jeton applicatif refusé : appid ...`) |

> **Règle d'or (`[PROUVÉ]`)** : un jeton applicatif seul ne donne **jamais** accès à un dossier métier ; il autorise uniquement le passage à la couche 2 qui exige un utilisateur Teams signé.

## 2. Couche 2 — En-tête utilisateur signé HMAC (`SignedUserMiddleware`)

Dans un agent hébergé Teams natif (protocole Activity), l'agent connaît l'`oid` de l'utilisateur à partir de l'activité Teams authentifiée par Bot Service (`from.aadObjectId`), mais ne dispose pas d'un jeton OBO utilisateur pour la passerelle MCP (`[PROUVÉ]` ADR-006). L'agent prouve alors l'utilisateur courant via un en-tête signé :

### Format de l'en-tête (`[PROUVÉ]`)

```text
X-<Domaine>-User: v1;oid=<uuid-utilisateur>;ts=<epoch-secondes>;nonce=<hex-aleatoire>;sig=<hmac-sha256-hex>
```

### Construction cryptographique (`[PROUVÉ]`)

1. **Clé dérivée à séparation de domaine** : ne jamais utiliser la clé maîtresse brute directement ; dériver la clé de signature via :
   `derived_key = HMAC-SHA256(master_secret, "<domaine>-mcp-user-header-v1")`
   Le `master_secret` est stocké dans Key Vault et partagé uniquement entre l'agent hébergé et la passerelle MCP (jamais exposé au navigateur, ni à Copilot, ni au LLM).
2. **Chaîne canonique signée** (7 lignes séparées par `\n`) :
   ```text
   v1
   <oid>
   <ts>
   <nonce>
   <METHOD>
   <path>
   <sha256_hex(body)>
   ```
   Lier la signature au **hash SHA-256 du corps HTTP** empêche un attaquant ou un proxy de réutiliser l'en-tête signé sur un autre appel d'outil ou avec d'autres paramètres (`[PROUVÉ]`).
3. **Comparaison en temps constant** : `hmac.compare_digest(expected, provided)`.

### Garde-fous du middleware ASGI (`[PROUVÉ]`)

La validation s'exécute **en amont de FastMCP** dans un middleware ASGI dédié :
- **Plafond de taille du corps** : rejeter immédiatement tout corps dépassant **256 Kio** (`413 too_large`) avant de calculer le hash, pour éviter un déni de service mémoire.
- **Fenêtre temporelle anti-rejeu** : rejeter si `abs(now - ts) > 120 s`.
- **Cache de nonces à usage unique** : enregistrer `(nonce, ts)` en mémoire et rejeter tout doublon ; purger les entrées âgées de plus de `2 × 120 s`.
- **Échec fermé** : si l'en-tête est présent mais invalide, ou absent sur un appel `agent`, rejeter avec **`401 invalid_user_header`** avant qu'aucun outil ne soit invoqué.
- **Rotation de secret** : prévoir si besoin une liste de clés acceptées (clé courante + clé précédente) lors de la rotation Key Vault pour éviter toute coupure (`[DÉDUIT]`).

## 3. Résolution de rôle et filtrage côté passerelle (zéro confiance dans l'agent)

Même si le code de l'agent hébergé a déjà filtré les outils proposés au LLM, la passerelle **re-valide systématiquement** les droits (`[PROUVÉ]` ADR-002, ADR-006) :

1. **Résolution de rôle côté serveur** : la passerelle détermine le rôle métier (`collaborator`, `hr`, `support`, etc.) à partir de l'`oid` vérifié en consultant le backend métier (ou la table d'alias en pilote). Un rôle éventuellement passé dans la requête ou les paramètres d'outil est **ignoré**.
2. **Compte inconnu → refus fermé** : un `oid` sans rôle connu reçoit `403`, jamais un rôle par défaut permissif.
3. **Matrice `ROLE_OPS`** : chaque opération nommée de la passerelle est liée à l'ensemble exact des rôles autorisés.
4. **Restrictions sur les paramètres sensibles** :
   - Les indicateurs `support=true` (vue file d'attente globale) et `internal=true` (commentaire technique interne) sont **refusés en 403** pour tout rôle autre que `support`.
   - Un collaborateur ne peut lire/commenter que les dossiers dont il est propriétaire.
5. **Nettoyage en défense en profondeur (`sanitize`)** : avant de renvoyer toute réponse JSON au canal collaborateur ou RH, la passerelle supprime récursivement les champs internes (`assistantSummary`, commentaires marqués `internal`, événements internes), même si le backend sous-jacent les a renvoyés par mégarde (`[PROUVÉ]`).

## 4. Comparatif : pourquoi ce modèle plutôt qu'un secret partagé seul ?

| Modèle | Faille si compromis | Verdict |
| --- | --- | --- |
| Secret partagé ou clé API seule | Fuite de clé = accès total depuis n'importe quel client réseau | **À proscrire** (`[PROUVÉ]` ADR-004) |
| En-tête `X-User-Object-Id` non signé | Usurpation triviale d'identité sur le réseau interne | **À proscrire** (`[PROUVÉ]` ADR-004) |
| Jeton Entra applicatif seul | L'agent peut accéder au système, mais la passerelle ne sait pas *quel* utilisateur agit ni ne peut protéger l'intégrité du corps par utilisateur | **Insuffisant** (`[PROUVÉ]` ADR-006) |
| **Jeton Entra (agent) + HMAC utilisateur sur le corps** | Exige compromission simultanée de l'identité Entra de l'agent + clé Key Vault + accès réseau privé `snet-aca` | **Modèle retenu et validé** (`[PROUVÉ]` ADR-006) |
