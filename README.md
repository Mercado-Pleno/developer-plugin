# developer-plugin

Plugin do Claude Code, em português, para revisar Pull Requests do Azure DevOps.

| Skill | O que faz |
|---|---|
| `pr-review` | Revisa um PR (ou a branch local) contra o Work Item: critérios de aceite, DoD, bugs, segurança e testes. |
| `pr-review-lote` | Aplica a `pr-review` aos PRs abertos nos últimos dias numa lista de repositórios. |

## Instalação

Requer Windows PowerShell 5.1 ou superior e git.

1. Crie um PAT no Azure DevOps com os escopos **Code (Read & Write)** e **Work Items (Read)** e
   guarde-o na variável de ambiente de usuário `AZURE_DEVOPS_PAT`. Reabra o terminal depois.
2. Instale o plugin:

```powershell
claude plugin marketplace add Mercado-Pleno/developer-plugin
```

```powershell
claude plugin install developer-plugin@mercado-pleno
```

Para atualizar:

```powershell
claude plugin marketplace update mercado-pleno
```

```powershell
claude plugin update developer-plugin@mercado-pleno
```

## Uso

```
/developer-plugin:pr-review 12345
/developer-plugin:pr-review-lote
/developer-plugin:pr-review-lote inline
/developer-plugin:pr-review-lote config
```

Ou em linguagem natural: "revisa os PRs abertos", "adiciona este repositório na lista de review",
"revisa os PRs dos últimos 30 dias".

A `pr-review-lote` primeiro mostra os PRs disponíveis e pergunta quais revisar; nada é analisado antes da
sua escolha. No app desktop, dá para marcar os PRs em caixas na própria lista; em qualquer lugar, responda
pelo `#Id` da lista ou pelo número do PR.

PR com a sua aprovação ativa não aparece na lista. Nos demais, depois que você vota ou comenta, o PR sai da
lista até o autor enviar commit ou responder. Só contam as suas ações (as do dono do PAT): PR
revisado por um colega continua na sua lista.

Cada PR gera um relatório completo e independente em `<data>/PR-<id>-<repositório>/`, e
no fim sai um resumo de todos. No app desktop, cada PR é revisado numa sessão própria, onde dá para tirar
dúvidas e escolher os comentários. Com `inline`, ou no terminal, tudo fica na mesma conversa. Para
aprofundar só um, peça depois da revisão: "abre uma sessão para o PR 12345".

### Onde ficam os arquivos

Na pasta selecionada na sessão do Claude Code. Crie uma pasta só para as revisões e abra a sessão nela:
os relatórios ficam organizados por data e PR e abrem direto no painel de arquivos.

Sem pasta selecionada, ou se ela for um repositório git, vale a variável de ambiente
`PR_REVIEW_DIR` e, sem ela, a pasta `pr-review-lote` do usuário. Nesse caso, aceite o acesso à pasta
quando a skill pedir.

### Configurar os repositórios

`/developer-plugin:pr-review-lote config` mostra a tabela de repositórios e pergunta o que incluir, excluir
ou mudar. Também vale pedir direto: "adiciona o repo X", "tira o Y", "muda o Z para 30 dias",
"no W só os PRs da Maria".

A tabela fica em `repositorios.md`, na mesma pasta dos relatórios, criada na primeira execução, e pode
ser editada à mão. `Dias` vazio usa o padrão, e `Autores` vazio revisa PRs de qualquer autor. Os
autores podem ser ids da tabela no fim do arquivo, nomes ou e-mails:

```markdown
- Dias padrão: 15

## Código

| Repositório | Dias | Autores | Observações |
|---|---|---|---|
| [Clientes.App](https://dev.azure.com/minha-org/meu-projeto/_git/Clientes.App) | 30 | | |
| [Pedidos.Api](https://dev.azure.com/minha-org/meu-projeto/_git/Pedidos.Api) | | | |

## Banco de dados

| Repositório | Dias | Autores | Observações |
|---|---|---|---|
| [Pedidos.Database](https://dev.azure.com/minha-org/meu-projeto/_git/Pedidos.Database) | | 1, 2 | atenção às migrations |

## Autores

| Id | Nome | E-mail |
|---|---|---|
| 1 | João Lima | joao.lima@exemplo.com |
| 2 | Maria Souza | maria.souza@exemplo.com |
```

No app desktop, os achados do relatório vêm com caixas de marcar para você escolher o que comentar; em
qualquer lugar, responda com os códigos (`H.1, M.2`). Os comentários só são
publicados no PR depois da sua confirmação, e em nome do dono do PAT.

### Votar no PR

As skills também aprovam, aprovam com sugestões, marcam como aguardando o autor, rejeitam ou resetam o seu
voto, mas só quando você pede de forma explícita: "aprova o PR 12345", "reseta meu voto no 12345". Se o PR recebeu commit depois da revisão, o
voto é recusado e você decide o que fazer.

## Contribuindo

Este repositório é público. Não inclua nomes de organização, projetos, repositórios, pessoas, URLs
internas, números de PR ou Work Item, trechos de código da empresa nem tokens. Nos exemplos, use
valores fictícios. A lista de repositórios e os relatórios ficam só na máquina de cada pessoa.

## Licença

[MIT](LICENSE).
