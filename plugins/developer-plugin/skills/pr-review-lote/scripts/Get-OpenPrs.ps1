<#
.SYNOPSIS
  Lista os Pull Requests abertos nos repositorios configurados, prontos para revisao.

.DESCRIPTION
  Le a lista de repositorios (markdown), consulta os PRs ativos de cada um no Azure DevOps e
  classifica cada PR em:
    revisar   - entra na revisao
    antigo    - ativo, mas criado antes da janela de dias
    draft     - rascunho
    proprio   - criado pelo dono do PAT, salvo se ele estiver na coluna Autores
    outro-autor - autor fora da coluna Autores do repositorio (vazia = qualquer autor)
    aprovado  - o dono do PAT tem aprovacao ativa no PR (com ou sem sugestoes). Fica fora mesmo que
                  o autor responda ou envie commit; volta se a aprovacao for retirada ou zerada
    aguardando-autor - o dono do PAT ja votou ou comentou e o autor nao agiu depois. O que os
                  outros revisores fizeram nao conta: cada um tem a propria lista
    revisado  - ja revisado por esta skill, sem commit nem resposta do autor depois (estado.json)
  Grava em -OutDir, em UTF-8, prs.json e selecao.html (a lista com caixas de marcar) e imprime um
  resumo. Os PRs a revisar recebem em num o #Id da lista, a partir de 1; nos demais, num e 0.
  Somente leitura no Azure DevOps.

.PARAMETER Days
  Janela em dias para TODOS os repositorios, so nesta execucao. Omitido = coluna Dias de cada
  repositorio; celula vazia usa "Dias padrao" do arquivo; sem ele, 15.

.PARAMETER Repo
  Filtra pelo nome do repositorio (aceita curinga) so nesta execucao.

.PARAMETER DataDir
  Pasta raiz dos dados. Omitida = a pasta da sessao ou, sem ela, a padrao (ver Resolve-Root.ps1).

.PARAMETER OutDir
  Onde gravar prs.json. Padrao: <raiz>\<AAAA-MM-DD>.

.PARAMETER ListOnly
  So mostra a configuracao como foi entendida, sem consultar o Azure DevOps.

.PARAMETER IncludeDrafts
  Inclui rascunhos na revisao.

.PARAMETER IncludeMine
  Inclui os PRs do dono do PAT.

.PARAMETER IncludeReviewed
  Inclui tambem os PRs aprovado, aguardando-autor e revisado.

.NOTES
  Requer AZURE_DEVOPS_PAT. Arquivo em ASCII puro: o PowerShell 5.1 le .ps1 sem BOM como ANSI.
#>
[CmdletBinding()]
param(
  [int]$Days,
  [string]$Repo = '*',
  [string]$OutDir,
  [string]$DataDir,
  [switch]$ListOnly,
  [switch]$IncludeDrafts,
  [switch]$IncludeMine,
  [switch]$IncludeReviewed
)

$ErrorActionPreference = 'Stop'
function Fail([string]$msg) { Write-Error $msg; exit 1 }
. (Join-Path $PSScriptRoot 'Resolve-Root.ps1')
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$root = Resolve-Root $DataDir
$DataDir = $root.Path
if (-not $OutDir) { $OutDir = Join-Path $DataDir (Get-Date).ToString('yyyy-MM-dd') }
Write-Output "RAIZ:$DataDir"
Write-Output "ORIGEM_DA_RAIZ:$($root.Origin)"
if ($PSBoundParameters.ContainsKey('Days') -and $Days -lt 1) { Fail 'Days precisa ser maior que zero.' }

# ---------- autores ----------
# Compara sem acento, caixa ou pontuacao: "joao silva" casa com "Joao da Silva (Terceiro)".
function Get-Words([string]$text) {
  $plain = [regex]::Replace($text.Normalize([Text.NormalizationForm]::FormD), '\p{Mn}', '').ToLowerInvariant()
  return @([regex]::Split($plain, '[^\p{L}\p{N}]+') | Where-Object { $_ })
}
# Item com @ e e-mail, comparado por inteiro; sem @, todas as palavras precisam estar no nome do autor.
function Test-Author([string]$wanted, $createdBy) {
  if ($wanted.Contains('@')) { return $wanted -ieq [string]$createdBy.uniqueName }
  $name = @(Get-Words ([string]$createdBy.displayName))
  foreach ($w in (Get-Words $wanted)) { if ($name -notcontains $w) { return $false } }
  return $true
}

