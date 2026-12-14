// Gabarit Bicep minimal et autonome pour un agent hébergé Microsoft Foundry + passerelle MCP sur ACA.
// Portée : groupe de ressources (permet un déploiement autonome en un seul fichier sans sous-modules).
// Pour un déploiement `azd`, définir `AZURE_RESOURCE_GROUP` ou encapsuler ce fichier dans un module subscription.
//
// Deux modes réseau contrôlés par `networkMode` :
// - 'public'     : ressources publiques avec authentification Entra (sans clé partagée), NSP optionnel sur le
//                  compte de stockage Blob (contourne les stratégies d'abonnement interdisant l'accès public).
// - 'enterprise' : VNet spoke + sous-réseaux (injection Agent Host /24, ACA /27, Private Endpoints /26),
//                  Private Endpoints, zones DNS privées (`privatelink.*`), accès public coupé.
//
// POINTS CRITIQUES [PROUVÉ] :
// 1. ADR-005 (décision irréversible) : l'injection VNet de l'Agent Host (`networkInjections`) ne peut être
//    configurée qu'à la CRÉATION du compte Foundry. Passer de 'public' à 'enterprise' impose de créer un
//    nouveau compte Foundry (pas de migration en place).
// 2. Publication Teams / M365 en mode 'enterprise' : la publication depuis le portail Foundry échoue quand
//    `publicNetworkAccess` est 'Disabled'. Publier par CLI/API en activant `enable_m365_public_endpoint` sur le
//    protocole `activity` (ouvre uniquement la route Activity filtrée par IP Bot Service/M365, pas de Private Link).
// 3. Toolboxes Foundry en mode 'enterprise' : les toolboxes managées ne fonctionnent pas derrière un compte
//    Foundry privé ; prévoir le mode Work IQ direct (`WORKIQ_MODE=direct`) relayé par la passerelle ACA.
// 4. Plage IP réservée : ne JAMAIS utiliser `192.168.0.0/24` dans le spoke (plage interne des hosted agents).
// 5. ACR privé : requiert le SKU Premium ; `networkRuleBypassAllowedForTasks: true` autorise `azd deploy`
//    avec `remoteBuild: true` (ACR Tasks), sinon construire l'image depuis un agent dans le VNet.
// 6. RBAC : par anonymisation stricte, aucun GUID d'ID de rôle n'est codé en dur. Renseigner les paramètres
//    `roleDefinitionId*` avec les identifiants des rôles intégrés Azure (`az role definition list --name ...`).

targetScope = 'resourceGroup'

// ---------- Paramètres généraux ----------
@minLength(1)
@maxLength(12)
@description('Nom court d\'environnement (ex. dev, demo, prod). Sert au préfixe de nommage.')
param environmentName string

@minLength(2)
@maxLength(12)
@description('Préfixe applicatif court (ex. myagent). Éviter tout identifiant client.')
param workloadName string = 'myagent'

@description('Région Azure supportant les hosted agents Microsoft Foundry et le modèle retenu.')
param location string = resourceGroup().location

@allowed([
  'public'
  'enterprise'
])
@description('Mode réseau : public (démonstration / pilote rapide) ou enterprise (VNet spoke + Private Endpoints). Décision irréversible à la création du compte Foundry (ADR-005).')
param networkMode string = 'public'

@description('Étiquettes appliquées à toutes les ressources.')
param tags object = {}

// ---------- Modèle Foundry ----------
param modelDeploymentName string = 'gpt-4.1'
param modelName string = 'gpt-4.1'
param modelVersion string = '2025-04-14'
@allowed([
  'GlobalStandard'
  'DataZoneStandard'
  'Standard'
])
param modelSkuName string = 'GlobalStandard'
@minValue(1)
@description('Capacité du modèle en milliers de jetons/minute.')
param modelCapacity int = 10

// ---------- Services optionnels ----------
@description('Déployer Azure AI Search (base documentaire). SKU basic minimum pour Private Endpoint.')
param deploySearch bool = true
@allowed([
  'basic'
  'standard'
])
param searchSku string = 'basic'

