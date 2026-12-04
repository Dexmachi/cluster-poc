# Cluster — Cloud-Native Architecture

Este repositório contém a infraestrutura como código (IaC) e a configuração declarativa do cluster Kubernetes gerenciado via **GitOps (Flux CD v2)**. 

> 📚 Cada ferramenta e os fluxos entre elas estão documentados em [`docs/`](docs/README.md).
>
> 📋 Todas as regras do cluster (Kyverno, PSA, RBAC, OpenBao, Teleport) ficam em [`governance/`](governance/README.md), com o status de cada camada de segurança.

---

## 1. Visão Geral da Arquitetura

O ecossistema opera em um pipeline estritamente ordenado por fases de dependência (`01` a `05`), garantindo que serviços fundamentais de governança e armazenamento estejam prontos antes de serviços de plataforma, segurança e aplicações.

```mermaid
flowchart TD
    subgraph GitOps [Repositório Git & Flux CD v2]
        GitRepo[(GitLab / GitHub)]
        KustomizeCtrl[Flux kustomize-controller\nDecriptação SOPS em memória]
        GitRepo --> KustomizeCtrl
    end

    subgraph Phase01 [Fase 01: Governança]
        CertMgr[Cert-Manager]
        Kyverno[Kyverno Policy Engine]
        Policies[Políticas de Camadas & Auto-Onboarding]
    end

    subgraph Phase02 [Fase 02: Storage Distribuído]
        RookOp[Rook-Ceph Operator]
        CephCluster[Ceph Cluster - Squid v19.2]
        RBD[Ceph Block Pool - RWO / ceph-block]
        CephFS[CephFS - RWX / ceph-filesystem]
    end

    subgraph Access [Acesso Seguro & Auditoria - Out-of-Band]
        Teleport["Teleport Zero-Trust Access\n(Provisionado Externamente)\nSSH Nós + Kube API Access"]
    end

    subgraph Edge [Borda & Roteamento]
        Traefik[Traefik Ingress Controller]
        Issuers[ClusterIssuers TLS]
    end

    subgraph Phase04 [Fase 04: Segurança & Backup]
        OpenBao[OpenBao HA raft - Transit Secrets Engine]
        Rotator[Token de decriptação do Flux - 12h, só decrypt]
        Velero[Velero Backup & DR - desligado]
    end

    subgraph Phase05 [Fase 05: Aplicações & Workloads]
        Apps[Exemplo: Apps / Workloads]
        PVC[PersistentVolumeClaims]
    end

    KustomizeCtrl -->|01-governance| Phase01
    Phase01 -->|01-governance-policies| Policies
    Phase01 -->|02-storage-operator| RookOp
    Phase01 -->|03-platform| Edge
    RookOp -->|02-storage-cluster| CephCluster
    CephCluster --> RBD
    CephCluster --> CephFS
    CephCluster -->|04-security| Phase04
    CephCluster & Edge -->|05-apps| Phase05
    RBD -.->|PVC RBD 5Gi| OpenBao
    RBD -.-> PVC
    CephFS -.->|RWX| PVC
    Traefik -.->|IngressRoute| Apps
    Teleport -.->|Acesso Seguro & Auditado| GitOps & ClusterK8s
```

---

## 2. As Fases do Pipeline GitOps

| Fase | Kustomization Flux | Caminho | Componentes | Responsabilidade |
| :--- | :--- | :--- | :--- | :--- |
| **00** | `00-governance-baseline` | `governance/kubernetes/baseline` | PSA, RBAC de plataforma | Nível de Pod Security de cada namespace, RBAC de plataforma e a SA restrita do Flux para apps. Primeira fase aplicada. |
| **01** | `01-governance`, `01-governance-policies` | `clusters/dev/base/platform/governance`, `governance/kubernetes/policies` | **Cert-Manager**, **Kyverno** | Emissão de certificados; políticas do Kyverno (CEL): onboarding automático de namespaces (PSA, NetworkPolicy, RBAC) e regras de segurança. |
| **02** | `02-storage-operator`, `02-storage-cluster` | `clusters/dev/base/storage/rook-ceph-*` | **Rook-Ceph** (Squid v19.2.0) | Storage replicado para os PVCs do OpenBao e das apps: `ceph-block` (RBD, RWO, padrão) e `ceph-filesystem` (CephFS, RWX). Sem object store (o S3 do Velero será o RustFS, fora do cluster). |
| **03** | `03-platform`, `03-platform-config` | `clusters/dev/base/platform/traefik`, `clusters/dev/base/platform/traefik-config` | **Traefik Proxy**, ClusterIssuers, CoreDNS split-horizon | Ingress Controller, roteamento HTTP/HTTPS L7 via `IngressRoute`, terminação TLS, integração com borda e DNS interno do `openbao.lappis.rocks`. |
| **04** | `04-security` | `clusters/dev/base/security` | **OpenBao**, **Teleport agent** (Velero desligado) | Cofre em HA (raft) com Transit Engine para o SOPS, audit enviado à VM de audit, token de decriptação de vida curta para o Flux e agente de acesso do Teleport. |
| **05** | `05-apps` | `clusters/dev/apps` | Templates e Workloads | Aplicações de negócio com segregação de rede automática e PVCs em Ceph Block. |

