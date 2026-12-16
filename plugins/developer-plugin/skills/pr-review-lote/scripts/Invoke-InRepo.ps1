<#
.SYNOPSIS
  Roda os scripts da skill pr-review contra um PR, num clone somente leitura do repositorio.

.DESCRIPTION
  Os scripts da pr-review descobrem o Azure DevOps pelo remote do repositorio atual. Este script
  mantem um clone bare por repositorio em <DataDir>\clones (sem tocar nas pastas de trabalho do
  usuario) e chama, de dentro dele:
    Context  - Get-PrReviewContext.ps1: grava context.md, diff.patch e changes.json em -OutDir
    Comment  - Add-PrComments.ps1: publica os comentarios de -File (ou so mostra, com -DryRun)
    Done     - completa o relatorio -File com a ficha do PR e os arquivos alterados, lidos do
               context.md de -OutDir, e registra em estado.json o commit revisado. Pode ser repetido.
  Tudo de um PR fica na pasta dele, <raiz>\<AAAA-MM-DD>\PR-<id>-<repo>: e o padrao de -OutDir em
  Context, que a imprime em "PASTA:". Em Done e Comment, informe essa pasta em -OutDir; -File vale
  por padrao relatorio-<id>.md e comentarios.json dentro dela.
  Context imprime tambem "REPO:<clone>", o diretorio para git show / git grep.

.PARAMETER DataDir
  Pasta raiz dos dados. Omitida = a pasta da sessao ou, sem ela, a padrao (ver Resolve-Root.ps1).

.NOTES
  O PAT vai para o git por variavel de ambiente, so neste processo e so para o host do Azure
  DevOps; nao fica na URL, na linha de comando nem na configuracao do clone.
  Requer AZURE_DEVOPS_PAT. Arquivo em ASCII puro: o PowerShell 5.1 le .ps1 sem BOM como ANSI.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][ValidateSet('Context', 'Comment', 'Done')][string]$Action,
  [Parameter(Mandatory = $true)][string]$PrUrl,
  [string]$OutDir,
  [string]$File,
  [switch]$DryRun,
  [string]$DataDir
)

$ErrorActionPreference = 'Stop'
function Fail([string]$msg) { Write-Error $msg; exit 1 }
. (Join-Path $PSScriptRoot 'Resolve-Root.ps1')
$DataDir = (Resolve-Root $DataDir).Path

if ($PrUrl -notmatch '^https://dev\.azure\.com/([^/]+)/([^/]+)/_git/([^/]+)/pullrequest/(\d+)') { Fail "URL de PR nao reconhecida: $PrUrl" }
$org = $Matches[1]; $project = $Matches[2]; $repo = $Matches[3]; $prId = [int]$Matches[4]
if (-not $OutDir -and $Action -eq 'Context') {
  $repoFolder = [Uri]::UnescapeDataString($repo) -replace '[^\w.-]', '-'
  $OutDir = Join-Path $DataDir (Join-Path (Get-Date).ToString('yyyy-MM-dd') "PR-$prId-$repoFolder")
}
if (-not $File -and $OutDir) { $File = Join-Path $OutDir $(if ($Action -eq 'Comment') { 'comentarios.json' } else { "relatorio-$prId.md" }) }

