<#
.SYNOPSIS
  Publica comentarios de revisao num Pull Request do Azure DevOps, um thread por item.

.DESCRIPTION
  Le um JSON (UTF-8) com a lista de comentarios:
    [
      { "ref": "H.1", "file": "/src/Foo.cs", "line": 42, "endLine": 45, "content": "texto markdown" },
      { "ref": "A.2.2", "content": "comentario geral, sem arquivo" }
    ]
  - file: caminho a partir da raiz do repo, com "/" inicial. Omitido = thread geral do PR.
  - line/endLine: linhas do lado novo (source) do diff. endLine opcional.
  - ref: codigo do topico no relatorio; so aparece na saida do script, nunca no comentario.
  Cada thread nasce "active" e ancorado na ultima iteracao do PR quando o arquivo faz parte dela.

.PARAMETER PrId
  Id do PR.

.PARAMETER File
  Caminho do JSON.

.PARAMETER DryRun
  Mostra os payloads sem publicar.

.NOTES
  Requer AZURE_DEVOPS_PAT. Arquivo em ASCII puro: o PowerShell 5.1 le .ps1 sem BOM como ANSI.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][int]$PrId,
  [Parameter(Mandatory = $true)][string]$File,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
function Fail([string]$msg) { Write-Error $msg; exit 1 }

$pat = $env:AZURE_DEVOPS_PAT
if (-not $pat) { Fail 'AZURE_DEVOPS_PAT nao definido no ambiente.' }
$auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$pat"))
$h    = @{ Authorization = "Basic $auth" }

$remote = (git config --get remote.origin.url).Trim()
if ($remote -match '^https?://(?:[^@/]+@)?dev\.azure\.com/([^/]+)/([^/]+)/_git/([^/]+?)(?:\.git)?/?$') {
  $org = $Matches[1]; $project = $Matches[2]; $repoName = $Matches[3]
}
elseif ($remote -match '^https?://(?:[^@/]+@)?([^.]+)\.visualstudio\.com/([^/]+)/_git/([^/]+?)(?:\.git)?/?$') {
  $org = $Matches[1]; $project = $Matches[2]; $repoName = $Matches[3]
}
else { Fail "Remote origin nao parece ser Azure DevOps: $remote" }
$projUrl = "https://dev.azure.com/$([Uri]::UnescapeDataString($org))/$project"
$repo    = Invoke-RestMethod -Headers $h -Uri "$projUrl/_apis/git/repositories/$repoName`?api-version=7.1"
$gitApi  = "$projUrl/_apis/git/repositories/$($repo.id)"
$prUrl   = "$projUrl/_git/$repoName/pullrequest/$PrId"

# JSON lido explicitamente como UTF-8: o conteudo tem acentos.
# No PS 5.1 o ConvertFrom-Json emite o array como um objeto so; a atribuicao em dois passos o desembrulha.
$parsed = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Resolve-Path $File), [Text.Encoding]::UTF8))
$items  = @($parsed)
if (-not $items) { Fail "Nenhum comentario em $File." }

$iters = Invoke-RestMethod -Headers $h -Uri "$gitApi/pullRequests/$PrId/iterations?api-version=7.1"
$lastIter = ($iters.value | Measure-Object -Property id -Maximum).Maximum
$chg = Invoke-RestMethod -Headers $h -Uri "$gitApi/pullRequests/$PrId/iterations/$lastIter/changes?`$compareTo=0&`$top=2000&api-version=7.1"
$tracking = @{}
foreach ($c in $chg.changeEntries) { if ($c.item.path) { $tracking[$c.item.path.ToLowerInvariant()] = $c.changeTrackingId } }

$n = 0
foreach ($it in $items) {
  $n++
  if (-not $it.content) { Fail "Item $n ($($it.ref)) sem content." }
  $body = [ordered]@{
    comments = @(@{ parentCommentId = 0; content = [string]$it.content; commentType = 1 })
    status   = 1
  }
  $where = '(geral)'
  if ($it.file) {
    $path = [string]$it.file
    if (-not $path.StartsWith('/')) { $path = "/$path" }
    $line = [int]$it.line
    if ($line -lt 1) { Fail "Item $n ($($it.ref)) com file e sem line." }
    $end = if ($it.endLine) { [int]$it.endLine } else { $line }
    $body.threadContext = [ordered]@{
      filePath       = $path
      rightFileStart = @{ line = $line; offset = 1 }
      rightFileEnd   = @{ line = $end;  offset = 1 }
    }
    $key = $path.ToLowerInvariant()
    if ($tracking.ContainsKey($key)) {
      $body.pullRequestThreadContext = [ordered]@{
        changeTrackingId = $tracking[$key]
        iterationContext = @{ firstComparingIteration = 1; secondComparingIteration = $lastIter }
      }
    }
    else { Write-Output "[aviso] $path nao esta entre os arquivos alterados do PR; o comentario fica no arquivo, fora do diff." }
    $where = "${path}:$line"
  }

  $json = $body | ConvertTo-Json -Depth 10
  if ($DryRun) {
    Write-Output "=== [$($it.ref)] $where"
    Write-Output $json
    continue
  }
  $bytes = [Text.Encoding]::UTF8.GetBytes($json)
  $res = Invoke-RestMethod -Headers $h -Method Post -ContentType 'application/json; charset=utf-8' `
    -Uri "$gitApi/pullRequests/$PrId/threads?api-version=7.1" -Body $bytes
  Write-Output ("OK [{0}] {1} -> thread {2}: {3}?discussionId={2}" -f $it.ref, $where, $res.id, $prUrl)
}