---

## 3. Requisitos de Hardware e Dependências de Sistema

### A. Requisitos de Hardware

#### 1. Ambiente de Desenvolvimento / Lab (Single-Node ou Compacto)
* **CPU:** Mínimo 4 vCPUs (Recomendado: 8 vCPUs).
* **Memória RAM:** Mínimo 8 GB (Recomendado: 16 GB).
* **Armazenamento:**
  * 1 disco para o Sistema Operacional / K8s (`/dev/sda` ou `/`).
  * 1 disco ou partição bruta dedicada sem formatação (Raw Block Device, ex: `/dev/sdb`, `/dev/nvme0n1` ou diretório) para os OSDs do Ceph (mínimo 50 GB).

#### 2. Ambiente de Produção / Bare-Metal Enterprise (Multi-Node HA - Ex: Huawei / On-Premise)
* **Topologia:** Mínimo de 3 nós Control-Plane/Worker/Etcd (para quórum de Ceph MON e réplica tripla de dados).
* **CPU por Nó Worker:** 8 a 16+ Cores.
* **Memória RAM por Nó Worker:** Mínimo 32 GB (Recomendado: 64 GB+).
* **Armazenamento por Nó:**
  * 1x Discos em RAID 1 para SO (Linux).
  * 1x Disco externo NVMe / SSD / HDD para OSDs do Ceph.

---

### B. Dependências de Sistema Operacional e Kernel

* **Sistema Operacional:** Debian 12 ou 13.
* **Kernel:** Linux Kernel 5.15+ (Recomendado 6.x).
* **Container Runtime:** `containerd` (v1.7+) ou `CRI-O` com systemd cgroup driver.
* **Kubernetes RKE2:** Versão `v1.35.x>=`, com `profile: cis`, audit log da API e Cilium (role `rke2` do Ch-aOS; ver [`docs/ferramentas/cilium-rke2.md`](docs/ferramentas/cilium-rke2.md)).
* **CPU das VMs:** `x86-64-v2-AES` basta. O cephcsi está fixado em v3.17.0 porque a v3.18 exige x86-64-v3 (AVX2).

---

## 4. Estrutura do Repositório

