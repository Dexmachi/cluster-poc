# Kyverno

## O que é

Motor de políticas do Kubernetes. Fica no caminho de toda requisição à API (admission webhook)
e pode **bloquear**, **alterar** ou **gerar** recursos. Também varre o cluster em background e
registra o que viola as regras (PolicyReports).

## Por que está aqui

No incidente de dez/2026, a escalada passou por pods com `hostPath`, `hostNetwork` e SAs com
poder demais. O Kyverno é a camada que impede isso para quem não é cluster-admin e que
configura cada namespace novo com isolamento por padrão.

## Onde está

| O quê | Arquivo |
|---|---|
| Instalação (chart 3.10.0, Kyverno 1.20) | `clusters/dev/base/platform/governance/kyverno/release.yaml` |
| Políticas | `governance/kubernetes/policies/` |
| RBAC do Kyverno (sem `cluster-admin`) | `governance/kubernetes/baseline/kyverno-rbac.yaml` |
| Painel | [Policy Reporter](policy-reporter.md) |

## Como funciona aqui

As políticas usam os tipos **CEL** do Kyverno 1.20 (`policies.kyverno.io/v1`):
`ValidatingPolicy`, `MutatingPolicy` e `GeneratingPolicy`. O antigo `ClusterPolicy`
(`kyverno.io/v1`) não é mais aceito pelo chart 3.10.

| Arquivo | Política | Tipo | O que faz |
|---|---|---|---|
| `policy-onboarding.yaml` | `auto-namespace-onboarding` | Generating | Em todo namespace de aplicação novo: NetworkPolicy `default-isolation`, Roles `<ns>-view` e `<ns>-dev`, RoleBindings para `teleport:<ns>:view/dev/admin` e para o `apps-deployer` |
| `policy-onboarding.yaml` | `cross-namespace-traffic` | Generating | Label `allow-traffic-from: <origem>` no namespace gera o ingress no destino e o egress na origem |
| `policy-pod-security.yaml` | `default-psa-restricted` | Mutating | Põe PSA `restricted` em namespaces de aplicação que não declararam nível |
| `policy-pod-security.yaml` | `deny-psa-downgrade` | Validating | Bloqueia PSA `privileged` em namespace de aplicação (o mínimo é `baseline`) |
| `policy-pod-security.yaml` | `pod-placement-hardening` | Validating | Pods de app não podem usar `nodeName` nem tolerar taints de control-plane |
| `policy-pod-defaults.yaml` | `pod-security-defaults` | Mutating | Preenche nos pods de app o que o PSA `restricted` exige e o chart não declarou (`runAsNonRoot`, seccomp, `allowPrivilegeEscalation: false`, `drop: [ALL]`) e desliga o token de SA (tirando o volume já injetado), salvo annotation `security.lappis.rocks/sa-token`. Ver [charts de terceiros](../charts-de-terceiros.md) |
| `policy-nodeport.yaml` | `nodeport-preserve-source-ip` | Mutating | Services NodePort/LoadBalancer de app recebem `externalTrafficPolicy: Local`, para a NetworkPolicy por IP de origem funcionar |
| `policy-layers.yaml` | `enforce-semantic-layers` | Validating | Só os controladores autorizados criam workloads (Pod, Job, CronJob, Deployment...) nos namespaces de sistema |
| `policy-serviceaccount-token.yaml` | `require-no-sa-token-automount` | Validating | Pods de app sem token de SA (campo `automountServiceAccountToken` e volume de token), salvo annotation `security.lappis.rocks/sa-token` no pod |
| `policy-flux-tenancy.yaml` | `flux-apps-tenancy` | Validating | HelmRelease de app não troca de SA, não instala em namespace de sistema, `storageNamespace` = `targetNamespace` |
| `policy-flux-tenancy.yaml` | `flux-apps-namespaces` | Validating | O `apps-deployer` não cria nem altera namespaces de sistema |
| `policy-ingress-auth.yaml` | `require-ingress-auth-decision` | Validating | Toda rota declara `security.lappis.rocks/auth` ou `security.lappis.rocks/public` |
| `policy-images.yaml` | `disallow-mutable-image-tags` | Validating | Imagem precisa de tag ou digest, e nunca `:latest` |

### Namespaces de sistema

As políticas tratam estes 13 namespaces como de plataforma (não recebem onboarding e ficam
protegidos por `enforce-semantic-layers`):

`kube-system`, `kube-public`, `kube-node-lease`, `default`, `flux-system`, `kyverno`,
`rook-ceph`, `cert-manager`, `traefik`, `openbao`, `velero`, `teleport`, `cilium-secrets`.

O PSA de cada um fica fixo em `governance/kubernetes/baseline/namespaces.yaml`. Um namespace de
plataforma novo precisa entrar **nos dois lugares** (namespaces.yaml e as listas das políticas),
senão o Kyverno o trata como app e gera RBAC e NetworkPolicy nele.

### Detalhes do CEL que já morderam

- `matchConditions` valem na admissão **e** no scan em background; `objectSelector` só na
  admissão. Exclusões que precisam valer nos relatórios vão em `matchConditions`.
- Políticas que dependem de `request.userInfo` (quem fez a requisição) desligam o background
  (`evaluation.background.enabled: false`), porque no scan não existe requisição.
- `autogen.podControllers` gera variantes da regra para Deployment/StatefulSet/Job. Onde a
  política já lista os tipos, o autogen fica desligado.
- No autogen, `object.metadata` continua sendo o do Deployment, não o do pod. Regras que
  dependem de annotation do pod (exceção do `sa-token`) rodam só nos pods, sem autogen.
- O admission plugin de ServiceAccount do Kubernetes roda **antes** dos webhooks: quando ele
  vê um pod sem `automountServiceAccountToken`, já injeta o volume `kube-api-access-*`. Gravar
  `false` depois não desmonta nada; a `pod-security-defaults` remove o volume também.
- `MutatingPolicy` com `ApplyConfiguration` não escreve listas atômicas (ex.:
  `capabilities.drop`): isso vai por `JSONPatch`. Um erro de avaliação numa MutatingPolicy
  recusa o pod, então toda mudança nelas precisa de teste num cluster de lab.
- As GeneratingPolicies usam `synchronize` (apagar a política ou o gatilho apaga os gerados) e
  `generateExisting` (aplica em namespaces que já existiam).
- O reports-controller precisa de permissão de leitura em cada tipo que as políticas olham.
  Os CRDs do Traefik ganharam um ClusterRole agregado em `kyverno-rbac.yaml`.

### Exceções

Ficam explícitas no Git; a lista está em
[`governance/README.md` › Exceções](../../governance/README.md#exceções).

## Operação

```bash
make policy-violations                        # resumo por namespace
make policy-report                            # painel em http://localhost:8082
kubectl get validatingpolicies,mutatingpolicies,generatingpolicies
kubectl get policyreports -A
```

Depois de mudar o RBAC do reports-controller, os relatórios só refazem no próximo scan. Para
forçar, mude uma annotation da política.

## Pendências

- `ImageValidatingPolicy` com cosign está comentada em `policy-images.yaml` até o CI assinar as
  imagens.
- Um cluster-admin pode apagar as políticas. Elas protegem contra identidades com permissão
  parcial (SAs comprometidas, grupos do Teleport), não contra cluster-admin.
