# Policy Reporter

## O que é

Interface web que lê os PolicyReports gerados pelo [Kyverno](kyverno.md) e mostra, por
namespace e por política, o que está em conformidade e o que viola as regras.

## Por que está aqui

As políticas em modo background não bloqueiam o que já existe: elas registram. Sem um painel,
essas violações ficam escondidas em recursos `PolicyReport`.

## Onde está

| O quê | Arquivo |
|---|---|
| Instalação (chart 3.11.2, namespace `kyverno`) | `governance/kubernetes/reporting/policy-reporter.yaml` |

Aplicado na fase `01-governance-policies`.

## Como funciona aqui

- UI e plugin do Kyverno ligados.
- **Sem Ingress, de propósito.** O painel mostra a postura de segurança do cluster inteiro.

## Operação

```bash
make policy-report     # port-forward; abra http://localhost:8082
make policy-violations # o mesmo resumo, no terminal
```

## Pendências

- Publicar como Teleport App Access (autenticado e auditado) quando o agente do
  [Teleport](teleport.md) estiver ativo. Nunca como Ingress público.