# ---------- configuracao ----------
$config = Join-Path $DataDir 'repositorios.md'
Initialize-Root $DataDir (Join-Path $PSScriptRoot '..\assets\repositorios.modelo.md')
$lines = [IO.File]::ReadAllLines($config, [Text.Encoding]::UTF8)
$defaultDays = 15
foreach ($l in $lines) { if ($l -match '^\s*[-*]\s*\**Dias padr\S+o\**\s*:\**\s*([1-9]\d{0,3})\b') { $defaultDays = [int]$Matches[1]; break } }

$repos = @()
$seen = @{}
$inBody = $false
$header = ''
$people = @{}   # id -> nome e e-mail, da tabela de autores
foreach ($l in $lines) {
  if ($l -notmatch '^\s*\|') { $inBody = $false; continue }
  if ($l -match '^[\s|:-]+$') {
    # As colunas sao achadas pelo titulo; a primeira e sempre o repositorio.
    $inBody = $true
    $titles = @(($header.Trim() -replace '^\||\|$', '').Split('|') | ForEach-Object { $_.Trim() })
    $isPeople = $titles[0] -match '^(Id|#)$'
    $isRepos = $titles[0] -match '^Reposit'
    $iDays = -1; $iAuthors = -1; $iNotes = -1; $iName = -1; $iMail = -1
    for ($i = 1; $i -lt $titles.Count; $i++) {
      if ($titles[$i] -match '^Dias') { $iDays = $i }
      elseif ($titles[$i] -match '^Autor') { $iAuthors = $i }
      elseif ($titles[$i] -match '^Obs') { $iNotes = $i }
      elseif ($titles[$i] -match '^Nome') { $iName = $i }
      elseif ($titles[$i] -match '^E-?mail') { $iMail = $i }
    }
    continue
  }
  if (-not $inBody) { $header = $l; continue }
  $cells = @(($l.Trim() -replace '^\||\|$', '').Split('|') | ForEach-Object { $_.Trim() })
  if ($isPeople) {
    if ($cells[0] -notmatch '^\d+$') { continue }
    if ($people.ContainsKey($cells[0])) { Write-Output "[aviso] Id de autor repetido: $($cells[0]). Vale o primeiro."; continue }
    $people[$cells[0]] = [pscustomobject]@{
      name = if ($iName -gt 0 -and $cells.Count -gt $iName) { $cells[$iName] } else { '' }
      mail = if ($iMail -gt 0 -and $cells.Count -gt $iMail) { [regex]::Match($cells[$iMail], '[^\s<>()\[\]:]+@[^\s<>()\[\]]+').Value } else { '' }
    }
    continue
  }
  if (-not $isRepos) { continue }
  # Aceita [nome](URL), URL pura e <URL>.
  $url = [regex]::Match($cells[0], 'https?://[^\s<>)]+').Value
  if (-not $url) { Write-Output "[aviso] Linha ignorada, sem URL: $($l.Trim())"; continue }
  if ($url -match '^https?://(?:[^@/]+@)?dev\.azure\.com/([^/]+)/([^/]+)/_git/([^/?#]+)') { }
  elseif ($url -match '^https?://(?:[^@/]+@)?([^./]+)\.visualstudio\.com/(?:DefaultCollection/)?([^/]+)/_git/([^/?#]+)') { }
  else { Write-Output "[aviso] URL ignorada, nao parece Azure DevOps: $url"; continue }
  $r = [pscustomobject]@{
    org     = [Uri]::UnescapeDataString($Matches[1])
    project = [Uri]::UnescapeDataString($Matches[2])
    name    = [Uri]::UnescapeDataString($Matches[3])
    days    = $defaultDays
    authors = @()
    notes   = if ($iNotes -gt 0 -and $cells.Count -gt $iNotes) { $cells[$iNotes] } else { '' }
  }
  if ($iAuthors -gt 0 -and $cells.Count -gt $iAuthors) {
    $r.authors = @($cells[$iAuthors] -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { @(Get-Words $_).Count -gt 0 })
  }
  $cellDays = if ($iDays -gt 0 -and $cells.Count -gt $iDays) { $cells[$iDays] } else { '' }
  if ($cellDays -match '^([1-9]\d{0,3})(\s*dias?)?$') { $r.days = [int]$Matches[1] }
  elseif ($cellDays) { Write-Output "[aviso] Dias invalido em $($r.name) ('$cellDays'): usando $defaultDays." }
  if ($Days) { $r.days = $Days }
  $key = "$($r.org)/$($r.project)/$($r.name)".ToLowerInvariant()
  if ($seen.ContainsKey($key) -or $r.name -notlike $Repo) { continue }
  $seen[$key] = $true
  $repos += $r
}
# Ids viram o e-mail (ou o nome) da tabela de autores, que pode vir depois da de repositorios.
$labels = @{}
foreach ($r in $repos) {
  $r.authors = @($r.authors | ForEach-Object {
    if ($_ -notmatch '^\d+$') { $_ }
    elseif ($people.ContainsKey($_) -and ($people[$_].mail -or $people[$_].name)) {
      $who = if ($people[$_].mail) { $people[$_].mail } else { $people[$_].name }
      $labels[$who] = "$($people[$_].name) (id $_)"
      $who
    }
    else { $labels["id $_"] = "id $_ (nao cadastrado)"; "id $_" }
  })
  foreach ($a in $r.authors) { if ("$($labels[$a])" -like '*(nao cadastrado)') { Write-Output "[aviso] $a usado em $($r.name) nao esta na tabela de autores: nenhum PR vai casar com ele." } }
}
if (-not $repos) { Write-Output "SEM_REPOSITORIOS:$config"; exit 0 }
if ($ListOnly) {
  Write-Output "DIAS_PADRAO:$defaultDays"
  foreach ($r in $repos) {
    $who = if ($r.authors) { ($r.authors | ForEach-Object { if ($labels[$_]) { $labels[$_] } else { $_ } }) -join ', ' } else { 'qualquer autor' }
    Write-Output ("{0} | {1} dias | {2} | {3}/{4}" -f $r.name, $r.days, $who, $r.org, $r.project)
  }
  Write-Output "CONFIG:$config"
  exit 0
}