```text
.
├── README.md
├── docs/                                 # Uma página por ferramenta e os fluxos (docs/README.md)
├── governance/                           # LUGAR ÚNICO das regras (ver governance/README.md)
│   ├── kubernetes/baseline/              # Fase 0: PSA dos namespaces, RBAC de plataforma, SA apps-deployer
│   ├── kubernetes/policies/              # Fase 1: políticas do Kyverno
│   ├── kubernetes/reporting/             # Painel de governança (Policy Reporter UI)
│   ├── openbao/                          # Políticas e bootstrap do OpenBao (fluxo SOPS)
│   └── teleport/                         # Roles e token de join do Teleport
└── clusters/
    └── dev/
        ├── .sops.yaml                        # Regras de encriptação SOPS (Age vs OpenBao)
        ├── flux-system/                      # Orquestração mestre do Flux CD (5 Fases)
        │   ├── flux-instance.yaml            # FluxInstance: versão do Flux, multitenancy, patches e sync do Git
        │   ├── flux-operator.yaml            # Flux Operator (instala o Flux e serve a interface web)
        │   ├── flux-operator/values.yaml     # Values do operador (interface web só leitura)
        │   ├── 00-governance-baseline.yaml   # Fase 0: governance/kubernetes/baseline
        │   ├── 01-governance.yaml            # Fase 1: Cert-Manager & Kyverno
        │   ├── 01-governance-policies.yaml   # Fase 1: governance/kubernetes/policies + painel
        │   ├── 02-storage-operator.yaml      # Fase 2: Rook-Ceph Operator
        │   ├── 02-storage-cluster.yaml       # Fase 2: Ceph Cluster & Block Pool
        │   ├── 03-platform.yaml              # Fase 3: instalação do Traefik
        │   ├── 03-platform-config.yaml       # Fase 3: dashboard, middlewares e ClusterIssuer (usam os CRDs)
        │   ├── 04-security.yaml              # Fase 4: OpenBao, Velero & agente do Teleport
        │   ├── 05-apps.yaml                  # Fase 5: Workloads e Aplicações
        │   └── kustomization.yaml
        ├── base/
        │   ├── platform/
        │   │   ├── governance/               # Instalação do Cert-Manager & Kyverno (regras em /governance)
        │   │   ├── traefik/                  # Instalação do Traefik
        │   │   └── traefik-config/           # Dashboard, middlewares, ClusterIssuer & CoreDNS split-horizon
        │   ├── storage/
        │   │   ├── rook-ceph-operator/       # HelmRelease do Rook Operator
        │   │   └── rook-ceph-cluster/        # CephCluster, StorageClasses ceph-block e ceph-filesystem, drivers CSI
        │   └── security/
        │       ├── openbao/                  # OpenBao (HA raft), TLS interno, rotator e audit (Vector)
        │       ├── velero/                   # Velero (DESLIGADO até existir o RustFS)
        │       └── teleport/                 # Agente do Teleport (acesso de pessoas; suspenso até configurar)
        └── apps/                             # Templates de Aplicações
            └── example-app/                  # App demonstrativo com Traefik
```

---

## 5. Como o Sistema Funciona em Detalhes

### A. Governança e Isolamento com Kyverno
As políticas usam os tipos CEL do Kyverno 1.20 (`ValidatingPolicy`, `MutatingPolicy`, `GeneratingPolicy`). Lista completa e detalhes em [`docs/ferramentas/kyverno.md`](docs/ferramentas/kyverno.md).

1. **Semantic Layers Enforcement:** só os controladores autorizados (Flux, operadores de plataforma, componentes do RKE2) criam workloads (Pod, Job, CronJob, Deployment...) nos namespaces de sistema.
2. **Auto Namespace Onboarding:** Ao criar qualquer novo namespace **de aplicação**, o Kyverno injeta automaticamente:
   * **Pod Security `restricted`:** labels PSA no namespace. Bloqueiam `hostPath`, `hostNetwork`, `privileged`, root etc. Só é possível rebaixar até `baseline`, nunca para `privileged`.
   * **Isolamento de Rede Padrão (`default-isolation`):** default-deny de **ingress e egress**. Ingress só do Traefik e do próprio namespace; egress só para o próprio namespace e o DNS. Internet, outros namespaces e IPs externos precisam ser liberados explicitamente (`networkPolicy.egress` no `app-template`).
   * **Cross-Namespace Dinâmico (`allow-cross-namespace`):** Detecta a label `allow-traffic-from: "<origem>"` no Namespace e gera a liberação de ingress no destino e de egress na origem.
   * **RoleBinding da SA `apps-deployer`:** identidade restrita com que o Flux instala as apps (ver "Multi-tenancy do Flux" abaixo).
3. **Pod Security Hardening:** pods de aplicação não podem usar `nodeName` nem tolerar taints de control-plane.
4. **Imagens:** `latest` e imagens sem tag são bloqueadas.
5. **Publicação:** toda rota (IngressRoute/Ingress) precisa da annotation `security.lappis.rocks/auth` (mecanismo de autenticação) ou `security.lappis.rocks/public` (justificativa).

Namespaces de sistema (`kube-system`, `kube-public`, `kube-node-lease`, `default`, `flux-system`, `kyverno`, `rook-ceph`, `cert-manager`, `traefik`, `openbao`, `velero`, `teleport`, `cilium-secrets`) não passam pelo onboarding: o nível de PSA deles está fixado em `governance/kubernetes/baseline/namespaces.yaml`. Um namespace de plataforma novo precisa entrar nesse arquivo **e** nas listas das políticas.

