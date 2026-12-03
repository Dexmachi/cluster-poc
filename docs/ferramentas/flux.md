# Flux CD

## O que é

Operador de GitOps. Lê o repositório Git de tempos em tempos e faz o cluster ficar igual ao
que está nele. Ninguém aplica manifestos à mão: muda-se o Git e o Flux aplica.

O próprio Flux é instalado e mantido pelo **Flux Operator** (ControlPlane), a partir de um
recurso `FluxInstance`. O operador também serve a **interface web** do Flux.

## Por que está aqui

- Todo o estado do cluster fica versionado e revisado em merge request.
- Recriar o cluster do zero é instalar o Flux e esperar (ver [bootstrap](../fluxos.md#1-bootstrap-do-zero)).
- Ele decifra os segredos SOPS em memória, na hora de aplicar: o Git só guarda texto cifrado.

## Onde está

| O quê | Arquivo |
|---|---|
| Flux (v2.9.5): controllers, multitenancy, patches, repositório de origem | `clusters/dev/flux-system/flux-instance.yaml` |
| Flux Operator (chart 0.64.0) | `clusters/dev/flux-system/flux-operator.yaml` |
| Values do operador (interface web) | `clusters/dev/flux-system/flux-operator/values.yaml` |
| Raiz do sync (lista o que está acima e as fases) | `clusters/dev/flux-system/kustomization.yaml` |
| Fases | `clusters/dev/flux-system/0*.yaml` |
| SA restrita das apps | `governance/kubernetes/baseline/apps-deployer.yaml` |
| RBAC da interface web | `governance/kubernetes/baseline/flux-web-rbac.yaml` |

## Como funciona aqui

### Instalação: Flux Operator + FluxInstance

```mermaid
flowchart LR
    BS["make bootstrap<br/>(só na 1ª vez)"] -- "helm upgrade -i" --> Op[flux-operator]
    BS -- "kubectl apply" --> FI[FluxInstance flux]
    Op -- "lê" --> FI
    Op -- "instala" --> Ctl["source, kustomize, helm,<br/>notification-controller"]
    Op -- "cria" --> Sync["GitRepository + Kustomization<br/>flux-system"]
    Sync -- "aplica clusters/dev/flux-system" --> Root["FluxInstance, HelmRelease do operador,<br/>fases 00 a 05"]
    Root -. "o Git passa a mandar<br/>no operador e no FluxInstance" .-> Op
```

1. O `make bootstrap` instala o operador com `helm` (ainda não existe Flux para fazer isso) e
   aplica o `FluxInstance`.
2. O operador gera os controllers do Flux e o par `GitRepository` + `Kustomization`
   `flux-system`, que sincroniza `clusters/dev/flux-system` da `main`.
3. Esse diretório contém o próprio `FluxInstance` e o `HelmRelease` do operador. A partir daí,
   mudar a versão do Flux, um patch dos controllers ou a versão do operador é um commit.

O `FluxInstance` declara:

| Campo | Valor | Efeito |
|---|---|---|
| `distribution.version` | `2.9.5` | versão fixa do Flux |
| `cluster.size` | `medium` | `--concurrent=10` e `--requeue-dependency=5s` no kustomize/helm-controller |
| `cluster.multitenant` | `true` | `--no-cross-namespace-refs`, `--no-remote-bases`, `--default-service-account` (ver abaixo) |
| `cluster.tenantDefaultServiceAccount` | `apps-deployer` | SA usada por quem não declara `serviceAccountName` |
| `cluster.networkPolicy` | `true` | NetworkPolicies do `flux-system` (as mesmas do `flux bootstrap`) |
| `sync` | `main`, `clusters/dev/flux-system`, 1m | o que o Flux sincroniza |
| `kustomize.patches` | PSA `restricted` no namespace; CA do OpenBao no kustomize-controller | ajustes que antes ficavam no `kustomization.yaml` |

O operador reconcilia o `FluxInstance` a cada 1h (e quando ele muda). Se alguém alterar um
controller à mão, o operador desfaz.

### Fases

O cluster é aplicado em `Kustomization`s encadeadas por `dependsOn`. Uma fase só começa
quando as anteriores estão prontas.

```mermaid
flowchart LR
    B[00-governance-baseline] --> G[01-governance]
    B --> SO[02-storage-operator]
    G --> P[03-platform]
    G --> GP[01-governance-policies]
    P --> GP
    SO --> SC[02-storage-cluster]
    P --> PC[03-platform-config]
    SC --> S[04-security]
    GP --> S
    P --> S
    PC --> A[05-apps]
    GP --> A
```

| Fase | Caminho | O que aplica | Decifra SOPS |
|---|---|---|---|
| `00-governance-baseline` | `governance/kubernetes/baseline` | Namespaces de plataforma com PSA, RBAC de plataforma, SA `apps-deployer`, RBAC do Kyverno | não |
| `01-governance` | `clusters/dev/base/platform/governance` | cert-manager e Kyverno | não |
| `01-governance-policies` | `governance/kubernetes/policies` | Políticas do Kyverno e Policy Reporter | não |
| `02-storage-operator` | `clusters/dev/base/storage/rook-ceph-operator` | Operador do Rook | não |
| `02-storage-cluster` | `clusters/dev/base/storage/rook-ceph-cluster` | CephCluster, pool, StorageClass, drivers CSI | não |
| `03-platform` | `clusters/dev/base/platform/traefik` | Traefik | não |
| `03-platform-config` | `clusters/dev/base/platform/traefik-config` | Dashboard, middlewares, ClusterIssuer, CoreDNS split-horizon | sim (só age) |
| `04-security` | `clusters/dev/base/security` | OpenBao, rotator de token, agente do Teleport | sim |
| `05-apps` | `clusters/dev/apps` | Aplicações | sim |

`01-governance-policies` depende de `03-platform` porque algumas políticas e o RBAC de
relatórios usam os CRDs do Traefik (`IngressRoute`).

### Quem aplica o quê (multi-tenancy)

- **Fases 00 a 04 (plataforma):** rodam com as SAs privilegiadas do Flux
  (`kustomize-controller`, `helm-controller`), declaradas em cada fase.
- **Fase 05 (apps):** roda como `flux-system/apps-deployer`, que **não** é cluster-admin. Ela
  pode criar e aplicar namespaces, gerenciar HelmReleases no `flux-system` e é `admin` só nos
  namespaces de aplicação (o RoleBinding é gerado pelo Kyverno no onboarding).
- `cluster.multitenant: true` no `FluxInstance` faz o operador configurar:
  - `--default-service-account=apps-deployer` (kustomize e helm-controller): um Kustomization
    ou HelmRelease sem `serviceAccountName` usa a SA restrita, não a privilegiada;
  - `--no-cross-namespace-refs=true` (kustomize, helm e notification-controller): um recurso do
    Flux não pode referenciar fontes de outro namespace;
  - `--no-remote-bases=true` (kustomize-controller): `kustomization.yaml` não pode puxar bases
    de URLs remotas;
  - `serviceAccountName: kustomize-controller` na Kustomization raiz `flux-system`.
- O HelmRelease do operador declara `serviceAccountName: helm-controller`, como os outros
  componentes de plataforma.
- As políticas `flux-apps-tenancy` e `flux-apps-namespaces` do [Kyverno](kyverno.md) fecham o
  resto: uma app não troca de SA, não instala em namespace de sistema, guarda o histórico do
  Helm no próprio namespace e não altera namespaces de sistema.

### Decriptação SOPS

As fases que decifram apontam para o Secret `flux-system/sops-age`, que tem duas chaves:

| Chave | Conteúdo | Quem grava |
|---|---|---|
| `age.agekey` | chave age do cluster | `make init-sops` ou `make bootstrap` (etapa 3) |
| `sops.vault-token` | token do OpenBao, 12h, só `transit/decrypt` | CronJob `openbao-sops-token-rotator`, a cada 4h |

O `kustomize-controller` monta a CA interna (Secret `openbao-ca-bundle`) e usa
`VAULT_CACERT` para confiar no certificado do OpenBao. Detalhes em
[Fluxos › Flux decifrando](../fluxos.md#5-flux-decifrando-um-segredo).

### Ajustes de desempenho

`cluster.size: medium` põe `--requeue-dependency=5s` nos controladores: quando uma fase espera
outra, o Flux tenta de novo a cada 5s, e não a cada 30s (o padrão). Sem isso o bootstrap
levava muito mais tempo.

## Interface web

O Flux Operator serve uma interface na porta 9080: painel do cluster, Kustomizations,
HelmReleases, fontes, workloads, grafo do GitOps e histórico de reconciliações.

```bash
make flux-ui     # port-forward; abra http://localhost:9080
```

- **Identidade:** modo `Anonymous`, com o usuário `flux-web-anonymous` e o grupo
  `flux-web:view`. O backend faz impersonation dessa identidade em toda chamada à API. Sem
  essa configuração, a interface rodaria como o próprio operador, que é cluster-admin.
- **Permissões:** o grupo tem só o ClusterRole `view` (leitura, sem Secrets), por
  `flux-web-rbac.yaml`. Os botões de reconcile, suspend e restart aparecem, mas a API recusa:
  para essas ações use `flux reconcile ...` com o seu próprio acesso.
- **Rede:** sem Ingress e sem a NetworkPolicy do chart (que liberaria a porta para todos os
  namespaces). As NetworkPolicies do `flux-system` bloqueiam a 9080, e o acesso fica só por
  port-forward.
- **Próximo passo:** publicar como Teleport App Access e trocar `Anonymous` por OIDC, com o
  impersonation do usuário real (cada pessoa com o próprio RBAC).

## Operação

```bash
make status            # FluxInstance, fases, fontes e HelmReleases
make flux-ui           # interface web em http://localhost:9080
make reconcile         # força o Flux a ler o Git e reaplicar tudo
make reconcile-apps    # só a fase 05
make logs-flux         # logs dos controladores
flux get kustomizations
flux reconcile kustomization 05-apps --with-source
```

Um HelmRelease em backoff depois de várias falhas não tenta de novo sozinho tão cedo:
`flux reconcile helmrelease <nome> -n flux-system --force`.

### Atualizar o Flux ou o operador

- **Flux:** troque `distribution.version` em `flux-instance.yaml` e commite. O operador aplica a
  versão nova (e migra os recursos armazenados, `migrateResources`).
- **Operador:** troque a `tag` do `OCIRepository` em `flux-operator.yaml`. A mesma tag é lida
  pelo `make bootstrap`.

## Migração

Até dez/2026 o Flux era instalado pelo `flux bootstrap` (`gotk-components.yaml` e
`gotk-sync.yaml`). Clusters novos já sobem com o operador pelo `make bootstrap`.

Num cluster que ainda tem o Flux antigo, **não** basta dar push: a Kustomization `flux-system`
antiga leria o commit sem os `gotk-*` e apagaria os próprios controllers (prune). O operador
consegue assumir uma instalação existente sem downtime, mas só se for instalado e receber o
`FluxInstance` **antes** de o Flux antigo ler o commit novo, e o Kyverno
(`enforce-semantic-layers`) bloqueia instalar o operador à mão no `flux-system`. Para a POC, o
caminho suportado é recriar o cluster e rodar `make bootstrap`; o script recusa seguir num
cluster com o Flux antigo.

## Pendências

- Login OIDC na interface web pelo **gitlab.com** (Application de grupo, escopos `openid profile email`,
  grupos por `groups_direct` em subgrupos dedicados). Aguardando alguém com Owner no grupo do lab.
  O mesmo OIDC pode substituir o `userpass` do OpenBao. O Teleport Community não serve de IdP:
  só tem SSO por GitHub (OIDC e GitLab são da Enterprise).

- Verificação de assinatura dos commits (`verify` no `GitRepository`) está comentada até
  existirem as chaves GPG.