$pat = $env:AZURE_DEVOPS_PAT
if (-not $pat) { Fail 'AZURE_DEVOPS_PAT nao definido no ambiente.' }
$h = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$pat")) }

# ---------- estado ----------
$reviewed = @{}
$statePath = Join-Path $DataDir 'estado.json'
if (Test-Path $statePath) {
  $state = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($statePath, [Text.Encoding]::UTF8))
  foreach ($p in $state.PSObject.Properties) { $reviewed[$p.Name] = $p.Value }
}

# PAT invalido devolve a pagina de login com status 2xx; sem esta checagem viraria "nenhum PR".
function Get-Api([string]$uri) {
  $res = Invoke-RestMethod -Headers $h -Uri $uri
  if ($res -is [string]) { throw 'resposta inesperada (PAT invalido, expirado ou sem escopo Code Read?)' }
  return $res
}

# Quem agiu por ultimo no PR: o autor (commits ou comentario) ou o dono do PAT (voto ou comentario), sempre
# pelo id. Os outros revisores nao contam: o PR precisa de mais de uma revisao, e a de um nao dispensa a dos
# demais. Pelo mesmo motivo, resposta do autor numa conversa so com outro revisor tambem nao conta.
# Mensagens automaticas e retirada de voto sao ignoradas.
function Get-LastActivity([string]$prApi, [string]$authorId, [string]$myId) {
  $r = [pscustomobject]@{ push = [DateTime]::MinValue; reply = [DateTime]::MinValue; review = [DateTime]::MinValue; action = '' }
  foreach ($i in (Get-Api "$prApi/iterations?api-version=7.1").value) {
    $d = ([DateTime]$i.createdDate).ToUniversalTime()
    if ($d -gt $r.push) { $r.push = $d }
  }
  foreach ($t in (Get-Api "$prApi/threads?api-version=7.1").value) {
    if ($t.isDeleted) { continue }
    $kind = if ($t.properties) { [string]$t.properties.CodeReviewThreadType.'$value' } else { '' }
    $isVote = $kind -eq 'VoteUpdate' -and [string]$t.properties.CodeReviewVoteResult.'$value' -ne '0'
    $valid = @($t.comments | Where-Object { $_ -and -not $_.isDeleted -and ($isVote -or $_.commentType -eq 'text') })
    $people = @($valid | ForEach-Object { [string]$_.author.id })
    $othersOnly = $people -notcontains $myId -and @($people | Where-Object { $_ -ne $authorId }).Count -gt 0
    foreach ($c in $valid) {
      $d = ([DateTime]$c.publishedDate).ToUniversalTime()
      if ($c.author.id -eq $authorId) { if (-not $isVote -and -not $othersOnly -and $d -gt $r.reply) { $r.reply = $d } }
      elseif ($c.author.id -eq $myId -and $d -gt $r.review) { $r.review = $d; $r.action = $(if ($isVote) { 'voto' } else { 'comentario' }) }
    }
  }
  return $r
}