if ($Action -eq 'Done') {
  $utf8 = New-Object Text.UTF8Encoding $false
  if (-not $OutDir) { Fail 'Informe -OutDir (pasta do PR).' }
  $ctxPath = Join-Path $OutDir 'context.md'
  foreach ($f in $ctxPath, $File) { if (-not (Test-Path -LiteralPath $f)) { Fail "Arquivo nao encontrado: $f" } }
  $ctx = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $ctxPath), $utf8) -replace "`r", ''
  $reportPath = (Resolve-Path -LiteralPath $File).Path
  $report = [IO.File]::ReadAllText($reportPath, $utf8) -replace "`r", ''

  function Get-Field([string]$label) {
    $m = [regex]::Match($ctx, '(?m)^- ' + [regex]::Escape($label) + ': (.*)$')
    return $m.Groups[1].Value.Trim()
  }
  if ((Get-Field 'PR') -notmatch "/pullrequest/$prId$") { Fail "O context.md de $OutDir nao e do PR $prId." }
  $commit = Get-Field 'Commit do PR (source)'
  if ($commit -notmatch '^[0-9a-f]{40}$') { Fail 'context.md sem o commit do PR.' }

  # Acentos por codigo: este arquivo e ASCII.
  $limits = '## Confer' + [char]0xEA + 'ncia e limites'
  # Relatorios antigos usam "## 1. Resumo" e itens 3.1; os atuais, "## Resumo" e itens H.1.
  $summary = '^## (?:1\. )?Resumo[ \t]*$'
  if ($report -notmatch "(?m)$summary") { Fail 'Relatorio incompleto, falta a secao: ## Resumo' }
  if ($report -notmatch ('(?m)^' + [regex]::Escape($limits) + '\s*$')) { Fail "Relatorio incompleto, falta a secao: $limits" }

  # Remove o que uma execucao anterior acrescentou, para poder repetir.
  $report = [regex]::Replace($report, "(?ms)^## Ficha do PR\s*\n.*?(?=$summary)", '')
  $report = [regex]::Replace($report, '(?ms)^## Arquivos alterados\s*\n.*\z', '')

  $status = (Get-Field 'Status') -replace ' \| Draft: False', '' -replace ' \| Draft: True', ' (rascunho)' -replace ' \| ', ', '
  $policies = @((Get-Field 'Policies') -split '; ' | Where-Object { $_ } | Select-Object -Unique) -join '; '
  $reviewers = Get-Field 'Reviewers'
  $rows = @(
    @(('Reposit' + [char]0xF3 + 'rio'), [Uri]::UnescapeDataString($repo)), @(('Situa' + [char]0xE7 + [char]0xE3 + 'o'), $status),
    @('Branches', (Get-Field 'Branches')), @('Commit revisado', "``$commit``"),
    @('Revisores', $(if ($reviewers) { $reviewers } else { 'nenhum' })),
    @('Policies', $(if ($policies) { $policies } else { 'nenhuma' })),
    @(('Data da revis' + [char]0xE3 + 'o'), (Get-Date).ToString('dd/MM/yyyy'))
  )
  $card = "## Ficha do PR`n`n| Campo | Valor |`n|---|---|`n"
  foreach ($r in $rows) { $card += "| $($r[0]) | $($r[1].Replace('|', '\|')) |`n" }
  $at = [regex]::Match($report, "(?m)$summary").Index
  $report = $report.Substring(0, $at) + $card + "`n" + $report.Substring($at)
  $files = [regex]::Match($ctx, '(?ms)^## Arquivos alterados\n\n(```\n.*?\n```)').Groups[1].Value
  $report = $report.TrimEnd() + "`n`n## Arquivos alterados`n`n$files`n"

  # Linhas "H.1." seguidas virariam um paragrafo so quando o markdown e exibido formatado.
  $out = New-Object Collections.Generic.List[string]
  $inCode = $false
  foreach ($l in $report.TrimEnd().Split("`n")) {
    $isFence = $l -match '^\s*```'
    if (-not $inCode -and ($l -cmatch '^(\d+|[AHMLS])(\.\d+)+\. ' -or ($isFence -and $l -match '^```')) -and $out.Count -and $out[$out.Count - 1].Trim()) { $out.Add('') }
    $out.Add($l)
    if ($isFence) { $inCode = -not $inCode }
  }
  [IO.File]::WriteAllText($reportPath, (($out -join "`n") + "`n"), $utf8)

  # Sessoes paralelas gravam o mesmo estado.json.
  $mutex = New-Object Threading.Mutex($false, 'pr-review-lote-estado')
  try { [void]$mutex.WaitOne(30000) } catch [Threading.AbandonedMutexException] { }
  try {
    $statePath = Join-Path $DataDir 'estado.json'
    $state = [ordered]@{}
    if (Test-Path $statePath) {
      $old = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($statePath, $utf8))
      foreach ($p in $old.PSObject.Properties) { $state[$p.Name] = $p.Value }
    }
    $key = "$([Uri]::UnescapeDataString($org))/$prId".ToLowerInvariant()
    $state[$key] = [ordered]@{ commit = $commit; reviewedAt = (Get-Date).ToString('s'); report = $reportPath }
    [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 4), $utf8)
  }
  finally { $mutex.ReleaseMutex() }
  Write-Output "REVISADO:$prId $commit"
  Write-Output "RELATORIO:$reportPath"
  exit 0
}

$pat = $env:AZURE_DEVOPS_PAT
if (-not $pat) { Fail 'AZURE_DEVOPS_PAT nao definido no ambiente.' }
$reviewScripts = Join-Path $PSScriptRoot '..\..\pr-review\scripts'
if (-not (Test-Path $reviewScripts)) { Fail 'Skill pr-review nao encontrada ao lado desta. Instale as duas juntas.' }
$reviewScripts = (Resolve-Path $reviewScripts).Path

$env:GIT_TERMINAL_PROMPT = '0'
$env:GIT_CONFIG_COUNT = '2'
$env:GIT_CONFIG_KEY_0 = 'http.https://dev.azure.com/.extraHeader'
$env:GIT_CONFIG_VALUE_0 = 'Authorization: Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$pat"))
$env:GIT_CONFIG_KEY_1 = 'core.longpaths'
$env:GIT_CONFIG_VALUE_1 = 'true'

$folder = ("$org-$project-$repo" -replace '%[0-9A-Fa-f]{2}', '-') -replace '[^\w.-]', '-'
$clone = Join-Path $DataDir "clones\$folder.git"
if (-not (Test-Path (Join-Path $clone 'HEAD'))) {
  New-Item -ItemType Directory -Force -Path (Split-Path $clone) | Out-Null
  # Clona ao lado e renomeia no fim: um clone interrompido nao passa por pronto.
  $tmp = "$clone.$PID.tmp"
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $log = git clone --quiet --bare "https://dev.azure.com/$org/$project/_git/$repo" $tmp 2>&1
  $code = $LASTEXITCODE; $ErrorActionPreference = $prev
  if ($code -ne 0) { Fail "Falha ao clonar ${repo}: $($log -join ' ')" }
  if (Test-Path $clone) { Remove-Item -Recurse -Force $tmp } else { Move-Item $tmp $clone }
}

Push-Location $clone
try {
  if ($Action -eq 'Context') {
    & (Join-Path $reviewScripts 'Get-PrReviewContext.ps1') -Pr $prId -OutDir $OutDir
    Write-Output "PASTA:$OutDir"
    Write-Output "RELATORIO:$File"
    Write-Output "REPO:$clone"
  }
  else {
    if (-not $File) { Fail 'Informe -OutDir (pasta do PR) ou -File (JSON dos comentarios).' }
    & (Join-Path $reviewScripts 'Add-PrComments.ps1') -PrId $prId -File $File -DryRun:$DryRun
  }
}
finally {
  Pop-Location
  Remove-Item Env:GIT_CONFIG_COUNT, Env:GIT_CONFIG_KEY_0, Env:GIT_CONFIG_VALUE_0, Env:GIT_CONFIG_KEY_1, Env:GIT_CONFIG_VALUE_1, Env:GIT_TERMINAL_PROMPT -ErrorAction SilentlyContinue
}
