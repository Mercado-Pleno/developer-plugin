# Repositórios do pr-review-lote

Altere por `/pr-review-lote config` ou edite aqui: a mudança vale já na próxima execução.

- Dias padrão: 15

Cada repositório é uma linha da tabela, como neste exemplo:
`| [Pedidos.Api](https://dev.azure.com/minha-org/meu-projeto/_git/Pedidos.Api) | 30 | 1, 2 | atenção às migrations |`

- `Dias`: vazio usa o padrão.
- `Autores`: ids da tabela de autores, nomes ou e-mails, separados por vírgula. Vazio revisa PRs de
  qualquer autor; preenchido, só os dos autores da lista.
- `Observações`: texto livre que orienta a revisão daquele repositório.

As seções são só para organizar: crie, renomeie ou junte como preferir, mantendo o cabeçalho de cada
tabela.

## Código

| Repositório | Dias | Autores | Observações |
|---|---|---|---|

## Banco de dados

| Repositório | Dias | Autores | Observações |
|---|---|---|---|

## Autores

O `Id` é o que se usa na coluna `Autores` acima. Um autor novo recebe o próximo número; ao mudar um id,
troque-o também nos repositórios.

| Id | Nome | E-mail |
|---|---|---|