# ---------- consulta ----------
$me = @{}
$prs = @()
$failures = @()
foreach ($r in $repos) {
  $orgUrl  = "https://dev.azure.com/$([Uri]::EscapeDataString($r.org))"
  $projUrl = "$orgUrl/$([Uri]::EscapeDataString($r.project))"
  $repoEsc = [Uri]::EscapeDataString($r.name)
  $since   = [DateTime]::UtcNow.AddDays(-$r.days)
  try {
    if (-not $me.ContainsKey($r.org)) {
      $me[$r.org] = ''
      try { $me[$r.org] = [string](Get-Api "$orgUrl/_apis/connectionData?api-version=7.1-preview.1").authenticatedUser.id }
      catch { Write-Output "[aviso] Nao identifiquei o dono do PAT em $($r.org): PRs proprios e os que ele ja revisou no site nao serao filtrados." }
    }
    $found = @{}
    $skip = 0
    do {
      $page = Get-Api "$projUrl/_apis/git/repositories/$repoEsc/pullrequests?searchCriteria.status=active&`$top=100&`$skip=$skip&api-version=7.1"
      foreach ($p in $page.value) {
        $created = ([DateTime]$p.creationDate).ToUniversalTime()
        $key = "$($r.org)/$($p.pullRequestId)".ToLowerInvariant()
        $sha = [string]$p.lastMergeSourceCommit.commitId
        $matched = @($r.authors | Where-Object { Test-Author $_ $p.createdBy })
        foreach ($m in $matched) { $found[$m] = $true }
        $status = 'revisar'
        if ($r.authors -and -not $matched) { $status = 'outro-autor' }
        elseif ($created -lt $since) { $status = 'antigo' }
        elseif ($p.isDraft -and -not $IncludeDrafts) { $status = 'draft' }
        elseif (-not $IncludeMine -and -not $matched -and $me[$r.org] -and $p.createdBy.id -eq $me[$r.org]) { $status = 'proprio' }
        # Voto atual do dono do PAT: 10 aprova, 5 aprova com sugestoes. Quando a policy zera os votos a cada
        # commit, o valor volta a 0 e vale a regra de quem agiu por ultimo.
        $approved = $me[$r.org] -and @($p.reviewers | Where-Object { $_.id -eq $me[$r.org] -and $_.vote -ge 5 }).Count -gt 0
        if ($status -eq 'revisar' -and $approved -and -not $IncludeReviewed) { $status = 'aprovado' }
        $act = $null; $newSince = ''
        $wasReviewed = $approved -or $reviewed.ContainsKey($key)
        if ($status -eq 'revisar' -and $me[$r.org]) {
          try { $act = Get-LastActivity "$projUrl/_apis/git/repositories/$repoEsc/pullRequests/$($p.pullRequestId)" $p.createdBy.id $me[$r.org] }
          catch { Write-Output "[aviso] Nao consegui ler votos e comentarios do PR $($p.pullRequestId): ele continua na lista. $($_.Exception.Message)" }
        }
        if ($act) {
          $authorLast = if ($act.push -gt $act.reply) { $act.push } else { $act.reply }
          # A revisao feita por esta skill vale como acao do dono do PAT, desde que seja do commit atual.
          $local = [DateTime]::MinValue
          if ($reviewed.ContainsKey($key) -and $sha -and $reviewed[$key].commit -eq $sha -and $reviewed[$key].reviewedAt) { $local = ([DateTime]$reviewed[$key].reviewedAt).ToUniversalTime() }
          if ($act.action) { $wasReviewed = $true }
          if ($act.review -gt $authorLast) { if (-not $IncludeReviewed) { $status = 'aguardando-autor' } }
          elseif ($local -gt $authorLast) { if (-not $IncludeReviewed) { $status = 'revisado' } }
          elseif ($wasReviewed) {
            $lastReview = if ($act.review -gt $local) { $act.review } else { $local }
            $newSince = if ($act.push -gt $lastReview) { 'commit' } else { 'resposta' }
          }
        }
        elseif ($status -eq 'revisar' -and -not $IncludeReviewed -and $reviewed.ContainsKey($key) -and $sha -and $reviewed[$key].commit -eq $sha) { $status = 'revisado' }
        $prs += [pscustomobject][ordered]@{
          num = 0; id = $p.pullRequestId; status = $status; repo = $r.name; title = $p.title
          author = $p.createdBy.displayName
          created = $created.ToString('yyyy-MM-dd'); ageDays = [int][Math]::Floor(([DateTime]::UtcNow - $created).TotalDays)
          source = $p.sourceRefName -replace '^refs/heads/', ''; target = $p.targetRefName -replace '^refs/heads/', ''
          commit = $sha; previouslyReviewed = $wasReviewed; newSinceReview = $newSince
          lastReviewAction = $(if ($act) { $act.action } else { '' })
          lastReviewAt = $(if ($act -and $act.action) { $act.review.ToString('s') + 'Z' } else { '' })
          url = "$projUrl/_git/$repoEsc/pullrequest/$($p.pullRequestId)"
          windowDays = $r.days; repoNotes = $r.notes
        }
      }
      $skip += 100
    } while (@($page.value).Count -eq 100)
    foreach ($a in $r.authors) {
      # Id vem da tabela, sem risco de grafia; so nome ou e-mail digitado merece o aviso.
      if (-not $labels[$a] -and -not $found.ContainsKey($a)) { Write-Output "[aviso] Nenhum PR aberto de '$a' em $($r.name). Se esperava algum, confira a grafia." }
    }
  }
  catch { $failures += [pscustomobject]@{ repo = $r.name; error = $_.Exception.Message } }
}

