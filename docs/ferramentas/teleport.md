# Teleport

## O que é

Plataforma de acesso: as pessoas entram no cluster (e no SSH dos nós) pelo Teleport, com SSO,
MFA, sessões curtas e gravação de tudo o que fizeram.

## Por que está aqui

No incidente, o atacante usou credenciais de cluster-admin copiadas de um nó. Com o Teleport,
ninguém precisa de kubeconfig de longa duração: cada sessão é autenticada, tem prazo e fica
registrada.

## Onde está

| O quê | Arquivo |
|---|---|
| Agente no cluster (`teleport-kube-agent` 18.11.14) | `clusters/dev/base/security/teleport/release.yaml` |
| Roles do Teleport | `governance/teleport/roles.yaml` (`tctl create -f`) |
| Token de join | `governance/teleport/join-token.yaml` |
| RBAC dos grupos de plataforma | `governance/kubernetes/baseline/platform-rbac.yaml` |
| RBAC dos grupos de app | gerado pelo [Kyverno](kyverno.md) no onboarding |

O Auth e o Proxy do Teleport ficam **fora do cluster**, numa VM própria. Se o cluster cair, o
acesso aos nós continua.

## Como funciona aqui

- O agente abre uma conexão **de saída** até o Proxy; não há porta aberta no cluster.
- **Join sem segredo** (método `kubernetes`): o agente prova quem é com o token da própria SA.
- Cada role do Teleport entrega um **grupo** do Kubernetes; o que o grupo pode fazer é RBAC no
  cluster:

| Grupo | Onde é definido | Permissões |
|---|---|---|
| `teleport:<ns>:view` | Role `<ns>-view` (Kyverno) | logs, describe, eventos, status, configs (sem Secrets) |
| `teleport:<ns>:dev` | Role `<ns>-dev` (Kyverno) | `view` + exec, port-forward, restart, pods e jobs de debug (sem Secrets) |
| `teleport:<ns>:admin` | ClusterRole `admin`, RoleBinding `<ns>-admin-binding` (Kyverno) | tudo no namespace |
| `teleport:platform:view` | `platform-rbac.yaml` | leitura do cluster inteiro, sem Secrets |
| `teleport:platform:admin` | `platform-rbac.yaml` | `cluster-admin` (break-glass) |

- Sessões de no máximo 8h, MFA por sessão. `platform-admin` só por Access Request aprovado por
  outra pessoa, com TTL de 1h.

## Ativar

1. Preencha `proxyAddr` e `teleportClusterName` em `release.yaml`.
2. Crie o token de join no Teleport (instruções em `governance/teleport/join-token.yaml`).
3. Aplique as roles: `tctl create -f governance/teleport/roles.yaml`.
4. Remova `suspend: true` do HelmRelease.

Enquanto estiver suspenso, o HelmRelease `teleport-kube-agent` aparece sem status no
`make status`. Isso é esperado.

## Pendências

- Ativar o agente (será validado no klusterlab de 9 nós).
- Publicar o [Policy Reporter](policy-reporter.md) como Teleport App Access.
