// Paramètres génériques — mode PUBLIC (démonstration ou pilote rapide).
// Remplacer chaque valeur <...> avant exécution (`az deployment group create` ou `azd provision`).
// Ne jamais commiter de secrets : passer les valeurs sensibles par variable d'environnement.
using './main.bicep'

param environmentName = 'demo'
param workloadName = '<workload>'
param location = '<azure-region>'
param networkMode = 'public'

// Modèle Microsoft Foundry
param modelDeploymentName = '<model-deployment-name>'
param modelName = '<model-name>'
param modelVersion = '<model-version>'
param modelSkuName = 'GlobalStandard'
param modelCapacity = 10

// Services optionnels
param deploySearch = true
param searchSku = 'basic'
param deployMcpGateway = true
// En mode public, le NSP protège le stockage Blob contre les stratégies d'abonnement bloquant l'accès public.
param enableStorageNsp = true
param mcpServerImage = ''
param mcpApiClientId = '<mcp-api-client-id>'
param mcpAgentInvocationsUrl = ''

// Secrets Key Vault (laisser false tant que le pont Copilot / Work IQ direct n'est pas activé)
param keyVaultSoftDeleteRetentionInDays = 7
param storeCopilotBridgeKeyInVault = false
param copilotBridgeKey = readEnvironmentVariable('COPILOT_BRIDGE_KEY', '')
param storeWorkiqClientSecretInVault = false
param workiqClientSecret = readEnvironmentVariable('WORKIQ_CLIENT_SECRET', '')
param workiqClientId = ''

// RBAC : renseigner l'Object ID de l'identité d'agent après le premier `azd deploy`
// et les IDs des rôles intégrés Azure (`az role definition list --name "<Nom>" --query "[0].name" -o tsv`).
param agentPrincipalId = ''
param roleDefinitionIdAcrPull = '00000000-0000-0000-0000-000000000000'
param roleDefinitionIdAzureAiUser = '00000000-0000-0000-0000-000000000000'
param roleDefinitionIdKeyVaultSecretsUser = '00000000-0000-0000-0000-000000000000'
param roleDefinitionIdStorageBlobDataContributor = '00000000-0000-0000-0000-000000000000'
param roleDefinitionIdSearchIndexDataReader = '00000000-0000-0000-0000-000000000000'
