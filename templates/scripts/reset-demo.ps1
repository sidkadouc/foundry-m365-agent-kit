<#
.SYNOPSIS
  Réinitialise proprement une démonstration d'agent hébergé Microsoft Foundry.

.DESCRIPTION
  Enchaîne les étapes recommandées avant de rejouer un scénario de démonstration :
  1. Invoque la tâche `reset_demo` sur l'agent via `azd ai agent invoke --protocol invocations`
     ([PROUVÉ] `azd ai agent invoke` gère le jeton et la session ; un appel REST direct peut être refusé en 403).
  2. Redémarre optionnellement la révision active de la passerelle MCP sur Azure Container Apps (-RestartMcp).
  3. Rafraîchit les sessions Teams obsolètes via `refresh-teams-sessions.ps1` pour garantir l'exécution
     sur la dernière révision déployée (sauf -SkipSessionRefresh).
  4. Vérifie la santé de l'agent via la tâche d'invocation `health` (sauf -SkipHealthCheck).

  Ne touche aucun compte ni donnée de production : utiliser uniquement sur un environnement de démo
  où `DEMO_RESET_ENABLED=1` est explicitement activé.

.PARAMETER AgentName
  Nom du service agent dans azure.yaml (défaut : env:AGENT_NAME ou 'my-assistant').

.PARAMETER ResetTask
  Nom de la tâche d'invocation de réinitialisation (défaut : 'reset_demo').

.PARAMETER HealthTask
  Nom de la tâche d'invocation de contrôle de santé (défaut : 'health').

.PARAMETER RestartMcp
  Redémarre aussi la révision active de la passerelle MCP sur Azure Container Apps.

.PARAMETER McpAppName
  Nom explicite de la Container App MCP. Si omis avec -RestartMcp, cherche la première app contenant 'mcp'.

.PARAMETER SinceHours
  Fenêtre transmise à `refresh-teams-sessions.ps1` (défaut : 48 heures).

.PARAMETER SkipSessionRefresh
  Ne ferme pas les sessions Teams obsolètes.

.PARAMETER SkipHealthCheck
  N'exécute pas la sonde `health` finale.

.EXAMPLE
  .\templates\scripts\reset-demo.ps1 -AgentName my-assistant -RestartMcp -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$AgentName = $(if ($env:AGENT_NAME) { $env:AGENT_NAME } else { 'my-assistant' }),
    [string]$ResetTask = 'reset_demo',
    [string]$HealthTask = 'health',
    [switch]$RestartMcp,
    [string]$McpAppName = '',
    [ValidateRange(1, 8760)]
    [int]$SinceHours = 48,
    [switch]$SkipSessionRefresh,
    [switch]$SkipHealthCheck
)

$ErrorActionPreference = 'Stop'

function Invoke-AgentTask {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Task
    )
    $payload = @{ task = $Task } | ConvertTo-Json -Compress
    $raw = azd ai agent invoke $Name --protocol invocations $payload 2>&1 | Out-String
    $exitCode = $LASTEXITCODE
    $start = $raw.IndexOf('{"task"')
    if ($start -lt 0) { $start = $raw.IndexOf('{') }
    $end = $raw.LastIndexOf('}')
    $jsonText = if ($start -ge 0 -and $end -ge $start) { $raw.Substring($start, $end - $start + 1) } else { '' }
    if ($exitCode -ne 0 -or -not $jsonText) {
        throw "Échec invocation '$Task' sur '$Name' (code=$exitCode) : $($raw.Trim())"
    }
    return ($jsonText | ConvertFrom-Json)
}

$values = @{}
azd env get-values | ForEach-Object {
    if ($_ -match '^([A-Z0-9_]+)="?(.*?)"?$') {
        $values[$Matches[1]] = $Matches[2]
    }
}

$endpoint = $values['AZURE_AI_PROJECT_ENDPOINT']
if (-not $endpoint) {
    $endpoint = $values['FOUNDRY_PROJECT_ENDPOINT']
}
if (-not $endpoint) {
    throw 'AZURE_AI_PROJECT_ENDPOINT introuvable via `azd env get-values`.'
}

if ($values['AZURE_SUBSCRIPTION_ID']) {
    az account set --subscription $values['AZURE_SUBSCRIPTION_ID'] | Out-Null
}

# 1. Réinitialisation de l'état de démonstration
if ($PSCmdlet.ShouldProcess($AgentName, "Invoquer la tâche '$ResetTask'")) {
    Write-Host "[1/4] Réinitialisation de la démo ($ResetTask)..."
    $resetResp = Invoke-AgentTask -Name $AgentName -Task $ResetTask
    Write-Host ($resetResp | ConvertTo-Json -Depth 6 -Compress)
    if ($resetResp.error) {
        throw "La tâche '$ResetTask' a renvoyé une erreur : $($resetResp.error)"
    }
}

# 2. Redémarrage optionnel de la passerelle MCP sur ACA
if ($RestartMcp) {
    $rg = $values['AZURE_RESOURCE_GROUP']
    if (-not $rg) {
        throw 'AZURE_RESOURCE_GROUP requis pour -RestartMcp.'
    }
    $targetApp = if ($McpAppName) {
        $McpAppName
    } else {
        az containerapp list -g $rg --query "[?contains(name,'mcp')].name | [0]" -o tsv
    }
    if (-not $targetApp) {
        Write-Warning "Aucune Container App MCP trouvée dans le groupe '$rg'."
    } elseif ($PSCmdlet.ShouldProcess($targetApp, 'Redémarrer la révision active ACA')) {
        Write-Host "[2/4] Redémarrage de la passerelle MCP ($targetApp)..."
        $rev = az containerapp revision list -g $rg -n $targetApp --query "[?properties.active].name | [0]" -o tsv
        if ($rev) {
            az containerapp revision restart -g $rg -n $targetApp --revision $rev | Out-Null
            Write-Host "Révision MCP redémarrée : $rev"
        } else {
            Write-Warning "Aucune révision active trouvée pour '$targetApp'."
        }
    }
} else {
    Write-Host '[2/4] Redémarrage passerelle MCP ignoré (-RestartMcp non demandé).'
}

# 3. Rafraîchissement des sessions Teams épinglées sur d'anciennes révisions
if (-not $SkipSessionRefresh) {
    $refreshScript = Join-Path $PSScriptRoot 'refresh-teams-sessions.ps1'
    if (-not (Test-Path $refreshScript)) {
        throw "Script introuvable : $refreshScript"
    }
    Write-Host '[3/4] Rafraîchissement des sessions Teams obsolètes...'
    & $refreshScript -AgentName $AgentName -ProjectEndpoint $endpoint -SinceHours $SinceHours -WhatIf:$WhatIfPreference
} else {
    Write-Host '[3/4] Rafraîchissement des sessions Teams ignoré (-SkipSessionRefresh).'
}

# 4. Vérification de santé finale
if (-not $SkipHealthCheck -and -not $WhatIfPreference) {
    Write-Host "[4/4] Vérification de santé ($HealthTask)..."
    $healthResp = Invoke-AgentTask -Name $AgentName -Task $HealthTask
    Write-Host ($healthResp | ConvertTo-Json -Depth 6 -Compress)
    if ($healthResp.error -or ($healthResp.result -and $healthResp.result.ok -eq $false)) {
        throw "Sonde de santé en échec : $($healthResp | ConvertTo-Json -Compress)"
    }
} else {
    Write-Host '[4/4] Sonde de santé ignorée.'
}

Write-Host "Démo prête pour l'agent '$AgentName'."
