<#
.SYNOPSIS
  Coleta o contexto de revisao de um Pull Request do Azure DevOps (ou da branch local sem PR).

.DESCRIPTION
  A partir do repositorio git atual (origin = Azure DevOps):
    1. Resolve o PR: pelo id/URL informado ou pela branch atual (PR ativo com essa source).
    2. Le o PR (descricao, reviewers, commits de merge), as policies (build) e as threads existentes.
    3. Le os Work Items vinculados: descricao, criterios de aceite, Definition of Done/Ready,
       repro steps (Bug). Task sobe para a US pai, onde ficam os criterios.
    4. Faz fetch das duas pontas e grava o diff (base...source) e as mudancas da ultima iteracao.
  Sem PR, entra em modo local: WI extraido do nome da branch (ou -WiId), diff do working tree
  contra o merge-base com a branch default.

  No modo PR imprime primeiro a abertura (link, titulo, autor e inicio da descricao), para mostrar no chat.
  Saida em -OutDir: abertura.md (so modo PR), context.md, diff.patch, changes.json. A ultima linha impressa e
  "CONTEXT:<caminho do context.md>".

.PARAMETER Pr
  Id do PR ou URL (.../pullrequest/12345). Omitido = PR ativo da branch atual.

.PARAMETER WiId
  Work Item para o modo local (quando nao ha PR). Omitido = numero do nome da branch.

.PARAMETER Local
  Forca o modo local mesmo havendo PR: revisa o working tree (inclui o nao commitado).

.PARAMETER OutDir
  Pasta de saida. Padrao: $env:TEMP\pr-review\<pr-id|local-branch>.

.NOTES
  Requer AZURE_DEVOPS_PAT. Arquivo em ASCII puro: o PowerShell 5.1 le .ps1 sem BOM como ANSI.
#>
[CmdletBinding()]
param(
  [string]$Pr,
  [int]$WiId,
  [string]$OutDir,
  [switch]$Local
)

$ErrorActionPreference = 'Stop'
function Fail([string]$msg) { Write-Error $msg; exit 1 }

$pat = $env:AZURE_DEVOPS_PAT
if (-not $pat) { Fail 'AZURE_DEVOPS_PAT nao definido no ambiente.' }
$auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$pat"))
$h    = @{ Authorization = "Basic $auth" }

# ---------- origin -> org / project / repo ----------
$remote = git config --get remote.origin.url
if ($LASTEXITCODE -ne 0 -or -not $remote) { Fail 'Nao consegui ler remote.origin.url (esta dentro de um repo git?).' }
$remote = $remote.Trim()
if ($remote -match '^https?://(?:[^@/]+@)?dev\.azure\.com/([^/]+)/([^/]+)/_git/([^/]+?)(?:\.git)?/?$') {
  $org = $Matches[1]; $project = $Matches[2]; $repoName = $Matches[3]
}
elseif ($remote -match '^https?://(?:[^@/]+@)?([^.]+)\.visualstudio\.com/([^/]+)/_git/([^/]+?)(?:\.git)?/?$') {
  $org = $Matches[1]; $project = $Matches[2]; $repoName = $Matches[3]
}
else { Fail "Remote origin nao parece ser Azure DevOps: $remote" }
$org      = [Uri]::UnescapeDataString($org)
$project  = [Uri]::UnescapeDataString($project)
$repoName = [Uri]::UnescapeDataString($repoName)
$orgUrl   = "https://dev.azure.com/$org"
$projUrl  = "$orgUrl/$([Uri]::EscapeDataString($project))"

$repo      = Invoke-RestMethod -Headers $h -Uri "$projUrl/_apis/git/repositories/$([Uri]::EscapeDataString($repoName))?api-version=7.1"
$repoId    = $repo.id
$projectId = $repo.project.id
$gitApi    = "$projUrl/_apis/git/repositories/$repoId"
$defaultShort = $repo.defaultBranch -replace '^refs/heads/', ''

# ---------- helpers ----------
# No PS 5.1 o stderr de um comando nativo vira excecao sob ErrorActionPreference=Stop.
function Invoke-GitQuiet {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { git @args 2>&1 | Out-Null } finally { $ErrorActionPreference = $prev }
}