#### Multi-tenancy do Flux
* Fases 01 a 04 (plataforma) rodam com as SAs privilegiadas do Flux, declaradas explicitamente.
* A fase `05-apps` e os HelmReleases das apps rodam como `flux-system/apps-deployer`, que **não** é cluster-admin. Ela pode criar e aplicar (`patch`) namespaces, gerenciar HelmReleases no `flux-system` e é `admin` só nos namespaces de aplicação.
* A política `flux-apps-tenancy` impede um HelmRelease de app de trocar de SA, instalar em namespace de sistema ou guardar o histórico do Helm fora do próprio namespace (`storageNamespace` = `targetNamespace`). A política `flux-apps-namespaces` impede o `apps-deployer` de criar ou alterar namespaces de sistema.
   * **RBAC Granular Automático (Integração com Teleport), só em namespaces de aplicação:**
     * **`view` (`<ns>-view` & `<ns>-view-binding`):** Leitura de logs (`pods/log`), status, describe, eventos, configs e ingressos. Vinculado ao grupo `teleport:<ns>:view`.
     * **`dev` (`<ns>-dev` & `<ns>-dev-binding`):** Permissões de `view` + `pods/exec`, `pods/portforward`, restart de deployments/statefulsets, create/delete de pods e jobs de debug. **Não lê Secrets.** Vinculado ao grupo `teleport:<ns>:dev`.
     * **`admin` (`<ns>-admin-binding`):** Acesso administrativo completo ao namespace vinculado ao ClusterRole `admin` e ao grupo `teleport:<ns>:admin`.
   * **RBAC da equipe de plataforma (namespaces de sistema), explícito em `governance/kubernetes/baseline/platform-rbac.yaml`:**
     * **`teleport:platform:view`:** leitura do cluster inteiro, sem Secrets.
     * **`teleport:platform:admin`:** `cluster-admin` (break-glass). No Teleport, exija Access Request aprovado, MFA por sessão e TTL curto.

### B. Storage Unificado com Rook-Ceph
* **Block Storage (`ceph-block`):** RWO provisionado via RBD, 3 réplicas (uma por host). Utilizado pelo OpenBao e bancos de dados.
* **Filesystem (`ceph-filesystem`):** RWX via CephFS (1 MDS ativo + 1 standby-replay), para volumes compartilhados entre pods (Airflow, JupyterHub).
* **CSI:** no Rook 1.21 os drivers são do ceph-csi-operator; os `Driver` RBD e CephFS e o RBAC dos plugins ficam em `rook-ceph-cluster/csi-*.yaml`.
* **cephcsi fixado em v3.17.0:** a v3.18 exige CPU x86-64-v3 (AVX2), que o lappis2 não tem. Detalhes em [`docs/ferramentas/rook-ceph.md`](docs/ferramentas/rook-ceph.md).

### C. Segurança Zero-Trust com SOPS + Shamir Secret Sharing
Utilizamos criptografia multi-partes no Git (`shamir_threshold: 2` com 3 grupos de chaves: são precisos 2 dos 3):

```mermaid
flowchart LR
    GitFile[Manifesto Criptografado no Git]
    AgeKey[Chave Age PQ do cluster]
    BaoKey[OpenBao Transit Engine\nsops-key]
    BreakGlass[Chave Age PQ break-glass\noffline]
    ClearSecret[Manifesto em Texto Claro\nAplicado na Memória do K8s]

    GitFile -->|Fator 1: Secret sops-age| AgeKey
    GitFile -->|Fator 2: Token Dinâmico| BaoKey
    GitFile -.->|Fator 3: emergência| BreakGlass
    AgeKey & BaoKey -->|Quórum 2 de 3 - dia a dia| ClearSecret
    AgeKey & BreakGlass -.->|Quórum 2 de 3 - sem OpenBao| ClearSecret
```

* **Chave Age (Operacional / Cluster):** Injetada no secret `sops-age` do Flux.
* **Chave Age (Break-Glass / Disaster Recovery):** Mantida offline (cold storage). Junto com a chave do cluster, decifra sem o OpenBao (ex.: para recifrar tudo depois de um OpenBao novo).
* **OpenBao Transit Engine:** O CronJob `openbao-sops-token-rotator` obtém tokens de curta duração via ServiceAccount Kubernetes e os entrega ao `kustomize-controller`, que decripta os manifestos durante o reconciliamento.
* **Endereço do OpenBao dentro do arquivo:** o SOPS grava `https://openbao.lappis.rocks/...` em cada arquivo cifrado (o `.sops.yaml` só é lido ao cifrar). Dentro do cluster esse nome resolve para o Traefik pelo CoreDNS split-horizon (`traefik-config/coredns-split-horizon.yaml`).