# ---------- saida ----------
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$prs = @($prs | Sort-Object repo, id)
$list = @($prs | Where-Object { $_.status -eq 'revisar' } | Sort-Object id)
for ($i = 0; $i -lt $list.Count; $i++) { $list[$i].num = $i + 1 }
$result = [ordered]@{ generatedAt = (Get-Date).ToString('s'); repositories = @($repos | Select-Object name, days, authors); failures = @($failures); pullRequests = $prs }
$outPath = Join-Path $OutDir 'prs.json'
[IO.File]::WriteAllText($outPath, ($result | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))

# Titulo e autor vem do PR: sem escapar, um titulo com HTML rodaria na lista.
function Encode([string]$text) { return [Net.WebUtility]::HtmlEncode($text) }
$pickPath = Join-Path $OutDir 'selecao.html'
$rows = foreach ($p in $list) {
  $note = ''
  if ($p.previouslyReviewed) {
    $why = switch ($p.newSinceReview) { 'commit' { ', com commit novo' } 'resposta' { ', com resposta do autor' } default { '' } }
    $note = " <span style='color:var(--text-secondary)'>(j&aacute; revisado$why)</span>"
  }
  '<tr><td><input type="checkbox" id="pr{0}" data-num="{0}" value="{1}" aria-label="PR {1}"></td><td><label for="pr{0}">{0}</label></td><td><a href="{2}">{1}</a></td><td>{3}</td><td>{4}{5}</td><td>{6}</td><td>{7} d</td></tr>' -f $p.num, $p.id, (Encode $p.url), (Encode $p.repo), (Encode $p.title), $note, (Encode $p.author), $p.ageDays
}
if ($list) {
  $template = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\assets\selecao.modelo.html'), [Text.Encoding]::UTF8)
  [IO.File]::WriteAllText($pickPath, $template.Replace('{{LINHAS}}', ($rows -join "`n")), (New-Object Text.UTF8Encoding $false))
}
elseif (Test-Path $pickPath) { Remove-Item $pickPath }

Write-Output "REPOSITORIOS:$($repos.Count) FALHAS:$($failures.Count)"
foreach ($s in 'revisar', 'aprovado', 'aguardando-autor', 'revisado', 'proprio', 'draft', 'outro-autor', 'antigo') { Write-Output ("{0}: {1}" -f $s, @($prs | Where-Object { $_.status -eq $s }).Count) }
foreach ($f in $failures) { Write-Output "[falha] $($f.repo): $($f.error)" }
Write-Output "PRS:$outPath"
if ($list) { Write-Output "SELECAO:$pickPath" }