@description('Déployer la passerelle MCP métier sur Azure Container Apps + stockage Blob.')
param deployMcpGateway bool = true
@description('Image conteneur de la passerelle MCP dans l\'ACR. Vide = image d\'attente au premier provisionnement.')
param mcpServerImage string = ''
@description('En mode enterprise, true = environnement ACA interne (joignable depuis le VNet et l\'Agent Host, jamais Internet).')
param mcpInternalOnly bool = true
@description('Application ID Entra de l\'API protégée par la passerelle MCP.')
param mcpApiClientId string = ''
@description('URL /invocations de l\'agent hébergé (pont Copilot / Work IQ direct).')
param mcpAgentInvocationsUrl string = ''
@description('En mode public, protéger le compte de stockage Blob par un Network Security Perimeter (NSP).')
param enableStorageNsp bool = true

// ---------- Key Vault & secrets ----------
@minValue(7)
@maxValue(90)
@description('Rétention soft-delete du Key Vault en jours (non modifiable après création ; 90 en entreprise).')
param keyVaultSoftDeleteRetentionInDays int = 7
@description('Stocker la clé HMAC du pont Copilot dans Key Vault (secret copilot-bridge-key).')
param storeCopilotBridgeKeyInVault bool = false
@secure()
param copilotBridgeKey string = ''
@description('Stocker le secret client Work IQ (mode direct) dans Key Vault (secret workiq-client-secret).')
param storeWorkiqClientSecretInVault bool = false
@secure()
param workiqClientSecret string = ''
@description('Application (client) ID Entra pour Work IQ direct (permissions déléguées).')
param workiqClientId string = ''

// ---------- Réseau d'entreprise (utilisé uniquement quand networkMode == \'enterprise\') ----------
@description('Préfixe du VNet spoke (ne doit jamais chevaucher 192.168.0.0/24).')
param vnetAddressPrefix string = '10.150.0.0/22'
@description('Sous-réseau délégué à l\'Agent Host Foundry (/27 minimum, /24 recommandé, réservé à un seul compte Foundry).')
param agentSubnetPrefix string = '10.150.0.0/24'
@description('Sous-réseau des Private Endpoints.')
param privateEndpointSubnetPrefix string = '10.150.1.0/26'
@description('Sous-réseau délégué à l\'environnement Container Apps (/27 minimum).')
param acaSubnetPrefix string = '10.150.2.0/27'
@description('ID ARM du VNet hub pour l\'appairage sortant (vide = pas d\'appairage).')
param hubVnetResourceId string = ''
@description('IP privée du pare-feu du hub pour la route par défaut 0.0.0.0/0 (vide = sortie directe).')
param hubFirewallPrivateIp string = ''
@description('Serveurs DNS personnalisés du spoke (résolveur DNS privé ou proxy DNS du hub). Vide = DNS Azure.')
param dnsServers array = []
@allowed([
  'create'
  'existing'
  'policy'
])
@description('Gestion des zones DNS privées privatelink.* : create (locales), existing (centrales), policy (Azure Policy).')
param privateDnsZonesMode string = 'create'
@description('ID du groupe de ressources des zones DNS privées centrales (si privateDnsZonesMode == \'existing\').')
param existingPrivateDnsZonesResourceGroupId string = ''
@description('Fenêtre temporaire de déploiement hors réseau : IP publique / CIDR autorisée sur Foundry. Vide en exploitation.')
param deploymentAllowedIp string = ''

// ---------- Attribution RBAC (IDs de rôles intégrés Azure à fournir via .bicepparam) ----------
@description('Object ID de l\'identité d\'agent Entra (connue après le premier `azd deploy`). Vide = pas d\'attribution.')
param agentPrincipalId string = ''
@description('ID du rôle intégré Azure "AcrPull" (`az role definition list --name "AcrPull" --query "[0].name" -o tsv`).')
param roleDefinitionIdAcrPull string = '00000000-0000-0000-0000-000000000000'
@description('ID du rôle intégré Azure "Azure AI User".')
param roleDefinitionIdAzureAiUser string = '00000000-0000-0000-0000-000000000000'
@description('ID du rôle intégré Azure "Key Vault Secrets User".')
param roleDefinitionIdKeyVaultSecretsUser string = '00000000-0000-0000-0000-000000000000'
@description('ID du rôle intégré Azure "Storage Blob Data Contributor".')
param roleDefinitionIdStorageBlobDataContributor string = '00000000-0000-0000-0000-000000000000'
@description('ID du rôle intégré Azure "Search Index Data Reader".')
param roleDefinitionIdSearchIndexDataReader string = '00000000-0000-0000-0000-000000000000'