#### Detalhes Arquiteturais do OpenBao (Dev vs. Produção)
* **Ambiente Atual:**
  * **HA com raft:** 3 réplicas (`ha.enabled`, `raft`), cada uma com PVC `ceph-block` de 5Gi. As réplicas entram no raft sozinhas (`retry_join`); cada uma precisa de unseal. O OpenBao 2.x não tem mais o backend `file`.
  * **Audit:** declarado no config do servidor, em dois devices: stdout do pod e a VM de audit, por um sidecar Vector com mTLS e buffer em disco (`openbao/audit-forwarder.yaml`). A VM fora do ar não trava o OpenBao.
  * **TLS fim a fim:** o listener usa um certificado da CA interna (`ClusterIssuer internal-ca`, ver `openbao/tls.yaml`). O Service é `ClusterIP` (não há mais NodePort). O acesso externo é feito por `https://openbao.lappis.rocks`, via Traefik em **TLS passthrough**, com allowlist de redes internas.
  * **Processo de Unseal Manual:** Após reinicializações do pod ou primeiro deploy, o cofre inicia selado e necessita de unseal via CLI (`bao operator unseal`) com quórum Shamir (3 de 5 chaves).
  * **Chaves fora do Git:** as chaves de unseal ficam com os custodians, e o root token é revogado depois do setup.
  * **Token do Flux:** o CronJob `openbao-sops-token-rotator` (SA própria `sops-token-rotator`, que só pode fazer `patch` no Secret `sops-age`) faz login no OpenBao pelo auth `kubernetes` a cada 4h e grava um token de 12h, com permissão **só de decifrar**, na chave `sops.vault-token`. O Flux relê essa chave a cada reconciliação. Pessoas nunca usam esse token: cada uma usa o próprio login (ver `governance/README.md`).
* **Próximos passos:**
  * **Backup do raft:** `bao operator raft snapshot save` agendado, junto com o Velero/RustFS.
  * **VM de audit:** preencher `AUDIT_VM:6514` em `openbao/audit-forwarder.yaml`.
  * **Auto-Unseal:** Configurar módulo de Auto-Unseal integrado a KMS externo (AWS KMS, Azure Key Vault, HashiCorp Vault Transit externo ou Cloud HSM), dispensando intervenção humana pós-restart.

---

### D. Backup e Disaster Recovery com Velero

> ⏸️ **Desligado.** O Velero gravava num bucket do object store do Ceph, que foi removido. Os manifestos continuam em `clusters/dev/base/security/velero/`, fora da fase 04, e voltam quando o RustFS existir. O texto abaixo descreve o desenho anterior.
* **Engine:** Velero integrado ao plugin AWS S3 (`velero-plugin-for-aws`).
* **Destino:** Bucket S3 provisionado dinamicamente pelo Rook-Ceph (`velero-backups`).
* **Snapshots CSI:** Habilitado via `features: EnableCSI` para tirar snapshots de volumes RBD Ceph.
* **Rotina:** Backup diário automático às 03:00 AM com retenção configurável de 30 dias.

#### Detalhes Arquiteturais do Velero (Dev vs. Produção)
* **Ambiente Atual (Dev / Lab):**
  * **S3 Local via Rook-Ceph (Autossuficiente):** O Velero armazena os metadados e manifestos no bucket `velero-backups` servido pelo próprio gateway RGW interno (`http://rook-ceph-rgw-ceph-s3.rook-ceph.svc:80`).
  * **Vantagem no Dev:** Totalmente autocontido, sem dependência de internet ou contas em nuvem pública (AWS S3, GCS, Azure Blob), custo zero de egress e provisionamento declarativo via `ObjectBucketClaim`.
* **Adaptação para Produção (Disaster Recovery Real / Offsite):**
  * **Risco de Destino Local:** Se o cluster físico ou o pool do Ceph sofrer corrupção irreparável, os backups locais se perdem junto com os dados primários.
  * **Backup Offsite / Multi-Storage:** Configurar um segundo `BackupStorageLocation` apontando para um bucket S3 externo e geograficamente distante (ex: AWS S3, MinIO em datacenter secundário ou Ceph Multisite).
  * **Políticas de Replicação:** Habilitar espelhamento de dados (RBD Mirroring / RGW Multisite) para garantir RPO/RTO mínimos em cenários de desastre catastrófico.