function ConvertFrom-Html([string]$html) {
  if (-not $html) { return '' }
  $t = $html
  $t = [regex]::Replace($t, '(?i)<li[^>]*>', "`n- ")
  $t = [regex]::Replace($t, '(?i)<br\s*/?>|</p>|</div>|</h\d>|</tr>|</ul>|</ol>', "`n")
  $t = [regex]::Replace($t, '(?i)</td>', ' | ')
  $t = [regex]::Replace($t, '<[^>]+>', '')
  $t = [System.Net.WebUtility]::HtmlDecode($t)
  $t = $t.Replace([string][char]0xA0, ' ')
  $t = [regex]::Replace($t, '[ \t]+', ' ')
  $t = [regex]::Replace($t, '(?m)^ +| +$', '')
  $t = [regex]::Replace($t, '\n{3,}', "`n`n")
  return $t.Trim()
}

$sb = New-Object Text.StringBuilder
function Add([string]$line = '') { [void]$sb.AppendLine($line) }

$wiFields = [ordered]@{
  'System.Description'                    = 'Descricao'
  'Microsoft.VSTS.Common.AcceptanceCriteria' = 'Criterios de aceite'
  'Microsoft.VSTS.TCM.ReproSteps'         = 'Repro steps'
}

$seenWi = @{}
function Add-WorkItem([int]$id, [string]$via) {
  if ($seenWi.ContainsKey($id)) { return }
  $seenWi[$id] = $true
  $wi = Invoke-RestMethod -Headers $h -Uri "$orgUrl/_apis/wit/workitems/$($id)?`$expand=relations&api-version=7.1"
  $f = $wi.fields
  $url = "$projUrl/_workitems/edit/$id"
  Add "### $($f.'System.WorkItemType') $id - $($f.'System.Title')"
  Add "Estado: $($f.'System.State') | Iteracao: $($f.'System.IterationPath') | $url$via"
  Add
  foreach ($k in $wiFields.Keys) {
    $v = ConvertFrom-Html ([string]$f.$k)
    if ($v) { Add "#### $($wiFields[$k])"; Add $v; Add }
  }
  # DoD/DoR sao campos personalizados: o prefixo muda conforme o processo da organizacao.
  foreach ($p in $f.PSObject.Properties) {
    if ($p.Name -match '\.DefinitionOf(Done|Ready)$') {
      $kind = if ($Matches[1] -ieq 'Done') { 'Done' } else { 'Ready' }
      $v = ConvertFrom-Html ([string]$p.Value)
      if ($v) { Add "#### Definition of $kind"; Add $v; Add }
    }
  }
  # Task/Bug filho: os criterios costumam morar na US pai.
  if ($f.'System.WorkItemType' -ne 'User Story' -and $f.'System.Parent') {
    Add-WorkItem ([int]$f.'System.Parent') " (pai de $id)"
  }
}

# ---------- resolve PR ----------
$prObj = $null
if ($Local) { }
elseif ($Pr) {
  if ($Pr -match '(?i)pullrequest/(\d+)') { $prId = [int]$Matches[1] }
  elseif ($Pr -match '^\d+$') { $prId = [int]$Pr }
  else { Fail "Nao reconheci o PR: $Pr" }
  $prObj = Invoke-RestMethod -Headers $h -Uri "$gitApi/pullrequests/$($prId)?api-version=7.1"
}
else {
  $branch = (git rev-parse --abbrev-ref HEAD).Trim()
  $src = [Uri]::EscapeDataString("refs/heads/$branch")
  $found = Invoke-RestMethod -Headers $h -Uri "$gitApi/pullrequests?searchCriteria.sourceRefName=$src&searchCriteria.status=active&api-version=7.1"
  if ($found.count -gt 1) {
    $found.value | ForEach-Object { Write-Output ("PR_CANDIDATE:{0} {1}" -f $_.pullRequestId, $_.title) }
    Fail "Mais de um PR ativo para $branch. Informe -Pr."
  }
  if ($found.count -eq 1) { $prObj = Invoke-RestMethod -Headers $h -Uri "$gitApi/pullrequests/$($found.value[0].pullRequestId)?api-version=7.1" }
}