// ---------- Variables calculées ----------
var isEnterprise = networkMode == 'enterprise'
var prefix = '${workloadName}-${environmentName}'
var suffix = take(uniqueString(resourceGroup().id, environmentName, location), 6)
var allTags = union(tags, {
  'azd-env-name': environmentName
  workload: workloadName
  networkMode: networkMode
})
var zeroGuid = '00000000-0000-0000-0000-000000000000'

var accountName = '${prefix}-ais-${suffix}'
var projectName = '${prefix}-proj'
var registryName = take(replace('cr${prefix}${suffix}', '-', ''), 50)
var keyVaultName = take('kv-${prefix}-${suffix}', 24)
var searchName = 'srch-${prefix}-${suffix}'
var storageAccountName = take(replace('st${prefix}${suffix}', '-', ''), 24)
var logAnalyticsName = 'log-${prefix}'
var appInsightsName = 'appi-${prefix}'
var vnetName = 'vnet-${prefix}'
var acaEnvName = 'cae-${prefix}'
var mcpAppName = 'ca-mcp-${environmentName}'
var gatewayContainerName = 'gateway-state'

var forceTunnel = isEnterprise && !empty(hubFirewallPrivateIp)
var storagePublicAccess = isEnterprise ? 'Disabled' : (enableStorageNsp ? 'SecuredByPerimeter' : 'Enabled')
var useStorageNsp = deployMcpGateway && !isEnterprise && enableStorageNsp
var placeholderImage = empty(mcpServerImage)
var bridgeSecretUri = storeCopilotBridgeKeyInVault
  ? 'https://${keyVaultName}${environment().suffixes.keyvaultDns}/secrets/copilot-bridge-key'
  : ''
var workiqSecretUri = storeWorkiqClientSecretInVault
  ? 'https://${keyVaultName}${environment().suffixes.keyvaultDns}/secrets/workiq-client-secret'
  : ''

var privateLinkPrefix = 'privatelink'
var blobDnsZone = '${privateLinkPrefix}.blob.${environment().suffixes.storage}'
var dnsZoneNames = concat(
  [
    '${privateLinkPrefix}.cognitiveservices.azure.com'
    '${privateLinkPrefix}.openai.azure.com'
    '${privateLinkPrefix}.services.ai.azure.com'
    '${privateLinkPrefix}.azurecr.io'
    '${privateLinkPrefix}.vaultcore.azure.net'
  ],
  deploySearch ? ['${privateLinkPrefix}.search.windows.net'] : [],
  deployMcpGateway ? [blobDnsZone] : []
)
var dnsZoneRgId = privateDnsZonesMode == 'create' ? resourceGroup().id : existingPrivateDnsZonesResourceGroupId
var dnsZoneIds = toObject(
  dnsZoneNames,
  z => z,
  z => privateDnsZonesMode == 'policy' ? '' : '${dnsZoneRgId}/providers/Microsoft.Network/privateDnsZones/${z}'
)

// ---------- 1. Observabilité (Log Analytics + Application Insights) ----------
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2025-07-01' = {
  name: logAnalyticsName
  location: location
  tags: allTags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    workspaceCapping: {
      dailyQuotaGb: 1
    }
    features: {
      enableLogAccessUsingOnlyResourcePermissions: true
    }
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: appInsightsName
  location: location
  tags: allTags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logAnalytics.id
    // Chaîne d'ingestion injectée par Foundry dans APPLICATIONINSIGHTS_CONNECTION_STRING.
    DisableLocalAuth: false
  }
}