### E. Acesso Seguro, Identidade e Auditoria com Teleport (Out-of-Band)
* **Zero-Trust Access:** O Teleport gerencia o acesso centralizado e auditado para sessões SSH nos nós bare-metal e conexões autenticadas à API do Kubernetes (`tsh login`, `tsh kube login`).
* **Arquitetura Out-of-Band (Externo ao Cluster):**
  * O plano de controle do Teleport (*Auth & Proxy Service*) é provisionado **fora do cluster Kubernetes** (em infraestrutura/VM isolada ou serviço gerenciado dedicado).
  * **Decisão de Resiliência:** Manter o Teleport desacoplado do ciclo de vida do cluster garante acesso *Break-Glass*. Mesmo em caso de pane catastrófica no Kubernetes, falhas de CNI ou indisponibilidade do Traefik, os operadores e mantenedores conseguem acessar com segurança os nós bare-metal para diagnóstico e restauração.
  * **Conexão com o Cluster:** O cluster se comunica com o Teleport via agente reverso (`teleport-kube-agent` / kubeconfig) em conexão puramente de saída (*outbound-only*).

#### Mapeamento de Roles do Teleport no Kubernetes
Com o onboarding automático do Kyverno, ao criar qualquer namespace (ex: `example-app`), você pode criar roles no Teleport que concedem permissões cirúrgicas sem tocar no Kubernetes:

```yaml
# Exemplo de Role no Teleport para o time de desenvolvimento da aplicação
kind: role
version: v7
metadata:
  name: dev-example-app
spec:
  allow:
    kubernetes_groups:
      - "teleport:example-app:dev"
    kubernetes_labels:
      env: "dev"
```

| Role K8s Gerada | Grupo Teleport Mapeado | Permissões |
| :--- | :--- | :--- |
| `<ns>-view` | `teleport:<ns>:view` | `logs`, `describe`, `get`, `events`, status de pods e ingressos. |
| `<ns>-dev` | `teleport:<ns>:dev` | Permissões de `view` + `kubectl exec`, `port-forward`, rollout restart e delete de pods para debug. |
| `admin` (ClusterRole, via `<ns>-admin-binding`) | `teleport:<ns>:admin` | Acesso total e gerenciamento de recursos no escopo exclusivo do namespace. |

---

## 6. Guia Operacional do Dia a Dia

### Como criar uma nova aplicação em 1 arquivo (com o `app-template`)

Com o Helm Chart `app-template` integrado ao cluster, você não precisa escrever múltiplos manifestos (`Deployment`, `Service`, `IngressRoute`, `NetworkPolicy`, `PVC`, etc.). Basta declarar um único `HelmRelease`:

1. Crie a pasta da sua aplicação (ex: `clusters/dev/apps/meu-app/release.yaml`), ou gere com `make template APP=meu-app`:
   ```yaml
   apiVersion: helm.toolkit.fluxcd.io/v2
   kind: HelmRelease
   metadata:
     name: meu-app
     namespace: flux-system
   spec:
     interval: 15m
     targetNamespace: meu-app
     storageNamespace: meu-app # obrigatório: histórico do Helm no namespace da app
     install:
       createNamespace: true
       remediation:
         retries: 3
     chart:
       spec:
         chart: ./charts/app-template
         reconcileStrategy: Revision
         sourceRef:
           kind: GitRepository
           name: flux-system
           namespace: flux-system
     values:
       image:
         repository: sua-imagem/app
         tag: v1.0.0
       resources:
         requests:
           cpu: 50m
           memory: 64Mi
         limits:
           memory: 128Mi
       ingress:
         enabled: true
         host: meu-app.lappis.rocks
         # Obrigatório escolher: algum mecanismo em "auth" OU uma justificativa em "public".
         auth:
           forwardAuth:
             address: http://oauth2-proxy.auth.svc.cluster.local/oauth2/auth
           # basicAuthSecret: meu-app-htpasswd
           # ipAllowList: [172.16.1.0/24]
         # public: "Site institucional sem dados sensíveis"
       networkPolicy:
         allowFromNamespaces: # Opcional: autoriza comunicação direta vinda de outros namespaces
           - app-a
           - backend
         egress: # Opcional: o egress é bloqueado por padrão
           toCIDRs:
             - cidr: 10.0.0.71/32 # ex.: banco em VM
               ports:
                 - port: 5432
                   protocol: TCP
           internet: false
       extraDeployments: # Opcional: workers, consumidores de fila, schedulers
         - name: worker
           replicaCount: 2
           command:
             - celery
             - -A
             - app.worker
             - worker
             - -l
             - info
           resources:
             requests:
               cpu: 50m
               memory: 64Mi
             limits:
               memory: 128Mi
   ```

   O `make template` também gera `namespace.yaml` (o namespace precisa existir antes do Helm, para o Kyverno gerar o RoleBinding do `apps-deployer`) e um `kustomization.yaml` com os dois arquivos.

