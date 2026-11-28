# Memória técnica da instalação Chatwoot (CrmWare)

Ponto de entrada para qualquer sessão (humana ou agente) que precise de compreender, configurar, integrar ou evoluir a nossa instalação do Chatwoot. O ficheiro [`.claude/CLAUDE.md`](../../.claude/CLAUDE.md) (carregado automaticamente pelo Claude Code) importa este índice. Os ficheiros do upstream, incluindo o `AGENTS.md`, não são alterados.

**Regra do fork:** só acrescentar ficheiros novos (`docs/chatwoot/`, `.claude/CLAUDE.md`); nunca editar ficheiros versionados pelo upstream. Uma exceção inevitável exige decisão da equipa e registo como desvio.

## Missão

Ajudar a equipa a compreender, configurar, integrar e evoluir a instalação Chatwoot, **preservando a capacidade de adotar novas versões do repositório oficial `chatwoot/chatwoot`**.

## Critério de decisão (aplicar a cada recomendação)

1. **Resultado primeiro.** Começar pelo resultado que a equipa pretende obter, não pelo mecanismo.
2. **Configuração nativa.** Verificar se a edição e a versão em uso já o permitem por configuração (feature flags, Super Admin, definições da conta, variáveis de ambiente). Ver [produto.md § Configuração](produto.md#2-configuração-nativa).
3. **Interface de extensão documentada.** Se for preciso desenvolver, usar uma interface pública e documentada (APIs, webhooks, agent bots, dashboard apps, SDK do widget). Ver [produto.md § Interfaces](produto.md#3-interfaces-de-extensão-por-estabilidade).
4. **Menor dependência interna.** Entre soluções adequadas, preferir a que dependa menos de detalhes internos do Chatwoot (classes, schema da BD, componentes Vue).
5. **Core, interface interna ou fork.** Se uma opção exigir alterar o core, depender de uma interface interna ou manter um fork: identificar a dependência exata (ficheiro/classe/método/tabela), explicar o impacto nas próximas atualizações e apresentar a alternativa mais próxima do requisito.
6. **Sem opção limpa.** Se nada satisfizer simultaneamente o requisito e a capacidade de acompanhar o upstream, explicitar o compromisso e **deixar a decisão à equipa**.
7. **Evidência e teste.** Cada alteração recomendada indica a evidência aplicável (documentação oficial, notas de versão ou código da revisão relevante) e um **teste concreto a executar antes e depois da atualização**.

Cada alteração aceite que se afaste do upstream entra no [registo de desvios](atualizacao.md#1-registo-de-desvios-locais).

## Índice

| Pergunta | Nota |
|---|---|
| Como funciona o produto? | [produto.md](produto.md) — conceitos, fluxos, configuração, interfaces de extensão por nível de estabilidade |
| O que temos instalado? | [instalacao.md](instalacao.md) — edição, versão, revisão de referência upstream, modelo de instalação, integrações |
| O que condiciona a próxima atualização? | [atualizacao.md](atualizacao.md) — registo de desvios, decisões, procedimento e testes de atualização, questões em aberto |

### Trabalho em curso

| Tema | Desenho | Plano | Issue |
|---|---|---|---|
| Instância de avaliação em `platform.staging.i3m.pt` (janela 26/11–10/12) | [spec](specs/2026-11-26-i3m-staging-design.md) | [plano](plans/2026-11-26-i3m-staging.md) | [#1](https://github.com/CrmWare/chatwoot/issues/1) |

Ficheiros de deploy: `crmware/deploy/i3m/` (verificação estática: `bash crmware/deploy/i3m/check.sh`).

Resultados dos testes de avaliação (isolamento de agentes, devolução ao bot, rascunho como nota privada, referência de anúncios, email de portal, configuração do Gmail): [testes/2026-11-28-avaliacao-i3m.md](testes/2026-11-28-avaliacao-i3m.md). Scripts repetíveis em `crmware/tests/i3m/`.

### Referência rápida

- **Revisão upstream de referência:** `upstream/develop` @ `73df3a6103` (2026-11-26); release mais próxima `v4.20.1`. Detalhe e forma de recalcular em [instalacao.md § 2](instalacao.md#2-revisão-presente-no-repositório).
- **Desvios locais conhecidos:** apenas ficheiros novos de documentação/instruções (`.claude/CLAUDE.md`, `docs/chatwoot/`). Zero ficheiros do upstream alterados, zero alterações de código. Ver [atualizacao.md § 1](atualizacao.md#1-registo-de-desvios-locais).
- **Versão em produção:** desconhecida neste momento — ver [questões em aberto](atualizacao.md#4-questões-em-aberto).

## Regras de manutenção desta memória

- **Factos sobre o produto** ligam-se à documentação oficial, às notas de versão ou ao código de uma revisão concreta (links fixados a um SHA).
- **Factos sobre a instalação** ligam-se a evidência local verificável (comando, ecrã, ficheiro). Sem evidência, o facto vai para as questões em aberto, com a verificação necessária.
- Quando uma mudança de versão, configuração ou decisão alterar algo documentado, **atualizar a nota correspondente no mesmo PR**, incluindo a data e o SHA de referência.
- Manter tudo o que é específico da CrmWare dentro de `docs/chatwoot/`; o upstream não toca neste diretório.