// ---------- 2. Réseau spoke (conditionnel : networkMode == 'enterprise') ----------
resource nsgAgent 'Microsoft.Network/networkSecurityGroups@2025-07-01' = if (isEnterprise) {
  name: 'nsg-${vnetName}-agent'
  location: location
  tags: allTags
  properties: {
    securityRules: [
      {
        name: 'deny-internet-inbound'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource nsgPe 'Microsoft.Network/networkSecurityGroups@2025-07-01' = if (isEnterprise) {
  name: 'nsg-${vnetName}-pe'
  location: location
  tags: allTags
  properties: {
    securityRules: [
      {
        name: 'allow-https-from-vnet'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '443'
        }
      }
      {
        name: 'deny-all-inbound'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource nsgAca 'Microsoft.Network/networkSecurityGroups@2025-07-01' = if (isEnterprise && deployMcpGateway) {
  name: 'nsg-${vnetName}-aca'
  location: location
  tags: allTags
  properties: {
    securityRules: [
      {
        name: 'allow-https-ingress'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: mcpInternalOnly ? 'VirtualNetwork' : 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '443'
        }
      }
      {
        name: 'allow-azure-load-balancer'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: '*'
          sourceAddressPrefix: 'AzureLoadBalancer'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource spokeRouteTable 'Microsoft.Network/routeTables@2025-07-01' = if (forceTunnel) {
  name: 'rt-${vnetName}'
  location: location
  tags: allTags
  properties: {
    disableBgpRoutePropagation: true
    routes: [
      {
        name: 'default-to-hub-firewall'
        properties: {
          addressPrefix: '0.0.0.0/0'
          nextHopType: 'VirtualAppliance'
          nextHopIpAddress: hubFirewallPrivateIp
        }
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2025-07-01' = if (isEnterprise) {
  name: vnetName
  location: location
  tags: allTags
  properties: {
    addressSpace: {
      addressPrefixes: [vnetAddressPrefix]
    }
    dhcpOptions: empty(dnsServers) ? null : {
      dnsServers: dnsServers
    }
    subnets: concat(
      [
        {
          // Délégué à Microsoft.App/environments : un seul compte Foundry par sous-réseau.
          name: 'snet-agent'
          properties: {
            addressPrefix: agentSubnetPrefix
            defaultOutboundAccess: !forceTunnel
            networkSecurityGroup: {
              id: nsgAgent.id
            }
            routeTable: forceTunnel ? { id: spokeRouteTable.id } : null
            delegations: [
              {
                name: 'Microsoft.App.environments'
                properties: {
                  serviceName: 'Microsoft.App/environments'
                }
              }
            ]
          }
        }
        {
          name: 'snet-pe'
          properties: {
            addressPrefix: privateEndpointSubnetPrefix
            defaultOutboundAccess: false
            privateEndpointNetworkPolicies: 'NetworkSecurityGroupEnabled'
            networkSecurityGroup: {
              id: nsgPe.id
            }
          }
        }
      ],
      deployMcpGateway
        ? [
            {
              name: 'snet-aca'
              properties: {
                addressPrefix: acaSubnetPrefix
                defaultOutboundAccess: !forceTunnel
                networkSecurityGroup: {
                  id: nsgAca.id
                }
                routeTable: forceTunnel ? { id: spokeRouteTable.id } : null
                delegations: [
                  {
                    name: 'Microsoft.App.environments'
                    properties: {
                      serviceName: 'Microsoft.App/environments'
                    }
                  }
                ]
              }
            }
          ]
        : []
    )
  }
}

resource hubPeering 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2025-07-01' = if (isEnterprise && !empty(hubVnetResourceId)) {
  parent: vnet
  name: 'peer-to-hub'
  properties: {
    remoteVirtualNetwork: {
      id: hubVnetResourceId
    }
    allowVirtualNetworkAccess: true
    allowForwardedTraffic: true
    allowGatewayTransit: false
    useRemoteGateways: false
  }
}

// Zones DNS privées (mode create uniquement ; en mode existing/policy, utiliser celles de la landing zone).
resource privateDnsZones 'Microsoft.Network/privateDnsZones@2024-06-01' = [
  for zone in dnsZoneNames: if (isEnterprise && privateDnsZonesMode == 'create') {
    name: zone
    location: 'global'
    tags: allTags
  }
]

resource privateDnsZoneLinks 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [
  for (zone, i) in dnsZoneNames: if (isEnterprise && privateDnsZonesMode == 'create') {
    parent: privateDnsZones[i]
    name: 'link-${vnetName}'
    location: 'global'
    tags: allTags
    properties: {
      virtualNetwork: {
        id: vnet.id
      }
      registrationEnabled: false
    }
  }
]

// ---------- 3. Microsoft Foundry (compte AIServices + projet + modèle) ----------
// ADR-005 : `networkInjections` ne peut être posé qu'à la création du compte.
resource foundryAccount 'Microsoft.CognitiveServices/accounts@2026-09-01' = {
  name: accountName
  location: location
  tags: allTags
  kind: 'AIServices'
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    allowProjectManagement: true
    customSubDomainName: accountName
    disableLocalAuth: true
    publicNetworkAccess: isEnterprise && empty(deploymentAllowedIp) ? 'Disabled' : 'Enabled'
    networkAcls: {
      defaultAction: isEnterprise ? 'Deny' : 'Allow'
      bypass: 'AzureServices'
      virtualNetworkRules: []
      ipRules: isEnterprise && !empty(deploymentAllowedIp) ? [{ value: deploymentAllowedIp }] : []
    }
    networkInjections: isEnterprise
      ? [
          {
            scenario: 'agent'
            subnetArmId: '${vnet.id}/subnets/snet-agent'
            useMicrosoftManagedNetwork: false
          }
        ]
      : null
  }
}

resource foundryProject 'Microsoft.CognitiveServices/accounts/projects@2026-09-01' = {
  parent: foundryAccount
  name: projectName
  location: location
  tags: allTags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: projectName
    description: 'Projet Microsoft Foundry pour agent hébergé Teams / M365 Copilot'
  }
}

resource appInsightsConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2026-09-01' = {
  parent: foundryProject
  name: 'appinsights'
  properties: {
    category: 'AppInsights'
    target: appInsights.id
    authType: 'ApiKey'
    isSharedToAll: false
    credentials: {
      key: appInsights.properties.ConnectionString
    }
    metadata: {
      ApiType: 'Azure'
      ResourceId: appInsights.id
    }
  }
}

resource modelDeployment 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: foundryAccount
  name: modelDeploymentName
  sku: {
    name: modelSkuName
    capacity: modelCapacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: modelName
      version: modelVersion
    }
    versionUpgradeOption: 'OnceNewDefaultVersionAvailable'
  }
}

// ---------- 4. Azure Container Registry + connexion au projet Foundry ----------
resource acr 'Microsoft.ContainerRegistry/registries@2025-11-01' = {
  name: registryName
  location: location
  tags: allTags
  sku: {
    name: isEnterprise ? 'Premium' : 'Basic'
  }
  properties: {
    adminUserEnabled: false
    anonymousPullEnabled: false
    publicNetworkAccess: isEnterprise ? 'Disabled' : 'Enabled'
    networkRuleBypassOptions: isEnterprise ? 'None' : 'AzureServices'
    // Autorise les builds distants ACR Tasks (`azd deploy` avec `remoteBuild: true`) sur registre privé.
    networkRuleBypassAllowedForTasks: isEnterprise
    policies: isEnterprise
      ? {
          exportPolicy: {
            status: 'disabled'
          }
          retentionPolicy: {
            days: 30
            status: 'enabled'
          }
        }
      : null
  }
}

resource acrConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2026-09-01' = {
  parent: foundryProject
  name: 'acr-${suffix}'
  properties: {
    category: 'ContainerRegistry'
    target: acr.properties.loginServer
    authType: 'ManagedIdentity'
    isSharedToAll: true
    credentials: {
      clientId: foundryProject.identity.principalId
      resourceId: acr.id
    }
    metadata: {
      ResourceId: acr.id
    }
  }
}

// ---------- 5. Key Vault (RBAC uniquement, sans secret en sortie) ----------
resource keyVault 'Microsoft.KeyVault/vaults@2026-02-01' = {
  name: keyVaultName
  location: location
  tags: allTags
  properties: {
    tenantId: tenant().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: keyVaultSoftDeleteRetentionInDays
    enablePurgeProtection: true
    publicNetworkAccess: isEnterprise ? 'Disabled' : 'Enabled'
    networkAcls: {
      defaultAction: isEnterprise ? 'Deny' : 'Allow'
      bypass: 'AzureServices'
      ipRules: []
      virtualNetworkRules: []
    }
  }
}

resource bridgeKeySecret 'Microsoft.KeyVault/vaults/secrets@2026-02-01' = if (storeCopilotBridgeKeyInVault && !empty(copilotBridgeKey)) {
  parent: keyVault
  name: 'copilot-bridge-key'
  properties: {
    value: copilotBridgeKey
    contentType: 'hex'
  }
}

resource workiqClientSecretResource 'Microsoft.KeyVault/vaults/secrets@2026-02-01' = if (storeWorkiqClientSecretInVault && !empty(workiqClientSecret)) {
  parent: keyVault
  name: 'workiq-client-secret'
  properties: {
    value: workiqClientSecret
    contentType: 'text'
  }
}

// ---------- 6. Azure AI Search (base documentaire, RBAC uniquement) ----------
resource search 'Microsoft.Search/searchServices@2025-05-01' = if (deploySearch) {
  name: searchName
  location: location
  tags: allTags
  sku: {
    name: searchSku
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    replicaCount: 1
    partitionCount: 1
    hostingMode: 'Default'
    disableLocalAuth: true
    publicNetworkAccess: isEnterprise ? 'disabled' : 'enabled'
    networkRuleSet: {
      bypass: 'AzureServices'
      ipRules: []
    }
  }
}

// ---------- 7. Stockage Blob + NSP optionnel + passerelle MCP sur Azure Container Apps ----------
resource gatewayIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = if (deployMcpGateway) {
  name: 'id-${mcpAppName}'
  location: location
  tags: allTags
}

resource gatewayStorage 'Microsoft.Storage/storageAccounts@2025-06-01' = if (deployMcpGateway) {
  name: storageAccountName
  location: location
  tags: allTags
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    publicNetworkAccess: storagePublicAccess
    networkAcls: {
      bypass: 'None'
      defaultAction: 'Deny'
    }
  }

  resource blobService 'blobServices' = {
    name: 'default'

    resource container 'containers' = {
      name: gatewayContainerName
      properties: {
        publicAccess: 'None'
      }
    }
  }
}

// Mode public : un Network Security Perimeter (NSP) limite l'accès au stockage aux identités managées
// de l'abonnement lorsque la stratégie d'entreprise interdit `publicNetworkAccess: 'Enabled'`.
resource storageNsp 'Microsoft.Network/networkSecurityPerimeters@2024-07-01' = if (useStorageNsp) {
  name: 'nsp-${prefix}'
  location: location
  tags: allTags

  resource profile 'profiles' = {
    name: 'gateway'
    location: location

    resource subscriptionRule 'accessRules' = {
      name: 'allow-subscription-mi'
      location: location
      properties: {
        direction: 'Inbound'
        subscriptions: [
          {
            id: subscription().id
          }
        ]
      }
    }
  }
}

resource storageNspAssociation 'Microsoft.Network/networkSecurityPerimeters/resourceAssociations@2024-07-01' = if (useStorageNsp) {
  parent: storageNsp
  name: 'gateway-storage'
  location: location
  properties: {
    accessMode: 'Enforced'
    privateLinkResource: {
      id: gatewayStorage.id
    }
    profile: {
      id: storageNsp::profile.id
    }
  }
}

resource acaEnvironment 'Microsoft.App/managedEnvironments@2025-07-01' = if (deployMcpGateway) {
  name: acaEnvName
  location: location
  tags: allTags
  properties: {
    appLogsConfiguration: {
      destination: 'azure-monitor'
    }
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
    vnetConfiguration: isEnterprise
      ? {
          infrastructureSubnetId: '${vnet.id}/subnets/snet-aca'
          internal: mcpInternalOnly
        }
      : null
    zoneRedundant: false
  }
}

resource mcpGatewayApp 'Microsoft.App/containerApps@2025-07-01' = if (deployMcpGateway) {
  name: mcpAppName
  location: location
  tags: allTags
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${gatewayIdentity.id}': {}
    }
  }
  properties: {
    environmentId: acaEnvironment.id
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        // En environnement VNet interne, `external: true` rend l'application joignable depuis le VNet
        // (et donc depuis l'Agent Host), jamais depuis Internet. `false` la limiterait à son seul CAE.
        external: true
        targetPort: placeholderImage ? 80 : 8000
        transport: 'auto'
        allowInsecure: false
      }
      registries: placeholderImage
        ? []
        : [
            {
              server: acr.properties.loginServer
              identity: gatewayIdentity.id
            }
          ]
      secrets: concat(
        storeCopilotBridgeKeyInVault
          ? [
              {
                name: 'copilot-bridge-key'
                keyVaultUrl: bridgeSecretUri
                identity: gatewayIdentity.id
              }
            ]
          : [],
        storeWorkiqClientSecretInVault
          ? [
              {
                name: 'workiq-client-secret'
                keyVaultUrl: workiqSecretUri
                identity: gatewayIdentity.id
              }
            ]
          : []
      )
    }
    template: {
      containers: [
        {
          name: 'mcp-gateway'
          image: placeholderImage ? 'mcr.microsoft.com/k8se/quickstart:latest' : mcpServerImage
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          env: concat(
            [
              {
                name: 'TENANT_ID'
                value: tenant().tenantId
              }
              {
                name: 'API_CLIENT_ID'
                value: mcpApiClientId
              }
              {
                name: 'AZURE_CLIENT_ID'
                value: gatewayIdentity.properties.clientId
              }
              {
                name: 'GATEWAY_STORAGE_BLOB_ENDPOINT'
                value: gatewayStorage.properties.primaryEndpoints.blob
              }
              {
                name: 'GATEWAY_STORAGE_CONTAINER'
                value: gatewayContainerName
              }
            ],
            !empty(mcpAgentInvocationsUrl)
              ? [
                  {
                    name: 'AGENT_INVOCATIONS_URL'
                    value: mcpAgentInvocationsUrl
                  }
                ]
              : [],
            storeCopilotBridgeKeyInVault
              ? [
                  {
                    name: 'COPILOT_BRIDGE_KEY'
                    secretRef: 'copilot-bridge-key'
                  }
                ]
              : [],
            !empty(workiqClientId) && storeWorkiqClientSecretInVault
              ? [
                  {
                    name: 'WORKIQ_CLIENT_ID'
                    value: workiqClientId
                  }
                  {
                    name: 'WORKIQ_CLIENT_SECRET'
                    secretRef: 'workiq-client-secret'
                  }
                ]
              : []
          )
        }
      ]
      scale: {
        minReplicas: 0
        maxReplicas: 1
      }
    }
  }
}

// ---------- 8. Private Endpoints (conditionnels : networkMode == 'enterprise') ----------
var peTargets = concat(
  [
    {
      key: 'ais'
      id: foundryAccount.id
      groupId: 'account'
      zones: [
        '${privateLinkPrefix}.cognitiveservices.azure.com'
        '${privateLinkPrefix}.openai.azure.com'
        '${privateLinkPrefix}.services.ai.azure.com'
      ]
    }
    {
      key: 'acr'
      id: acr.id
      groupId: 'registry'
      zones: ['${privateLinkPrefix}.azurecr.io']
    }
    {
      key: 'kv'
      id: keyVault.id
      groupId: 'vault'
      zones: ['${privateLinkPrefix}.vaultcore.azure.net']
    }
  ],
  deploySearch
    ? [
        {
          key: 'srch'
          id: search.id
          groupId: 'searchService'
          zones: ['${privateLinkPrefix}.search.windows.net']
        }
      ]
    : [],
  deployMcpGateway
    ? [
        {
          key: 'blob'
          id: gatewayStorage.id
          groupId: 'blob'
          zones: [blobDnsZone]
        }
      ]
    : []
)

resource privateEndpoints 'Microsoft.Network/privateEndpoints@2025-07-01' = [
  for target in peTargets: if (isEnterprise) {
    name: 'pe-${prefix}-${target.key}'
    location: location
    tags: allTags
    properties: {
      subnet: {
        id: '${vnet.id}/subnets/snet-pe'
      }
      customNetworkInterfaceName: 'nic-pe-${prefix}-${target.key}'
      privateLinkServiceConnections: [
        {
          name: target.groupId
          properties: {
            privateLinkServiceId: target.id
            groupIds: [target.groupId]
          }
        }
      ]
    }
  }
]

resource privateEndpointDnsGroups 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2025-07-01' = [
  for (target, i) in peTargets: if (isEnterprise && privateDnsZonesMode != 'policy') {
    parent: privateEndpoints[i]
    name: 'default'
    properties: {
      privateDnsZoneConfigs: [
        for zoneName in target.zones: {
          name: replace(zoneName, '.', '-')
          properties: {
            privateDnsZoneId: dnsZoneIds[zoneName]
          }
        }
      ]
    }
    dependsOn: [
      privateDnsZones
    ]
  }
]

