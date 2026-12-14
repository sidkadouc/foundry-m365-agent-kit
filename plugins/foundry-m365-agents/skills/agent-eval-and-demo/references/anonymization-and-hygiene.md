# Garde d'anonymisation en pré-commit et hygiène de partage client

## 1. Pourquoi un garde automatisé est indispensable

Au fil d'un POC, des chaînes identifiantes finissent presque invariablement dans un journal d'exemple, un fichier de configuration, une documentation ou un nom de fichier : nom du client, nom d'un éditeur interne, prénom d'un interlocuteur, domaine `*.onmicrosoft.com`, GUID de locataire ou d'application, nom d'hôte Azure Container Apps ou Foundry `[PROUVÉ: tools/anonymization_guard.py]`.

Le script `tools/anonymization_guard.py` bloque ces fuites **avant le commit** et sur l'intégralité de l'espace de travail (`--all`) `[PROUVÉ: tools/anonymization_guard.py]`.

## 2. Les trois couches de contrôle d'`anonymization_guard.py`

### Couche 1 : Motifs interdits encodés en Base64

- Les termes sensibles (noms de clients, partenaires, personnes, suffixes de ressources) sont stockés encodés en Base64 afin que le script lui-même ne les contienne jamais en clair dans le dépôt `[PROUVÉ: tools/anonymization_guard.py]`.
- Le scan inspecte à la fois le **nom du fichier** et **chaque ligne** du contenu (en insensible à la casse), en ignorant les extensions binaires (`.png`, `.jpg`, `.pdf`, `.zip`, `.pyc`, etc.) `[PROUVÉ: tools/anonymization_guard.py]`.
- En mode pré-commit (sans `--all`), le script lit exactement le contenu indexé via `git show :<path>` pour éviter le piège d'un fichier corrigé dans le répertoire de travail mais pas encore ré-indexé `[PROUVÉ: tools/anonymization_guard.py]`.
- **Extension sans modifier le script suivi** : dans la version réutilisable du kit, des motifs propres à chaque projet peuvent être fournis via `--extra`, `--extra-file`, la variable d'environnement `ANON_GUARD_EXTRA` ou un fichier local non suivi `tools/anonymization_extra.txt`, avec un utilitaire `--encode <texte>` pour générer les entrées Base64 `[PROUVÉ: kit tools/anonymization_guard.py]`.

### Couche 2 : Contrôle strict des GUID (UUID)

- Tout GUID présent dans le dépôt est bloqué par défaut s'il contient plus de `2` caractères hexadécimaux distincts — ce qui laisse passer les gabarits factices tels que `00000000-0000-0000-0000-000000000000` ou `11111111-1111-1111-1111-111111111111`, tout en arrêtant les vrais IDs d'abonnement, de locataire, d'application ou d'utilisateur `[PROUVÉ: kit tools/anonymization_guard.py]`.
- Seuls les GUID publics documentés par Microsoft listés dans `tools/guid_allowlist.txt` (ex. `00000003-0000-0000-c000-000000000000` pour Microsoft Graph) sont autorisés, chacun justifié par sa source en commentaire `[PROUVÉ: tools/guid_allowlist.txt]`.

### Couche 3 : Domaines de locataire et noms d'hôtes Azure

- Bloque tout domaine `*.onmicrosoft.com` ainsi que les hôtes de services Azure (`azurecontainerapps.io`, `services.ai.azure.com`, etc.), **sauf** s'ils contiennent explicitement un marqueur de gabarit reconnu (`contoso`, `example`, `demo-`, `<`, `{`, `$`, etc.) `[PROUVÉ: kit tools/anonymization_guard.py]`.
- Exemple valide en documentation : `<mon-service>.<region>.azurecontainerapps.io`, `demo-agent.services.ai.azure.com`, `manager@contoso.example`.

## 3. Commandes d'usage courant

```powershell
# Vérifier uniquement les fichiers indexés (à brancher dans .git/hooks/pre-commit)
python tools/anonymization_guard.py

# Vérifier tous les fichiers suivis et non suivis du dépôt (CI et revue avant partage)
python tools/anonymization_guard.py --all

# Encoder un terme à ajouter dans tools/anonymization_extra.txt (non suivi par git)
python tools/anonymization_guard.py --encode "terme-a-bloquer"
```

## 4. Liste de contrôle d'hygiène avant partage ou export client

Avant de publier un dépôt réutilisable ou de remettre un kit à un client `[PROUVÉ: tools/anonymization_guard.py]` `[DÉDUIT: bonnes pratiques vérifiables par contrôle automatisé]` :

1. **Exécuter le garde sur tout le dépôt** : `python tools/anonymization_guard.py --all` doit retourner le code `0` sans aucun avertissement.
2. **Contrôler les chemins locaux et artefacts de session** : rechercher tout chemin poste développeur (`<repertoire-utilisateur>`, répertoire personnel, chemin de travail local), identifiant de session d'outil ou capture d'écran contenant un bandeau de locataire réel.
3. **Vérifier les valeurs d'environnement** : s'assurer qu'aucun fichier `.env`, `.azure/` ou sortie d'`azd env get-values` n'est suivi ; ne livrer qu'un `.env.example` muni de valeurs fictives.
4. **Purger l'historique Git si le dépôt a vécu sur un locataire interne** : un secret ou un nom supprimé dans un commit ultérieur reste présent dans l'historique Git ; pour un partage externe, exporter une archive propre (`git archive`) et réinitialiser un dépôt à commit unique propre, puis relancer `anonymization_guard.py --all`.
5. **Activer le garde en pré-commit et en CI** :
   - En local, appeler `python tools/anonymization_guard.py` depuis `.git/hooks/pre-commit`.
   - En CI, exécuter `python tools/anonymization_guard.py --all` sur chaque pull request afin qu'aucun contributeur sans hook local ne contourne le filtre :

```yaml
- name: Vérifier l'anonymisation du dépôt
  run: python tools/anonymization_guard.py --all
```

### Exemple de gabarit de remplacement autorisé

| Catégorie | À ne jamais committer | Gabarit de remplacement sûr |
| --- | --- | --- |
| Locataire / domaine | `<nom-reel>.onmicrosoft.com` | `contoso.example` ou `<tenant>.onmicrosoft.com` |
| Hôte Azure | Hôte réel `azurecontainerapps.io` / `services.ai.azure.com` | `<mon-service>.<region>.azurecontainerapps.io`, `demo-agent.services.ai.azure.com` |
| Identifiant GUID | ID réel de locataire, d'abonnement ou d'application | `00000000-0000-0000-0000-000000000000` (ou GUID public dans `tools/guid_allowlist.txt`) |
| Rôles / personnes | Prénom/nom d'un collaborateur ou interlocuteur client | `coordinateur`, `opérateur support`, `manager`, `utilisateur final` |

## Ce qui reste à qualifier

- **Détection de secrets à haute entropie (clés API, jetons JWT)** : `anonymization_guard.py` cible les motifs connus, GUID et hôtes Azure `[PROUVÉ: tools/anonymization_guard.py]` ; en complément, activer la détection de secrets native GitHub (Secret Scanning + Push Protection) ou un scanner dédié sur le dépôt cible `[DÉDUIT: vérifiable dans les paramètres sécurité du dépôt]`.

## Sources

- `tools/anonymization_guard.py` (POC de référence et kit réutilisable) et `tools/guid_allowlist.txt` (`[PROUVÉ]`).
