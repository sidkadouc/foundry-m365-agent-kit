<#
.SYNOPSIS
  Ferme les sessions d'un agent hébergé Microsoft Foundry restées épinglées sur une ancienne révision.

.DESCRIPTION
  [PROUVÉ] Après un `azd deploy`, chaque session hébergée (une par utilisateur Teams) reste attachée à
  la version de l'agent avec laquelle elle a été créée — y compris les sessions à l'état « idle ».
  Sans suppression de ces sessions obsolètes, les conversations Teams existantes continuent d'exécuter
  l'ancien conteneur.

  Les données métier et les références de conversation persistent dans le stockage Foundry (ou la base
  externe), pas dans la session du conteneur : supprimer la session ne fait perdre aucune donnée. Le
  message Teams suivant recrée automatiquement une session sur la dernière révision publiée.

.PARAMETER AgentName
  Nom de l'agent hébergé dans Foundry (par défaut : variable d'environnement AGENT_NAME ou 'my-assistant').

.PARAMETER ProjectEndpoint
  Point de terminaison du projet Foundry (https://<account>.services.ai.azure.com/api/projects/<project>).
  Si omis, lu automatiquement via `azd env get-values` (AZURE_AI_PROJECT_ENDPOINT).

.PARAMETER SinceHours
  Fenêtre glissante en heures des sessions récemment actives à fermer (défaut : 48). Les sessions plus
  anciennes expirent d'elles-mêmes. Ignoré si -AllStale est spécifié.

.PARAMETER AllStale
  Ferme toutes les sessions qui ne sont pas sur la dernière version, quelle que soit leur date d'accès.

.EXAMPLE
  .\templates\scripts\refresh-teams-sessions.ps1 -AgentName my-assistant -WhatIf

.EXAMPLE
  .\templates\scripts\refresh-teams-sessions.ps1 -AgentName my-assistant -SinceHours 72
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$AgentName = $(if ($env:AGENT_NAME) { $env:AGENT_NAME } else { 'my-assistant' }),
    [string]$ProjectEndpoint = '',
    [ValidateRange(1, 8760)]
    [int]$SinceHours = 48,
    [switch]$AllStale
)

$ErrorActionPreference = 'Stop'

if (-not $ProjectEndpoint) {
    $values = @{}
    azd env get-values | ForEach-Object {
        if ($_ -match '^([A-Z0-9_]+)="?(.*?)"?$') {
            $values[$Matches[1]] = $Matches[2]
        }
    }
    $ProjectEndpoint = $values['AZURE_AI_PROJECT_ENDPOINT']
    if (-not $ProjectEndpoint) {
        $ProjectEndpoint = $values['FOUNDRY_PROJECT_ENDPOINT']
    }
}

$ProjectEndpoint = $ProjectEndpoint.TrimEnd('/')
if (-not $ProjectEndpoint) {
    throw 'Point de terminaison introuvable : fournir -ProjectEndpoint ou configurer AZURE_AI_PROJECT_ENDPOINT dans azd.'
}

$token = (az account get-access-token --resource https://ai.azure.com -o json | ConvertFrom-Json).accessToken
if (-not $token) {
    throw 'Impossible d''obtenir un jeton Entra pour https://ai.azure.com (vérifier `az login`).'
}

$headers = @{ Authorization = "Bearer $token" }
$agent = Invoke-RestMethod -Uri "$ProjectEndpoint/agents/${AgentName}?api-version=v1" -Headers $headers
$latestVersion = [string]$agent.versions.latest.version
if (-not $latestVersion) {
    throw "Impossible de lire la dernière version de l'agent '$AgentName'."
}

$sessionsBase = "$ProjectEndpoint/agents/$AgentName/endpoint/sessions"
$sessions = @()
$after = $null

do {
    $query = "${sessionsBase}?api-version=v1&limit=100"
    if ($after) {
        $query += "&after=$after"
    }
    $page = Invoke-RestMethod -Uri $query -Headers $headers
    if ($page.data) {
        $sessions += $page.data
    }
    $after = $page.last_id
} while ($page.has_more -and $after)

$cutoff = [DateTimeOffset]::UtcNow.AddHours(-$SinceHours).ToUnixTimeSeconds()
# Inclure les sessions « idle » : elles repartiraient sinon sur leur ancienne version au prochain tour Teams.
$stale = @(
    $sessions | Where-Object {
        $ver = [string]$_.version_indicator.agent_version
        $isOld = $ver -ne $latestVersion
        $isRecent = $AllStale -or ($_.last_accessed_at -ge $cutoff)
        $isOld -and $isRecent
    }
)

$closed = 0
foreach ($session in $stale) {
    $sid = $session.agent_session_id
    $ver = $session.version_indicator.agent_version
    if ($PSCmdlet.ShouldProcess($sid, "Supprimer la session obsolète (v$ver -> v$latestVersion)")) {
        Invoke-RestMethod -Method Delete -Uri "$sessionsBase/${sid}?api-version=v1" -Headers $headers | Out-Null
        $closed++
    }
}

Write-Host "Agent : $AgentName | Version active : v$latestVersion | Sessions lues : $($sessions.Count) | Obsolètes ciblées : $($stale.Count) | Fermées : $closed."
