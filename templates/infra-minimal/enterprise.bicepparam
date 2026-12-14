// Paramètres génériques — mode ENTERPRISE (VNet spoke + injection Agent Host + Private Endpoints).
// RAPPEL ADR-005 : le choix `networkMode = 'enterprise'` est irréversible à la création du compte Foundry.
// RAPPEL Teams : en accès public coupé, publier par CLI/API avec `enable_m365_public_endpoint`.
// Remplacer chaque valeur <...> par celles de votre landing zone. Aucun secret en clair dans ce fichier.
using './main.bicep'

param environmentName = 'ent'
param workloadName = '<workload>'
param location = '<azure-region>'
param networkMode = 'enterprise'

// Modèle Microsoft Foundry
param modelDeploymentName = '<model-deployment-name>'
param modelName = '<model-name>'
param modelVersion = '<model-version>'
param modelSkuName = 'DataZoneStandard'
param modelCapacity = 20

// Réseau spoke / hub (éviter impérativement 192.168.0.0/24, plage interne des hosted agents)
param vnetAddressPrefix = '10.150.0.0/22'
param agentSubnetPrefix = '10.150.0.0/24'
param privateEndpointSubnetPrefix = '10.150.1.0/26'
param acaSubnetPrefix = '10.150.2.0/27'
param hubVnetResourceId = '/subscriptions/<subscription-id>/resourceGroups/<hub-rg>/providers/Microsoft.Network/virtualNetworks/<hub-vnet>'
param hubFirewallPrivateIp = '<hub-firewall-private-ip>'
param dnsServers = [
  '<dns-server-primary-ip>'
  '<dns-server-secondary-ip>'
]
// 'create' (zones privatelink locales), 'existing' (zones centrales du hub) ou 'policy' (Azure Policy)
param privateDnsZonesMode = 'existing'
param existingPrivateDnsZonesResourceGroupId = '/subscriptions/<subscription-id>/resourceGroups/<central-dns-rg>'
// Laisser vide en exploitation ; renseigner une IP/CIDR uniquement pendant une fenêtre de déploiement hors VNet.
param deploymentAllowedIp = ''

// Services métier et passerelle MCP interne
param deploySearch = true
param searchSku = 'basic'
param deployMcpGateway = true
param mcpInternalOnly = true
param mcpServerImage = '<acr-name>.azurecr.io/<mcp-image>:<tag>'
param mcpApiClientId = '<mcp-api-client-id>'
param mcpAgentInvocationsUrl = 'https://<foundry-account>.services.ai.azure.com/api/projects/<project-name>/agents/<agent-name>/endpoint/invocations'

// Secrets stockés dans Key Vault (fournis par variables d'environnement au moment du provisionnement)
param keyVaultSoftDeleteRetentionInDays = 90
param storeCopilotBridgeKeyInVault = true
param copilotBridgeKey = readEnvironmentVariable('COPILOT_BRIDGE_KEY', '')
// Mode Work IQ direct recommandé en entreprise (les toolboxes Foundry sont indisponibles sur Foundry privé).
param workiqClientId = '<workiq-entra-client-id>'
param storeWorkiqClientSecretInVault = true
param workiqClientSecret = readEnvironmentVariable('WORKIQ_CLIENT_SECRET', '')

// RBAC : renseigner l'Object ID de l'identité d'agent après le premier `azd deploy`
// et les IDs des rôles intégrés Azure (`az role definition list --name "<Nom>" --query "[0].name" -o tsv`).
param agentPrincipalId = ''
param roleDefinitionIdAcrPull = '00000000-0000-0000-0000-000000000000'
param roleDefinitionIdAzureAiUser = '00000000-0000-0000-0000-000000000000'
param roleDefinitionIdKeyVaultSecretsUser = '00000000-0000-0000-0000-000000000000'
param roleDefinitionIdStorageBlobDataContributor = '00000000-0000-0000-0000-000000000000'
param roleDefinitionIdSearchIndexDataReader = '00000000-0000-0000-0000-000000000000'