2. Registre a aplicação em `clusters/dev/apps/kustomization.yaml`:
   ```yaml
   resources:
     - example-app
     - meu-app
   ```

3. Comite no Git. O Flux CD fará o deploy e provisionará todos os recursos automaticamente!

### Como deployar aplicações de terceiros (via HelmRepository + HelmRelease)

Para ferramentas de mercado ou bancos de dados que já possuem um Helm Chart oficial mantido pela comunidade (ex: Redis, PostgreSQL, Grafana, RabbitMQ), você declara o `HelmRepository` e o `HelmRelease` correspondente:

1. Crie o manifesto na pasta de apps (ex: `clusters/dev/apps/redis/release.yaml`):
   ```yaml
   apiVersion: source.toolkit.fluxcd.io/v1
   kind: HelmRepository
   metadata:
     name: bitnami
     namespace: flux-system
   spec:
     interval: 1h
     url: https://charts.bitnami.com/bitnami
   ---
   apiVersion: helm.toolkit.fluxcd.io/v2
   kind: HelmRelease
   metadata:
     name: redis
     namespace: flux-system
   spec:
     interval: 15m
     targetNamespace: redis
     storageNamespace: redis
     install:
       createNamespace: true
       remediation:
         retries: 3
     chart:
       spec:
         chart: redis
         version: "<versão>" # sempre versão fixa (nunca ">="): consulte `helm search repo bitnami/redis`
         sourceRef:
           kind: HelmRepository
           name: bitnami
           namespace: flux-system
     values:
       # Values oficiais fornecidos pelo chart da Bitnami:
       architecture: standalone
       # Nunca desabilite a autenticação de bancos/caches: no incidente de dez/2026, serviços
       # sem senha (ClickHouse, Postgres com senha padrão) foram lidos livremente.
       auth:
         enabled: true
         existingSecret: redis-auth # Secret cifrado com SOPS no mesmo diretório
       master:
         persistence:
           enabled: true
           storageClass: "ceph-block" # Integração direta com o Rook-Ceph do cluster
           size: 8Gi
   ```

   Declare também o `Namespace` (`redis/namespace.yaml`), como o `make template` faz: o Helm instala com o `apps-deployer`, que só ganha permissão no namespace depois que ele existe.

2. Registre a aplicação em `clusters/dev/apps/kustomization.yaml`:
   ```yaml
   resources:
     - example-app
     - redis/namespace.yaml
     - redis/release.yaml
   ```

3. Comite no Git e sincronize com o Flux!

### Como autorizar comunicação direta entre Namespaces (Cross-Namespace)

Por padrão, a política de governança bloqueia chamadas diretas entre namespaces diferentes (evitando movimento lateral de possíveis atacantes). Caso um `app-b` precise receber requisições internas diretas vindas do `app-a`, você pode autorizar de duas formas:

#### Opção 1: Declarando no `release.yaml` do App (via `app-template`)
Basta adicionar a seção `networkPolicy.allowFromNamespaces`:
```yaml
values:
  networkPolicy:
    allowFromNamespaces:
      - app-a
      - backend
```

#### Opção 2: Adicionando a Label no Namespace (via Kyverno)
O Kyverno detecta a label `allow-traffic-from` e cria a `NetworkPolicy` de liberação automaticamente:
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: app-b
  labels:
    allow-traffic-from: "app-a"
```

### Como criar e criptografar um novo Secret
1. Configure seu terminal:
   ```bash
   # Acesso só a partir de redes internas/VPN. A CA interna vem do cluster:
   kubectl -n cert-manager get secret internal-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > openbao-ca.crt
   export VAULT_ADDR="https://openbao.lappis.rocks"
   export VAULT_CACERT="$PWD/openbao-ca.crt"
   bao login -method=userpass username=<seu-usuario>   # token PESSOAL, 8h
   export VAULT_TOKEN="$(bao print token)"
   ```

2. Crie o arquivo do segredo (ex: `clusters/dev/apps/meu-app/secret.yaml`) e criptografe:
   ```bash
   sops --config clusters/dev/.sops.yaml encrypt --in-place clusters/dev/apps/meu-app/secret.yaml
   ```

3. Comite no Git e sincronize com o Flux:
   ```bash
   git add clusters/dev/apps/
   git commit -m "feat: add secure secret"
   git push origin main
   flux reconcile kustomization 05-apps --with-source
   ```

### Como disparar um backup manual com Velero
> ⏸️ Só funciona depois de religar o Velero (ver [`docs/ferramentas/velero.md`](docs/ferramentas/velero.md)).

```bash
# 1. Criar backup de um namespace específico
velero backup create backup-manual-app --include-namespaces=example-app --wait