// ---------- 9. Attributions RBAC (activées lorsque les IDs de rôles sont fournis) ----------
resource projectAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (roleDefinitionIdAcrPull != zeroGuid) {
  scope: acr
  name: guid(acr.id, foundryProject.id, roleDefinitionIdAcrPull)
  properties: {
    principalId: foundryProject.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionIdAcrPull)
  }
}

resource gatewayAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployMcpGateway && roleDefinitionIdAcrPull != zeroGuid) {
  scope: acr
  name: guid(acr.id, gatewayIdentity.id, roleDefinitionIdAcrPull)
  properties: {
    principalId: gatewayIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionIdAcrPull)
  }
}

resource gatewayAiUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployMcpGateway && roleDefinitionIdAzureAiUser != zeroGuid) {
  scope: foundryAccount
  name: guid(foundryAccount.id, gatewayIdentity.id, roleDefinitionIdAzureAiUser)
  properties: {
    principalId: gatewayIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionIdAzureAiUser)
  }
}

resource gatewayStorageBlob 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployMcpGateway && roleDefinitionIdStorageBlobDataContributor != zeroGuid) {
  scope: gatewayStorage
  name: guid(gatewayStorage.id, gatewayIdentity.id, roleDefinitionIdStorageBlobDataContributor)
  properties: {
    principalId: gatewayIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      roleDefinitionIdStorageBlobDataContributor
    )
  }
}

