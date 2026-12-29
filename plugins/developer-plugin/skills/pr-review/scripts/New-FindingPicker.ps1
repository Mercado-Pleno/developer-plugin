<#
.SYNOPSIS
  Gera a lista de achados com caixas de marcar a partir do relatorio da pr-review.

.DESCRIPTION
  Le o relatorio (markdown) e grava um HTML com uma caixa por item que pode virar comentario:
    H, M, L, S - cada topico (H.1, M.2); os subtopicos acompanham o topico
    A          - so os itens parciais, ausentes ou a confirmar que nao remetem a outro achado
  Ficam fora os itens (resolvido ...), (descartado ...), (movido para ...) e "Nenhum achado".
  (resolvido em parte) continua na lista.
  Imprime ACHADOS:<quantidade> e, havendo algum, SELECAO:<arquivo>.

.PARAMETER Report
  Caminho do relatorio.

.PARAMETER OutFile
  Onde gravar o HTML. Padrao: achados.html na pasta do relatorio.

.NOTES
  Arquivo em ASCII puro: o PowerShell 5.1 le .ps1 sem BOM como ANSI.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Report,
  [string]$OutFile
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $Report)) { Write-Error "Relatorio nao encontrado: $Report"; exit 1 }
$Report = (Resolve-Path -LiteralPath $Report).Path
if (-not $OutFile) { $OutFile = Join-Path (Split-Path $Report) 'achados.html' }

# O texto cita o codigo e a descricao do PR: sem escapar, HTML dali rodaria na lista.
function Format-Text([string]$text) {
  $safe = [Net.WebUtility]::HtmlEncode(($text -replace '\*\*', ''))
  return [regex]::Replace($safe, '`([^`]+)`', '<code>$1</code>')
}

$titles = [ordered]@{ H = 'Prioridade alta'; M = 'Prioridade m&eacute;dia'; L = 'Prioridade baixa'; S = 'Melhorias sugeridas'; A = 'Ader&ecirc;ncia ao WI' }
$items = @{}
foreach ($k in $titles.Keys) { $items[$k] = @() }
# Parcial, ausente e a confirmar.
$pending = '^(' + [char]0x26A0 + '|' + [char]0x274C + '|' + [char]0x2753 + ')'
$prId = ''
$inCode = $false
foreach ($l in [IO.File]::ReadAllLines($Report, [Text.Encoding]::UTF8)) {
  if ($l -match '^\s*```') { $inCode = -not $inCode; continue }
  if ($inCode) { continue }
  if (-not $prId -and $l -match '^# .*\bPR (\d+)\b') { $prId = $Matches[1] }
  if ($l -cnotmatch '^([AHMLS])((?:\.\d+)+)\.\s+(.+)$') { continue }
  $section = $Matches[1]; $code = $Matches[1] + $Matches[2]; $text = $Matches[3].Trim()
  $depth = $code.Split('.').Count - 1
  if ($text -match '\((resolvido(?! em parte)|descartado|movido para )[^)]*\)' -or $text -match '^Nenhum') { continue }
  if ($section -eq 'A') { if ($text -notmatch $pending -or $text -cmatch '\bver [HMLS]\.\d') { continue } }
  elseif ($depth -ne 1) { continue }
  $items[$section] += [pscustomobject]@{ code = $code; text = $text }
}

$total = 0
$html = foreach ($k in $titles.Keys) {
  if (-not $items[$k]) { continue }
  $total += $items[$k].Count
  '<tbody><tr><th><input type="checkbox" data-group="{0}" aria-label="Marcar todos: {1}"></th><th colspan="2">{1}</th></tr>' -f $k, $titles[$k]
  foreach ($i in $items[$k]) {
    '<tr><td><input type="checkbox" id="i-{0}" value="{0}" aria-label="{0}"></td><td><label for="i-{0}">{0}</label></td><td>{1}</td></tr>' -f $i.code, (Format-Text $i.text)
  }
  '</tbody>'
}

Write-Output "ACHADOS:$total"
if (-not $total) { if (Test-Path -LiteralPath $OutFile) { Remove-Item -LiteralPath $OutFile }; exit 0 }
# Sem PR (modo local) nao ha onde comentar: a lista so informa a escolha.
$prefix = if ($prId) { "Comentar no PR $prId" } else { 'Itens escolhidos' }
$button = if ($prId) { 'Comentar selecionados' } else { 'Usar selecionados' }
$template = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\assets\achados.modelo.html'), [Text.Encoding]::UTF8)
$page = $template.Replace('{{PREFIXO}}', $prefix).Replace('{{BOTAO}}', $button).Replace('{{LINHAS}}', ($html -join "`n"))
[IO.File]::WriteAllText($OutFile, $page, (New-Object Text.UTF8Encoding $false))
Write-Output "SELECAO:$OutFile"
