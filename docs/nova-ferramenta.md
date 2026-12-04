# Ferramenta nova no cluster

Passo a passo para instalar uma **ferramenta de plataforma**: operadores, monitoramento, storage,
S3, IdP, qualquer coisa que o cluster inteiro usa. Para publicar uma **aplicação** (Airflow,
Superset, uma app própria), o caminho é outro e mais simples: [app-template](ferramentas/app-template.md)
ou [charts de terceiros](charts-de-terceiros.md).

1. [Plataforma ou app?](#1-plataforma-ou-app)
2. [Visão geral do fluxo](#2-visão-geral-do-fluxo)
3. [Escolher a fase](#3-escolher-a-fase)
4. [Arquivos da ferramenta](#4-arquivos-da-ferramenta)
5. [Namespace e Pod Security](#5-namespace-e-pod-security)
6. [Registrar o namespace nas policies](#6-registrar-o-namespace-nas-policies)
7. [Rede](#7-rede)
8. [Segredos](#8-segredos)
9. [RBAC](#9-rbac)
10. [CRDs: instalação separada da configuração](#10-crds-instalação-separada-da-configuração)
11. [Testar e subir](#11-testar-e-subir)
12. [Documentar](#12-documentar)
13. [Atualizar e remover](#13-atualizar-e-remover)
14. [Checklist](#14-checklist)
15. [Exemplo completo: kube-prometheus-stack](#15-exemplo-completo-kube-prometheus-stack)

---

## 1. Plataforma ou app?

É **plataforma** se qualquer uma destas for verdade:

| Sinal | Exemplo |
|---|---|
| Instala CRDs | CloudNativePG, MinIO operator, kube-prometheus-stack, spark-operator |
| Cria ClusterRole, ClusterRoleBinding ou webhooks | operadores em geral, Reloader |
| Precisa de `hostNetwork`, `hostPID`, `hostPath` ou privileged | node-exporter, agentes de log (promtail), CSI |
| Roda DaemonSet em todos os nós | node-exporter, coletores |
| Outras apps dependem dela | S3, banco compartilhado, IdP |

Se nada disso vale, é **app**: vai pela fase `05-apps`, sem mexer em policy nenhuma.

A diferença importa porque a fase `05-apps` roda com a SA `apps-deployer`, que só tem `admin`
dentro do namespace da app. Ferramenta de plataforma roda com `helm-controller` e
`kustomize-controller`, que têm poder de cluster, e por isso **passa por revisão de quem cuida
da infra**.

## 2. Visão geral do fluxo

```mermaid
flowchart TD
    A[Ferramenta nova] --> B{Plataforma ou app?}
    B -- app --> APP[05-apps: app-template ou chart de terceiro]
    B -- plataforma --> C[Escolher a fase<br/>ou criar uma]
    C --> D[clusters/dev/base/&lt;camada&gt;/&lt;ferramenta&gt;/<br/>repo + release + kustomization]
    D --> E[Namespace em baseline/namespaces.yaml<br/>com o nível de PSA]
    E --> F[Namespace nas listas de<br/>namespaces de sistema das policies]
    F --> G[NetworkPolicy do namespace]
    G --> H{Tem segredo?}
    H -- sim --> I[Secret cifrado com SOPS<br/>+ decryption na fase]
    H -- não --> J
    I --> J{Tem CRDs usados<br/>por outros arquivos?}
    J -- sim --> K[Separar instalação e configuração<br/>em duas Kustomizations]
    J -- não --> L
    K --> L[RBAC extra: apps usam os CRs?<br/>policies leem os CRs?]
    L --> M[Testar no klab-dev]
    M --> N[Documentar em docs/ferramentas/]
    N --> O[Commit + push: o Flux aplica]
```

Na ordem em que o Flux aplica:

```mermaid
sequenceDiagram
    participant Git
    participant KC as kustomize-controller
    participant HC as helm-controller
    participant Kyv as Kyverno
    participant K8s as API

    Git->>KC: commit novo
    KC->>K8s: 00-governance-baseline (Namespace com PSA)
    KC->>K8s: fase da ferramenta (HelmRepository + HelmRelease)
    HC->>K8s: helm install (CRDs, Deployments...)
    K8s->>Kyv: admissão de cada objeto
    Kyv-->>K8s: namespace de sistema: sem onboarding de app
    KC->>K8s: fase de configuração (CRs da ferramenta)
```

## 3. Escolher a fase

As fases ficam em `clusters/dev/flux-system/`. Cada uma é uma `Kustomization` do Flux, com
`dependsOn` para garantir a ordem.

| Fase | Caminho | O que tem | Use para |
|---|---|---|---|
| `00-governance-baseline` | `governance/kubernetes/baseline` | Namespaces, RBAC base | Só o Namespace e o RBAC da ferramenta (passos 5 e 9) |
| `01-governance` | `clusters/dev/base/platform/governance` | cert-manager, Kyverno | Ferramentas de governança das quais as outras dependem |
| `02-storage-operator` / `02-storage-cluster` | `clusters/dev/base/storage/...` | Rook-Ceph | Storage |
| `03-platform` / `03-platform-config` | `clusters/dev/base/platform/traefik*` | Traefik e a configuração dele | Borda / entrada |
| `04-security` | `clusters/dev/base/security` | OpenBao, Teleport, Velero | Segredos, acesso, backup |
| `05-apps` | `clusters/dev/apps` | Apps | **Não** use para plataforma |

Para uma ferramenta que não cabe em nenhuma (monitoramento, S3, operadores de banco), crie uma
fase nova. O padrão:

```yaml
# clusters/dev/flux-system/03-observability.yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: 03-observability
  namespace: flux-system
spec:
  interval: 2m
  retryInterval: 30s
  path: ./clusters/dev/base/observability
  prune: true
  # Obrigatório em fase de plataforma: sem isto, o Flux (multitenant) usa o apps-deployer,
  # que não tem permissão de cluster, e a fase falha.
  serviceAccountName: kustomize-controller
  # Espera os HelmReleases ficarem Ready antes de liberar quem depende desta fase.
  wait: true
  timeout: 10m
  dependsOn:
    - name: 01-governance-policies   # policies e PSA já valendo
    - name: 02-storage-cluster       # se a ferramenta usa PVC
  # Só se a fase tiver Secrets cifrados (passo 8):
  # decryption:
  #   provider: sops
  #   secretRef:
  #     name: sops-age
  sourceRef:
    kind: GitRepository
    name: flux-system
```

E registre o arquivo em `clusters/dev/flux-system/kustomization.yaml`, na lista `resources`.

Como escolher o `dependsOn`:

| A ferramenta... | Depende de |
|---|---|
| usa PVC | `02-storage-cluster` |
| usa Certificate/Issuer | `01-governance` (cert-manager) |
| é exposta por IngressRoute | `03-platform` (CRDs do Traefik) |
| guarda segredo no OpenBao ou usa o OpenBao | `04-security` |
| precisa que as policies já estejam valendo (quase sempre) | `01-governance-policies` |

Se uma app vai usar a ferramenta (ex.: S3 para o Airflow), acrescente a fase nova ao
`dependsOn` da `05-apps`.

## 4. Arquivos da ferramenta

```
clusters/dev/base/<camada>/<ferramenta>/
├── kustomization.yaml   # lista os arquivos abaixo
├── repo.yaml            # HelmRepository (ou OCIRepository)
├── release.yaml         # HelmRelease
├── networkpolicy.yaml   # passo 7
└── secret-*.yaml        # passo 8, se houver
```

**kustomization.yaml**

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - repo.yaml
  - release.yaml
  - networkpolicy.yaml
```

Proibido referenciar URL remota (`https://raw.githubusercontent.com/...`) em `resources`: o Flux
roda com `--no-remote-bases` e recusa. Baixe o manifest para o repositório, como foi feito com o
RBAC do CSI em `rook-ceph-cluster/csi-rbac.yaml`, e anote de onde veio e qual versão.

**repo.yaml**

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: <ferramenta>
  namespace: flux-system      # sempre no flux-system
spec:
  interval: 1h
  url: https://<repositorio-de-charts>
```

Chart OCI: `OCIRepository` com `ref.tag` fixa, como em
`clusters/dev/flux-system/flux-operator.yaml`.

**release.yaml**

```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: <ferramenta>
  namespace: flux-system      # o objeto fica no flux-system; a ferramenta, no targetNamespace
spec:
  # Obrigatório em plataforma: sem isto, o Flux usa o apps-deployer.
  serviceAccountName: helm-controller
  interval: 15m
  targetNamespace: <namespace>
  install:
    createNamespace: true     # o Namespace também está em namespaces.yaml (passo 5)
    remediation:
      retries: 3
  upgrade:
    remediation:
      retries: 3
  chart:
    spec:
      chart: <chart>
      version: "<versão fixa>"   # nunca intervalo nem "latest"
      sourceRef:
        kind: HelmRepository
        name: <ferramenta>
        namespace: flux-system
  values:
    # Imagens com tag fixa: a policy disallow-mutable-image-tags vale também nos
    # namespaces de plataforma (só o kube-system fica de fora).
```

Regras que valem para todo HelmRelease de plataforma:

| Regra | Por quê |
|---|---|
| `serviceAccountName: helm-controller` | O Flux é multitenant: o padrão é o `apps-deployer` |
| `HelmRelease` e `HelmRepository` no `flux-system` | O Flux recusa referência entre namespaces (`--no-cross-namespace-refs`) |
| `version` fixa | Atualização é decisão explícita, revisada no merge request |
| Values comentados | Quem lê o arquivo entende por que cada valor está ali (veja `traefik-release.yaml`) |
| Ferramenta desligada (pendente de dependência) | `suspend: true` e comentário dizendo o que falta, como no `teleport/release.yaml` |

## 5. Namespace e Pod Security

Todo namespace de plataforma é declarado em `governance/kubernetes/baseline/namespaces.yaml`,
com o nível de PSA **explícito**:

```yaml
---
apiVersion: v1
kind: Namespace
metadata:
  name: <namespace>
  annotations:
    # Tirar a ferramenta do Git não apaga o namespace (e o que tem dentro) por engano.
    kustomize.toolkit.fluxcd.io/prune: disabled
  labels:
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/enforce-version: latest
```

Escolha o **menor** nível que a ferramenta aceita:

| Nível | Quando | Exemplos no cluster |
|---|---|---|
| `restricted` | Padrão. Não-root, sem capabilities, seccomp | cert-manager, Traefik, OpenBao |
| `baseline` (+ `warn: restricted`) | Precisa de algo que o restricted barra, mas nada de host | Kyverno |
| `privileged` | `hostNetwork`, `hostPID`, `hostPath`, privileged: agentes de nó, CSI | rook-ceph |

`privileged` só em namespace de plataforma, nunca em app (a policy `deny-psa-downgrade` barra).
Justifique o nível num comentário logo acima do Namespace.

**Por que o namespace vai em `namespaces.yaml` e não só no `createNamespace`?** A fase `00`
aplica os Namespaces antes de tudo. Assim o PSA já está valendo quando o Helm instala, e o nível
fica registrado e revisável num lugar só.

## 6. Registrar o namespace nas policies

O Kyverno trata **todo namespace que não está na lista** como namespace de aplicação. Se você
esquecer este passo, o namespace da ferramenta recebe:

- PSA `restricted` (se for `privileged`, os pods do agente são recusados);
- `default-isolation`, que bloqueia a rede;
- RBAC de app;
- as mutações de app (`pod-security-defaults` tira o token de SA dos pods do operador, que
  então não conseguem falar com a API).

A lista de namespaces de sistema está **repetida em vários arquivos**. Para achar todas:

```bash
grep -rn "cilium-secrets" governance/kubernetes/
```

Acrescente o namespace novo **em cada ocorrência**:

| Arquivo | Ocorrências | Efeito |
|---|---|---|
| `baseline/namespaces.yaml` | o Namespace em si | PSA (passo 5) |
| `policies/policy-onboarding.yaml` | 3 | não gera NetworkPolicy, Roles nem RoleBindings de app |
| `policies/policy-pod-security.yaml` | 3 | não força `restricted`; libera nível `privileged`; `pod-placement-hardening` não se aplica |
| `policies/policy-flux-tenancy.yaml` | 2 | o `apps-deployer` não consegue instalar nem alterar este namespace |
| `policies/policy-layers.yaml` | 1 | só os controladores autorizados criam workloads aqui |
| `policies/policy-serviceaccount-token.yaml` | 1 | pods do operador podem ter token |
| `policies/policy-pod-defaults.yaml` | 1 | sem as mutações de app |
| `policies/policy-nodeport.yaml` | 1 | NodePorts da ferramenta não são alterados |
| `policies/policy-ingress-auth.yaml` | 1 | rotas da ferramenta seguem a regra de plataforma |

A **policy-layers** tem mais um ponto. Se a ferramenta é um **operador que cria pods, Jobs ou
Deployments no próprio namespace** (Rook, CloudNativePG, MinIO operator, Prometheus operator),
inclua o namespace na lista de `not-platform-operators`:

```yaml
    - name: not-platform-operators
      expression: >-
        !['rook-ceph', 'cert-manager', 'kyverno', 'openbao', 'traefik', 'velero', '<namespace>'].exists(ns,
          request.userInfo.username.startsWith('system:serviceaccount:' + ns + ':'))
```

Sem isso, o operador é barrado ao criar os workloads dele ("nao e permitido criar workloads
manuais em namespaces de infraestrutura de base").

Atualize também a lista em `docs/ferramentas/kyverno.md` ("Namespaces de sistema").

> **Operador que cria recursos em namespaces de app** (ex.: o CloudNativePG cria os pods do
> Postgres no namespace da app): esses pods passam pelas regras de app. Teste se os pods que ele
> gera passam no PSA `restricted` e nas mutações. Se ele precisar de exceção, documente em
> `governance/README.md` › Exceções.

## 7. Rede

Namespaces de plataforma **não** recebem o `default-isolation` (ele é só para apps). Sem
NetworkPolicy, qualquer pod do cluster alcança a ferramenta. Declare quem pode chegar nela:

```yaml
# networkpolicy.yaml: o mesmo padrão do openbao/ir.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: <ferramenta>-ingress
  namespace: <namespace>
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
    # Pods do próprio namespace (componentes da ferramenta entre si)
    - from:
        - podSelector: {}
    # Quem consome a ferramenta. Ex.: o Traefik, se tem rota; um namespace de app específico.
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: traefik
```

Pontos de atenção:

- **Webhooks de admissão** (operadores com webhook): a API do Kubernetes chama o webhook vinda
  dos nós de control-plane. Libere a porta do webhook a partir dos nós, ou o webhook dá timeout
  e bloqueia a criação dos recursos. No Cilium, `fromEntities: [kube-apiserver]` numa
  CiliumNetworkPolicy.
- **Scrape de métricas:** quando houver monitoramento, libere a porta de métricas para o
  namespace do Prometheus.
- **Acesso de fora (NodePort):** a policy de NodePort não se aplica a plataforma; use
  `externalTrafficPolicy: Local` nos values e libere os CIDRs de origem por `ipBlock`. O motivo
  está em [charts de terceiros](charts-de-terceiros.md#nodeport).
- **Rota pública:** IngressRoute em `03-platform-config` ou na fase da ferramenta, com auth
  (`security.lappis.rocks/auth`). Dashboards de plataforma nunca ficam sem auth.

## 8. Segredos

Nunca `kubectl create secret`. O Secret é um arquivo cifrado no diretório da ferramenta:

```bash
scripts/new-secret.sh -n <namespace> clusters/dev/base/<camada>/<ferramenta> <nome-do-secret> <chave> [<chave>...]
```

O script pede os valores sem eco e grava `secret-<nome>.yaml` já cifrado. Depois:

1. acrescente o arquivo ao `kustomization.yaml` da ferramenta;
2. na `Kustomization` da fase, inclua o bloco `decryption` (passo 3). Só fases com segredo
   recebem acesso à chave.

**Qual regra de cifra vale.** O SOPS usa a **primeira** regra do `clusters/dev/.sops.yaml` cujo
`path_regex` casa com o caminho:

| Caminho | Regra | Decifra com |
|---|---|---|
| `clusters/dev/base/...` (inclui `base/security/`) | `base/` | só age |
| `clusters/dev/security/...`, `clusters/dev/apps/...` | `security\|apps` | 2 de 3 (age do cluster, OpenBao, age break-glass) |

Ferramentas em `base/` decifram só com age porque podem subir antes do OpenBao. Se o segredo é
sensível e a ferramenta sobe depois da `04-security`, prefira um caminho fora de `base/`
(ex.: `clusters/dev/security/<ferramenta>/`) para ganhar o fator OpenBao.

Credencial que a própria ferramenta gera (senha de admin inicial, chave interna): prefira deixar
o chart gerar e guardar no Secret dele, em vez de criar um valor fora e cifrar.

## 9. RBAC

Na maioria das vezes, o chart já traz o RBAC do operador e nada mais é preciso. Três casos pedem
arquivo extra, todos em `governance/kubernetes/baseline/`:

**Apps vão criar os recursos da ferramenta** (ex.: um `Cluster` do CloudNativePG, um `Tenant`
do MinIO). O `apps-deployer` só tem o ClusterRole `admin` no namespace da app, e CRDs novos
normalmente não se agregam a ele. Acrescente os recursos ao ClusterRole agregado em
`apps-deployer.yaml`:

```yaml
# governance/kubernetes/baseline/apps-deployer.yaml, ClusterRole platform-crds-aggregate-to-admin
  - apiGroups: ["postgresql.cnpg.io"]
    resources: ["clusters", "scheduledbackups", "backups"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
```

Liste **só** os recursos que uma app deveria criar. Nunca recursos de escopo de cluster
(ex.: `ClusterImageCatalog`, `ClusterIssuer`).

**Policies do Kyverno leem os recursos da ferramenta** (ex.: uma policy nova sobre os CRs dela).
O reports-controller precisa de leitura: ClusterRole com
`rbac.kyverno.io/aggregate-to-reports-controller: "true"` em `kyverno-rbac.yaml`, como o
`kyverno:reports-controller:traefik-routes`.

**A equipe de plataforma precisa ler os CRs** pelo Teleport: o grupo `teleport:platform:view`
usa o ClusterRole `view`, que só inclui CRDs que se agregam a ele. Se o chart não agrega, inclua
os recursos em `platform-cluster-read` (`platform-rbac.yaml`), só com `get/list/watch`.

Nunca dê `cluster-admin` a uma SA de ferramenta, e desconfie de chart que pede leitura de
`secrets` no cluster inteiro (ex.: sidecars do Grafana com `searchNamespace: ALL`): restrinja
nos values.

## 10. CRDs: instalação separada da configuração

Se o diretório da ferramenta tem, **além do chart**, objetos que usam os CRDs dela
(ex.: `ServiceMonitor`, `CephCluster`, `IngressRoute`, `Cluster` do CNPG), separe em duas fases:

```
clusters/dev/base/<camada>/<ferramenta>/          # fase N: repo + release (instala os CRDs)
clusters/dev/base/<camada>/<ferramenta>-config/   # fase N-config: os CRs
```

```yaml
# a fase de configuração
spec:
  path: ./clusters/dev/base/<camada>/<ferramenta>-config
  dependsOn:
    - name: <fase-da-ferramenta>
```

**Por quê:** no primeiro bootstrap, os CRDs ainda não existem quando o Flux valida a fase.
Se os CRs estão na mesma Kustomization do HelmRelease, o Flux recusa a fase inteira
(`no matches for kind ...`) e o chart nunca é instalado. É o mesmo motivo de existirem
`03-platform` / `03-platform-config` e `02-storage-operator` / `02-storage-cluster`.

Para que a fase dependente espere o operador **pronto**, e não só aplicado, use
`wait: true` ou `healthChecks` na fase da ferramenta:

```yaml
  healthChecks:
    - apiVersion: helm.toolkit.fluxcd.io/v2
      kind: HelmRelease
      name: <ferramenta>
      namespace: flux-system
```

**Onde os CRDs são instalados.** Deixe o próprio chart instalar (geralmente `crds.enabled: true`
ou `installCRDs: true` nos values) e deixe explícito nos values. Nada de aplicar CRD à mão com
`kubectl apply`: fica fora do Git e some num bootstrap novo.

## 11. Testar e subir

```bash
# 1. os arquivos montam
kubectl kustomize clusters/dev/base/<camada>/<ferramenta> > /dev/null
kubectl kustomize governance/kubernetes/policies > /dev/null
kubectl kustomize clusters/dev/flux-system > /dev/null

# 2. o chart renderiza com os seus values; confira tipos, imagens e se pede algo de host
helm template <ferramenta> <repo>/<chart> --version <versão> -f values.yaml | grep '^kind:' | sort | uniq -c

# 3. no klab-dev, aplique direto para testar antes do merge (depois o Flux assume os objetos):
kubectl apply -f governance/kubernetes/baseline/namespaces.yaml
kubectl apply -k governance/kubernetes/policies
kubectl apply -k clusters/dev/base/<camada>/<ferramenta>

# 4. depois do merge, no cluster:
make status
flux get kustomizations
flux get helmreleases -A
kubectl -n <namespace> get pods
make policy-violations          # nada novo no namespace da ferramenta
```

O que costuma falhar na primeira vez:

| Sintoma | Causa provável | Passo |
|---|---|---|
| HelmRelease `forbidden` / `cannot create resource` | faltou `serviceAccountName: helm-controller` | 4 |
| Fase `no matches for kind` | CRs junto com o chart | 10 |
| Pods `violates PodSecurity` | nível de PSA baixo para a ferramenta | 5 |
| Operador não cria pods (`nao e permitido criar workloads`) | faltou `not-platform-operators` | 6 |
| Namespace ganhou `default-isolation` e RoleBindings de app | faltou o namespace nas policies | 6 |
| Webhook `context deadline exceeded` | NetworkPolicy bloqueando a API | 7 |
| `Secret ... not found` / `cannot get sops data key` | Secret não cifrado, fora do `kustomization.yaml`, ou fase sem `decryption` | 8 |
| Imagem recusada (`tag 'latest'`) | tag mutável nos values | 4 |

## 12. Documentar

Toda ferramenta tem uma página em `docs/ferramentas/<ferramenta>.md`, com as mesmas seções das
outras:

```markdown
# <Ferramenta>

## O que é
## Por que está aqui
## Onde está          (tabela: o quê | arquivo)
## Como funciona aqui (decisões: PSA, rede, segredos, fase)
## Operação           (comandos do dia a dia)
## Pendências
```

E acrescente:

- uma linha na tabela de `docs/ferramentas/README.md`;
- a fase na tabela de fases do `README.md` principal, se criou uma;
- exceções novas em `governance/README.md` › Exceções.

## 13. Atualizar e remover

**Atualizar.** Troque `version` no `release.yaml` e leia o changelog do chart antes: CRDs
mudam entre versões, e o Helm não atualiza CRDs sozinho em todos os charts. Teste no klab-dev.
Imagens fixadas por motivo técnico (ex.: o cephcsi em v3.17.0) ficam com comentário dizendo
quando podem subir.

**Desligar temporariamente.** `suspend: true` no HelmRelease (o que já está instalado fica como
está), ou comente a ferramenta no `kustomization.yaml` da fase com o motivo, como o Velero em
`clusters/dev/base/security/kustomization.yaml`.

**Remover.** As fases têm `prune: true`: tirar a ferramenta do Git faz o Flux desinstalar o
HelmRelease. O que **não** sai sozinho:

- o Namespace (tem `prune: disabled`): apague depois de conferir que não há dados;
- PVCs e CRDs, conforme o chart: CRD apagado leva junto todos os recursos daquele tipo no
  cluster, então confira antes;
- as entradas nas listas das policies (passo 6), o RBAC extra (passo 9) e a documentação.

## 14. Checklist

```markdown
- [ ] É plataforma (passo 1)
- [ ] Fase escolhida ou criada, com dependsOn e registrada em flux-system/kustomization.yaml
- [ ] repo.yaml + release.yaml com serviceAccountName: helm-controller e version fixa
- [ ] Namespace em baseline/namespaces.yaml com o menor PSA possível e o motivo comentado
- [ ] Namespace em todas as listas (grep -rn "cilium-secrets" governance/kubernetes/)
- [ ] Se é operador que cria workloads: not-platform-operators (policy-layers.yaml)
- [ ] NetworkPolicy do namespace (e webhook liberado, se houver)
- [ ] Segredos cifrados com scripts/new-secret.sh e decryption na fase
- [ ] CRs em fase -config separada, com healthChecks/wait na fase da ferramenta
- [ ] RBAC extra (apps-deployer, reports-controller, platform-cluster-read), só se preciso
- [ ] Imagens com tag fixa
- [ ] Testado no klab-dev; make policy-violations limpo
- [ ] docs/ferramentas/<ferramenta>.md + tabelas atualizadas
```

## 15. Exemplo completo: kube-prometheus-stack

Como ficaria o monitoramento que o clusterlab já usa (`clusterlab-essentials/kube-prometheus-stack`)
seguindo o padrão. É só um exemplo de aplicação dos passos: **nada disso está no repositório**.

**Plataforma?** Sim: CRDs (`ServiceMonitor`, `PrometheusRule`...), ClusterRoles, e o
node-exporter usa `hostNetwork`, `hostPID` e `hostPath`.

**Fase:** nova, `03-observability`, depois do storage (PVC do Prometheus) e das policies.

```
clusters/dev/flux-system/03-observability.yaml          # fase do chart
clusters/dev/flux-system/03-observability-config.yaml   # fase dos ServiceMonitors/regras
clusters/dev/base/observability/
├── kustomization.yaml
├── repo.yaml
├── release.yaml
├── networkpolicy.yaml
└── secret-grafana-admin.yaml
clusters/dev/base/observability-config/
├── kustomization.yaml
└── alertas.yaml        # PrometheusRules: Ceph, OpenBao selado, certificados, nós
```

**release.yaml**: os pontos que mudam em relação ao essentials:

```yaml
spec:
  serviceAccountName: helm-controller
  targetNamespace: monitoring
  chart:
    spec:
      chart: kube-prometheus-stack
      version: "<versão atual>"           # o essentials está em 56.9.0
      sourceRef: { kind: HelmRepository, name: prometheus-community, namespace: flux-system }
  install:
    createNamespace: true
    crds: CreateReplace                   # CRDs pelo chart, nada de kubectl apply à mão
  upgrade:
    crds: CreateReplace
  values:
    prometheus:
      prometheusSpec:
        retention: 15d
        storageSpec:                      # o essentials não tem: perde o histórico a cada restart
          volumeClaimTemplate:
            spec:
              storageClassName: ceph-block
              resources: { requests: { storage: 50Gi } }
    prometheus-node-exporter:
      # Em todos os nós (no essentials, só nos workers: os managers ficavam sem métrica).
      tolerations:
        - operator: Exists
    grafana:
      admin:
        existingSecret: grafana-admin     # gerado com scripts/new-secret.sh
      sidecar:
        # O essentials procura Secrets em TODOS os namespaces: o Grafana ganharia leitura de
        # todos os Secrets do cluster. Aqui, só ConfigMaps.
        datasources: { resource: configmap }
        dashboards:  { resource: configmap }
        notifiers:   { enabled: false }
```

**Namespace** (`baseline/namespaces.yaml`):

```yaml
---
# privileged: o node-exporter usa hostNetwork, hostPID e hostPath (/proc, /sys) em todos os nós.
apiVersion: v1
kind: Namespace
metadata:
  name: monitoring
  annotations:
    kustomize.toolkit.fluxcd.io/prune: disabled
  labels:
    pod-security.kubernetes.io/enforce: privileged
    pod-security.kubernetes.io/enforce-version: latest
```

**Policies:** `monitoring` em todas as listas do passo 6, e em `not-platform-operators`
(o Prometheus operator cria os StatefulSets do Prometheus e do Alertmanager).

**Rede:** o Prometheus precisa **sair** para todos os namespaces (scrape). Os namespaces de app
têm `default-isolation`, então o scrape de apps também exige liberar, em cada uma, a entrada
vinda de `monitoring` (NetworkPolicy no diretório da app). Confira antes se a label
`allow-traffic-from` funciona com origem em namespace de plataforma: ela gera o egress na origem,
e namespaces de plataforma ficam fora do onboarding. O Grafana
recebe só do Traefik (com auth) ou NodePort com CIDR.

**Segredo:** Criado usando SOPS com tipo "Secret", colocado no `kustomization` e decriptado na `03-observability` pelo flux.

**RBAC:** nenhum extra para apps. Para a equipe ler os CRs pelo Teleport, confira se o chart
agrega os CRDs do Prometheus operator ao ClusterRole `view`; se não, inclua-os em
`platform-cluster-read` (passo 9).

**Config:** a fase `03-observability-config` com `dependsOn: 03-observability` traz as
`PrometheusRule` e os `ServiceMonitor` de Ceph, OpenBao, Traefik, Kyverno e cert-manager. Muitos
desses charts têm `serviceMonitor.enabled` nos values, mas ligar isso **antes** de os CRDs
existirem quebra a fase deles; ligue depois que a observabilidade estiver no ar, ou faça a fase
deles depender da `03-observability`.

**Documentação:** `docs/ferramentas/kube-prometheus-stack.md` e as linhas nas tabelas.