# 2. Inspecionar o status do backup
velero backup describe backup-manual-app

# 3. Listar backups disponíveis
velero backup get
```

### Como verificar a saúde do Storage Ceph
```bash
kubectl get cephcluster -n rook-ceph
kubectl get cephblockpool -n rook-ceph
kubectl get pvc -A
```

---

## 7. Procedimento de Bootstrap (Do Zero)

Com o kubeconfig do cluster novo, na raiz do repositório:

```bash
export KUBECONFIG=~/.kube/<cluster>
make bootstrap
```

O `make bootstrap` (`scripts/bootstrap.sh`) faz tudo em ordem e pode ser rodado de novo: cada etapa é pulada se já estiver feita.

1. **Confirma o cluster de destino** (mostra contexto, servidor e nós; só segue com `sim`).
2. **Instala o Flux Operator e o Flux.** O operador entra por `helm` e recebe o `FluxInstance` (`clusters/dev/flux-system/flux-instance.yaml`); ele instala os controllers e o sync do Git. A partir daí o Git manda, inclusive na versão do Flux e do operador.
3. **Cria o Secret `sops-age`** a partir de `sops.agekey` (ou `~/.config/sops/age/keys.txt`).
4. **Espera as fases 00 a 04** e o pod do OpenBao.
5. **Inicializa o OpenBao** (`bao operator init`, Shamir 3 de 5). As 5 chaves e o root token aparecem **só no seu terminal**: entregue cada chave a um custodiante diferente (fora do Git, do cluster e de chats).
6. **Destrava (unseal)** pedindo 3 chaves, digitadas sem eco.
7. **Exporta a CA interna** (`openbao-ca.crt`) e acessa o OpenBao por `https://openbao.lappis.rocks` ou, sem DNS/borda, por port-forward em `localhost:8200`.
8. **Configura o OpenBao** (`governance/openbao/bootstrap.sh`): audit, transit `sops-key`, políticas, auth `kubernetes` (Flux) e `userpass` (pessoas).
9. **Cria o seu login pessoal e revoga o root token.** Se precisar de root de novo, gere um temporário com o quórum de custodiantes (`bao operator generate-root`).
10. **Dispara o rotator uma vez** (`kubectl create job --from=cronjob/openbao-sops-token-rotator`), para o Flux já ter o token de decriptação sem esperar o CronJob de 4h.

Pré-requisitos na máquina: `kubectl`, `helm`, `curl` e a CLI `bao` (`brew install openbao`).

O script só sobe clusters novos ou já instalados pelo Flux Operator. Num cluster com o Flux do `flux bootstrap` antigo (`gotk-components.yaml`) ele para: ver [`docs/ferramentas/flux.md` › Migração](docs/ferramentas/flux.md#migração).

Nada de segredo é gravado em arquivo: as chaves de unseal e o root token só passam pelo terminal. Antes, ficavam no `unseal-keys.yaml`, cifrado só com age: quem tivesse a chave age virava root do OpenBao, e o segundo fator do SOPS deixava de existir.

**OpenBao novo = recifrar os segredos.** Cada bootstrap cria uma `sops-key` nova, e os arquivos de `security/` e `apps/` cifrados com o OpenBao anterior deixam de decifrar no Flux (`cannot get sops data key`). Com as duas chaves age (cluster + break-glass) e logado no OpenBao novo, rode `sops rotate --in-place <arquivo>` em cada um, commite e reconcilie. Passo a passo em [`docs/fluxos.md`](docs/fluxos.md#openbao-novo).

Depois disso, o CronJob `openbao-sops-token-rotator` mantém o token de decriptação do Flux (a cada 4h). Alvos avulsos continuam disponíveis: `make bao-status`, `make bao-unseal`, `make openbao-bootstrap`, `make openbao-operator`.