if ($prObj) {
  # ================= modo PR =================
  $prId = $prObj.pullRequestId
  if (-not $OutDir) { $OutDir = Join-Path $env:TEMP "pr-review\pr-$prId" }
  New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

  $srcRef = $prObj.sourceRefName -replace '^refs/heads/', ''
  $tgtRef = $prObj.targetRefName -replace '^refs/heads/', ''
  $srcSha = $prObj.lastMergeSourceCommit.commitId
  $tgtSha = $prObj.lastMergeTargetCommit.commitId
  $prUrl  = "$projUrl/_git/$([Uri]::EscapeDataString($repoName))/pullrequest/$prId"

  # Fetch pelos SHAs: funciona tambem com PR concluido, cuja branch de origem ja foi apagada.
  Invoke-GitQuiet fetch --quiet origin $srcSha $tgtSha
  foreach ($sha in @($srcSha, $tgtSha)) {
    git cat-file -e "$sha^{commit}" 2>$null
    if ($LASTEXITCODE -ne 0) { Fail "Commit $sha do PR nao chegou no fetch." }
  }
  $baseSha = (git merge-base $tgtSha $srcSha).Trim()
  $diffPath = Join-Path $OutDir 'diff.patch'
  git diff --output="$diffPath" "$baseSha" "$srcSha"
  $stat = git diff --stat=400 --stat-name-width=300 "$baseSha" "$srcSha"

  $iters = Invoke-RestMethod -Headers $h -Uri "$gitApi/pullRequests/$prId/iterations?api-version=7.1"
  $lastIter = ($iters.value | Measure-Object -Property id -Maximum).Maximum
  $chg = Invoke-RestMethod -Headers $h -Uri "$gitApi/pullRequests/$prId/iterations/$lastIter/changes?`$compareTo=0&`$top=2000&api-version=7.1"
  $changes = [ordered]@{
    prId = $prId; lastIteration = $lastIter
    files = @($chg.changeEntries | Where-Object { $_.item.path } | ForEach-Object {
      [ordered]@{ path = $_.item.path; changeType = $_.changeType; changeTrackingId = $_.changeTrackingId } })
  }
  [IO.File]::WriteAllText((Join-Path $OutDir 'changes.json'), ($changes | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))

  $artifact = [Uri]::EscapeDataString("vstfs:///CodeReview/CodeReviewId/$projectId/$prId")
  $policies = $null
  try { $policies = Invoke-RestMethod -Headers $h -Uri "$projUrl/_apis/policy/evaluations?artifactId=$artifact&api-version=7.1-preview.1" } catch { }

  $threads = Invoke-RestMethod -Headers $h -Uri "$gitApi/pullRequests/$prId/threads?api-version=7.1"
  $prWis = Invoke-RestMethod -Headers $h -Uri "$gitApi/pullRequests/$prId/workitems?api-version=7.1"

  # Abertura: as 3 primeiras linhas com conteudo. Ficam fora os titulos do modelo de PR, a repeticao
  # do titulo, comentarios HTML, cercas de codigo e rodapes de commit.
  $intro = @()
  $descText = [regex]::Replace([string]$prObj.description, '(?s)<!--.*?-->', '')
  foreach ($l in ($descText -split '\r?\n')) {
    $t = $l.Trim()
    if (-not $t -or $t -match '^(#{1,6}\s|```|[-*_]{3,}$|(Co-Authored-By|Signed-off-by|Refs):)' -or $t -eq ([string]$prObj.title).Trim()) { continue }
    if ($t.Length -gt 240) { $t = $t.Substring(0, 240).TrimEnd() + '...' }
    $intro += $t
    if ($intro.Count -eq 3) { break }
  }
  if (-not $intro) { $intro = @($(if (([string]$prObj.description).Trim()) { "(s$([char]0xF3) repete o t$([char]0xED)tulo)" } else { '(vazia)' })) }
  $opening = @("## Revisando o PR $prId", '', "**Link:** $prUrl", '', "**T$([char]0xED)tulo:** $($prObj.title)", '', "**Autor:** $($prObj.createdBy.displayName)", '', "**Descri$([char]0xE7)$([char]0xE3)o:**")
  foreach ($t in $intro) { $opening += @('', "> $t") }
  [IO.File]::WriteAllText((Join-Path $OutDir 'abertura.md'), (($opening -join "`n") + "`n"), (New-Object Text.UTF8Encoding $false))
  Write-Output 'ABERTURA:'
  $opening | ForEach-Object { Write-Output $_ }
  Write-Output 'FIM_ABERTURA'

  Add "# Contexto de revisao - PR $prId"
  Add
  Add "- Modo: pr"
  Add "- PR: $prUrl"
  Add "- Titulo: $($prObj.title)"
  Add "- Status: $($prObj.status) | Draft: $($prObj.isDraft) | Autor: $($prObj.createdBy.displayName)"
  Add "- Branches: $srcRef -> $tgtRef"
  Add "- Commit do PR (source): $srcSha"
  Add "- Merge-base: $baseSha"
  Add "- Ultima iteracao: $lastIter"
  Add ("- Reviewers: " + (($prObj.reviewers | ForEach-Object { "$($_.displayName) (voto $($_.vote))" }) -join '; '))
  if ($policies) {
    Add ("- Policies: " + (($policies.value | ForEach-Object { "$($_.configuration.type.displayName)=$($_.status)" }) -join '; '))
  }
  Add
  Add "Leia os arquivos no commit do PR: git show ${srcSha}:<caminho>"
  Add
  Add "## Descricao do PR"
  Add
  Add ([regex]::Replace([string]$prObj.description, '(?m)^(#+) ', '##$1 '))
  Add
  Add "## Work Items"
  Add
  if (-not $prWis.value) { Add "(nenhum WI vinculado ao PR)"; Add }
  foreach ($w in $prWis.value) { Add-WorkItem ([int]$w.id) '' }
  Add "## Arquivos alterados"
  Add
  Add '```'
  $stat | ForEach-Object { Add $_ }
  Add '```'
  Add
  Add "## Threads existentes (comentarios humanos)"
  Add
  $human = @($threads.value | Where-Object { -not $_.isDeleted -and ($_.comments | Where-Object { $_.commentType -eq 'text' }) })
  if (-not $human) { Add "(nenhuma)" }
  foreach ($t in $human) {
    $loc = if ($t.threadContext.filePath) { "$($t.threadContext.filePath):$($t.threadContext.rightFileStart.line)" } else { '(geral)' }
    Add "- [$($t.status)] $loc"
    foreach ($c in ($t.comments | Where-Object { $_.commentType -eq 'text' })) {
      Add ("  - {0}: {1}" -f $c.author.displayName, (($c.content -replace '\s+', ' ').Trim()))
    }
  }
}
else {
  # ================= modo local (sem PR) =================
  $branch = (git rev-parse --abbrev-ref HEAD).Trim()
  if (-not $WiId -and $branch -match '/(\d{4,})') { $WiId = [int]$Matches[1] }
  if (-not $OutDir) { $OutDir = Join-Path $env:TEMP ("pr-review\local-" + ($branch -replace '[^\w.-]', '-')) }
  New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

  Invoke-GitQuiet fetch --quiet origin $defaultShort
  $baseSha = (git merge-base "origin/$defaultShort" HEAD).Trim()
  $diffPath = Join-Path $OutDir 'diff.patch'
  git diff --output="$diffPath" "$baseSha"
  $stat = git diff --stat=400 --stat-name-width=300 "$baseSha"
  $untracked = git ls-files --others --exclude-standard

  Add "# Contexto de revisao - branch $branch (sem PR)"
  Add
  Add "- Modo: local"
  Add "- Merge-base com origin/${defaultShort}: $baseSha"
  Add "- O diff inclui alteracoes nao commitadas; arquivos novos nao rastreados estao listados abaixo."
  Add "Leia os arquivos direto do working tree."
  Add
  Add "## Work Items"
  Add
  if ($WiId) { Add-WorkItem $WiId '' } else { Add "(nenhum WI: informe -WiId)"; Add }
  Add "## Arquivos alterados"
  Add
  Add '```'
  $stat | ForEach-Object { Add $_ }
  Add '```'
  if ($untracked) {
    Add
    Add "## Arquivos novos nao rastreados"
    Add
    $untracked | ForEach-Object { Add "- $_" }
  }
}

$ctxPath = Join-Path $OutDir 'context.md'
[IO.File]::WriteAllText($ctxPath, $sb.ToString(), (New-Object Text.UTF8Encoding $false))
Write-Output "DIFF:$diffPath"
Write-Output "CONTEXT:$ctxPath"
