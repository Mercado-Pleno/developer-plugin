<#
.SYNOPSIS
  Registra ou zera o voto do dono do PAT num Pull Request do Azure DevOps.

.DESCRIPTION
  So deve rodar a pedido explicito do usuario. Mexe apenas no voto do dono do PAT: nao conclui nem
  abandona o PR, e nao altera voto de outro revisor, conversa ou policy.
  Recusa PR que nao esta ativo e, com -Commit, PR que recebeu commit depois da revisao.
  Depois de gravar, le o PR de novo e falha se o voto nao ficou como pedido.

.PARAMETER Pr
  URL do PR ou, dentro do repositorio dele, o id.

.PARAMETER Vote
  aprovar (10), aprovar-com-sugestoes (5), aguardar-autor (-5), rejeitar (-10) ou resetar (0, retira
  o voto).

.PARAMETER Commit
  Commit revisado, com 40 digitos ("Commit do PR (source)" do context.md). Omitido = nao confere.

.PARAMETER DryRun
  Mostra o que faria, sem votar.

.NOTES
  Requer AZURE_DEVOPS_PAT. Arquivo em ASCII puro: o PowerShell 5.1 le .ps1 sem BOM como ANSI.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Pr,
  [Parameter(Mandatory = $true)][ValidateSet('aprovar', 'aprovar-com-sugestoes', 'aguardar-autor', 'rejeitar', 'resetar')][string]$Vote,
  [ValidatePattern('^([0-9a-fA-F]{40})?$')][string]$Commit,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
function Fail([string]$msg) { Write-Error $msg; exit 1 }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$values = @{ 'aprovar' = 10; 'aprovar-com-sugestoes' = 5; 'aguardar-autor' = -5; 'rejeitar' = -10; 'resetar' = 0 }
$names  = @{ 10 = 'aprovado'; 5 = 'aprovado com sugestoes'; 0 = 'sem voto'; -5 = 'aguardando o autor'; -10 = 'rejeitado' }
$target = $values[$Vote]

$pat = $env:AZURE_DEVOPS_PAT
if (-not $pat) { Fail 'AZURE_DEVOPS_PAT nao definido no ambiente.' }
$h = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$pat")) }

if ($Pr -match '^\d+$') { $id = $Pr; $source = [string](git config --get remote.origin.url) }
elseif ($Pr -match '^(https?://.+/_git/[^/?#]+)/pullrequest/(\d+)') { $source = $Matches[1]; $id = $Matches[2] }
else { Fail "PR nao reconhecido: $Pr" }
if ($source -match '^https?://(?:[^@/]+@)?dev\.azure\.com/([^/]+)/([^/]+)/_git/') { }
elseif ($source -match '^https?://(?:[^@/]+@)?([^./]+)\.visualstudio\.com/(?:DefaultCollection/)?([^/]+)/_git/') { }
else { Fail "Repositorio nao parece ser do Azure DevOps: '$source'. Informe a URL do PR." }
$orgUrl = "https://dev.azure.com/$($Matches[1])"
$project = $Matches[2]

# PAT invalido devolve a pagina de login com status 2xx.
function Invoke-Api([string]$uri, [string]$method = 'Get', [string]$body) {
  $res = if ($body) { Invoke-RestMethod -Headers $h -Uri $uri -Method $method -ContentType 'application/json' -Body $body }
         else { Invoke-RestMethod -Headers $h -Uri $uri -Method $method }
  if ($res -is [string]) { Fail 'Resposta inesperada (PAT invalido, expirado ou sem escopo Code Read & Write?)' }
  return $res
}

$me = (Invoke-Api "$orgUrl/_apis/connectionData?api-version=7.1-preview.1").authenticatedUser
if (-not $me.id) { Fail 'Nao identifiquei o dono do PAT.' }
$prApi = "$orgUrl/$project/_apis/git/pullrequests/$id`?api-version=7.1"
$p = Invoke-Api $prApi
$mine = @($p.reviewers | Where-Object { $_.id -eq $me.id })[0]
$current = if ($mine) { [int]$mine.vote } else { 0 }
$head = [string]$p.lastMergeSourceCommit.commitId

Write-Output "PR:$id $($p.title)"
Write-Output "VOTANTE:$($me.providerDisplayName)"
Write-Output "VOTO_ATUAL:$($names[$current])"
if ($p.status -ne 'active') { Fail "O PR $id nao esta ativo (status: $($p.status)). Nada foi alterado." }
# Zerar nao avaliza codigo nenhum, entao commit novo nao impede.
if ($Commit -and $target -ne 0 -and $head -ne $Commit) { Fail "O PR $id recebeu commit depois da revisao (revisado: $Commit; atual: $head). Nada foi alterado." }
if ($current -eq $target) { Write-Output "SEM_MUDANCA:$($names[$target])"; exit 0 }
if ($p.autoCompleteSetBy -and $target -gt 0) { Write-Output '[aviso] O PR esta com conclusao automatica: este voto pode bastar para ele ser integrado.' }
if ($DryRun) { Write-Output "SIMULACAO:$($names[$current]) -> $($names[$target])"; exit 0 }

# Sem repetir isRequired, um revisor obrigatorio passaria a opcional.
$body = [ordered]@{ id = $me.id; vote = $target }
if ($mine -and $mine.isRequired) { $body.isRequired = $true }
[void](Invoke-Api "$orgUrl/$project/_apis/git/repositories/$($p.repository.id)/pullRequests/$id/reviewers/$($me.id)?api-version=7.1" 'Put' ($body | ConvertTo-Json))

$after = @((Invoke-Api $prApi).reviewers | Where-Object { $_.id -eq $me.id })[0]
$final = if ($after) { [int]$after.vote } else { 0 }
if ($final -ne $target) { Fail "O voto ficou como '$($names[$final])', e nao '$($names[$target])'. Confira no site." }
Write-Output "VOTO:$($names[$current]) -> $($names[$final])"