resource gatewayKeyVaultReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployMcpGateway && roleDefinitionIdKeyVaultSecretsUser != zeroGuid) {
  scope: keyVault
  name: guid(keyVault.id, gatewayIdentity.id, roleDefinitionIdKeyVaultSecretsUser)
  properties: {
    principalId: gatewayIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      roleDefinitionIdKeyVaultSecretsUser
    )
  }
}

resource agentKeyVaultReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(agentPrincipalId) && roleDefinitionIdKeyVaultSecretsUser != zeroGuid) {
  scope: keyVault
  name: guid(keyVault.id, agentPrincipalId, roleDefinitionIdKeyVaultSecretsUser)
  properties: {
    principalId: agentPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      roleDefinitionIdKeyVaultSecretsUser
    )
  }
}

resource agentSearchReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deploySearch && !empty(agentPrincipalId) && roleDefinitionIdSearchIndexDataReader != zeroGuid) {
  scope: search
  name: guid(search.id, agentPrincipalId, roleDefinitionIdSearchIndexDataReader)
  properties: {
    principalId: agentPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      roleDefinitionIdSearchIndexDataReader
    )
  }
}

// ---------- Sorties (mappées sur les variables d'environnement azd) ----------
output AZURE_LOCATION string = location
output AZURE_TENANT_ID string = tenant().tenantId
output AZURE_RESOURCE_GROUP string = resourceGroup().name
output AZURE_AI_ACCOUNT_NAME string = foundryAccount.name
output AZURE_AI_PROJECT_NAME string = foundryProject.name
output AZURE_AI_PROJECT_ENDPOINT string = 'https://${foundryAccount.name}.services.ai.azure.com/api/projects/${foundryProject.name}'
output MODEL_DEPLOYMENT_NAME string = modelDeployment.name
output AZURE_CONTAINER_REGISTRY_NAME string = acr.name
output AZURE_CONTAINER_REGISTRY_ENDPOINT string = acr.properties.loginServer
output AZURE_AI_PROJECT_ACR_CONNECTION_NAME string = acrConnection.name
output AZURE_KEY_VAULT_NAME string = keyVault.name
output AZURE_SEARCH_ENDPOINT string = deploySearch ? 'https://${search.name}.search.windows.net' : ''
output GATEWAY_MCP_URL string = deployMcpGateway ? 'https://${mcpGatewayApp.properties.configuration.ingress.fqdn}/mcp' : ''
output WORKIQ_AUTH_BASE_URL string = deployMcpGateway && !empty(workiqClientId)
  ? 'https://${mcpGatewayApp.properties.configuration.ingress.fqdn}'
  : ''
output COPILOT_BRIDGE_KEY_SECRET_URI string = bridgeSecretUri
output WORKIQ_CLIENT_SECRET_SECRET_URI string = workiqSecretUri
output AZURE_VNET_ID string = isEnterprise ? vnet.id : ''
