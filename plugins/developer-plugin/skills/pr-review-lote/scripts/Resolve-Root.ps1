<#
.SYNOPSIS
  Escolhe a pasta raiz dos dados da pr-review-lote. Usado por Get-OpenPrs.ps1 e Invoke-InRepo.ps1.

.DESCRIPTION
  Ordem:
    1. -DataDir informado.
    2. Pasta atual, ou uma acima dela, que ja seja raiz (tem um repositorios.md com "Dias padrao").
    3. Pasta atual, se for uma pasta escolhida pelo usuario. Nao contam: a pasta temporaria que o app
       cria quando a sessao esta em "Nenhuma pasta", a pasta do usuario, a raiz de um disco, pastas do
       Windows e do .claude, e repositorios git (relatorios e clones nao devem entrar num commit).
    4. Variavel de ambiente PR_REVIEW_DIR.
    5. <usuario>\pr-review-lote.

.NOTES
  Arquivo em ASCII puro: o PowerShell 5.1 le .ps1 sem BOM como ANSI.
#>
function Get-FallbackRoot {
  if ($env:PR_REVIEW_DIR) {
    return [pscustomobject]@{ Path = [IO.Path]::GetFullPath($env:PR_REVIEW_DIR).TrimEnd('\'); Origin = 'variavel PR_REVIEW_DIR' }
  }
  return [pscustomobject]@{ Path = Join-Path $env:USERPROFILE 'pr-review-lote'; Origin = 'pasta padrao' }
}

function Test-IsRoot([string]$dir) {
  $f = Join-Path $dir 'repositorios.md'
  return (Test-Path -LiteralPath $f -PathType Leaf) -and ([IO.File]::ReadAllText($f) -match 'Dias padr\S+o')
}

function Resolve-Root([string]$DataDir) {
  $cwd = (Get-Location -PSProvider FileSystem).ProviderPath
  if ($DataDir) {
    if (-not [IO.Path]::IsPathRooted($DataDir)) { $DataDir = Join-Path $cwd $DataDir }
    return [pscustomobject]@{ Path = [IO.Path]::GetFullPath($DataDir).TrimEnd('\'); Origin = 'informada' }
  }

  $parents = @()
  $d = [IO.DirectoryInfo]$cwd
  while ($d) { $parents += $d.FullName; $d = $d.Parent }
  foreach ($p in $parents) { if (Test-IsRoot $p) { return [pscustomobject]@{ Path = $p.TrimEnd('\'); Origin = 'pasta da sessao' } } }

  $fallback = Get-FallbackRoot
  $here = $cwd.TrimEnd('\')
  $why = ''
  if ($cwd -match '\\scratch-workspaces\\') { $why = 'sessao sem pasta' }
  elseif ($parents.Count -eq 1) { $why = 'raiz de disco' }
  elseif ($here -ieq $env:USERPROFILE.TrimEnd('\')) { $why = 'pasta do usuario' }
  elseif ("$here\".StartsWith("$env:SystemRoot\", 'OrdinalIgnoreCase') -or $here -match '\\\.claude(\\|$)') { $why = 'pasta de sistema' }
  elseif ($parents | Where-Object { Test-Path -LiteralPath (Join-Path $_ '.git') }) { $why = 'a pasta da sessao e um repositorio git' }
  if ($why) { $fallback.Origin += " ($why)"; return $fallback }
  return [pscustomobject]@{ Path = $here; Origin = 'pasta da sessao' }
}

# Raiz nova: aproveita a lista e o historico da raiz padrao, para nao recomecar do zero.
function Initialize-Root([string]$root, [string]$template) {
  $config = Join-Path $root 'repositorios.md'
  if (Test-Path -LiteralPath $config) { return }
  New-Item -ItemType Directory -Force -Path $root | Out-Null
  $from = (Get-FallbackRoot).Path
  if ($from -ine $root -and (Test-IsRoot $from)) {
    foreach ($f in 'repositorios.md', 'estado.json') {
      $src = Join-Path $from $f
      if ((Test-Path -LiteralPath $src) -and -not (Test-Path -LiteralPath (Join-Path $root $f))) { Copy-Item -LiteralPath $src (Join-Path $root $f) }
    }
    Write-Output "CONFIG_COPIADA_DE:$from"
  }
  else {
    Copy-Item -LiteralPath $template $config
    Write-Output "CONFIG_CRIADA:$config"
  }
}
