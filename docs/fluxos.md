# Fluxos

Como as ferramentas trabalham juntas. Cada ferramenta tem a própria página em
[ferramentas/](ferramentas/README.md).
Para instalar uma ferramenta de plataforma nova, veja [Ferramenta nova](nova-ferramenta.md).

1. [Bootstrap do zero](#1-bootstrap-do-zero)
2. [Mudança no Git até o cluster (GitOps)](#2-mudança-no-git-até-o-cluster-gitops)
3. [Deploy de uma app nova](#3-deploy-de-uma-app-nova)
4. [Cifrar um segredo](#4-cifrar-um-segredo)
5. [Flux decifrando um segredo](#5-flux-decifrando-um-segredo)
6. [Requisição externa até a app](#6-requisição-externa-até-a-app)
7. [Acesso ao OpenBao](#7-acesso-ao-openbao)
8. [Audit](#8-audit)
9. [Acesso de pessoas ao cluster](#9-acesso-de-pessoas-ao-cluster)
10. [Recuperação](#10-recuperação)

---

## 1. Bootstrap do zero

Pré-requisito: nós provisionados pelo Ch-aOS (RKE2 com CIS, Cilium, kube-vip), kubeconfig na
máquina, `kubectl`, `helm`, `curl` e `bao`.

```bash
export KUBECONFIG=~/.kube/<cluster>
make bootstrap
```

```mermaid
sequenceDiagram
    actor Op as Operador
    participant S as make bootstrap
    participant K as Cluster
    participant O as Flux Operator
    participant F as Flux
    participant B as OpenBao

    Op->>S: confirma o cluster ("sim")
    S->>K: helm upgrade -i flux-operator
    S->>O: aplica o FluxInstance
    O->>F: instala os controllers e o sync do Git
    F->>K: fases 00 → 04 (Kyverno, Ceph, Traefik, OpenBao...)
    S->>K: cria sops-age (chave age)
    S->>B: bao operator init (5 chaves, quórum 3)
    B-->>Op: chaves e root token (só no terminal)
    Op->>S: 3 chaves por réplica (sem eco)
    S->>B: unseal de cada réplica
    S->>B: governance/openbao/bootstrap.sh (transit, políticas, auth)
    Op->>S: cria o próprio login
    S->>B: revoga o root token
    S->>K: dispara o rotator (token do Flux)
    F->>K: 05-apps decifra e aplica
```

| Etapa | O que acontece | Se falhar |
|---|---|---|
| 1 | Mostra contexto, servidor e nós; só segue com `sim` | — |
| 2 | Instala o Flux Operator (helm) e aplica o `FluxInstance`; o operador instala o Flux, e a partir daí o Git manda | `kubectl -n flux-system describe fluxinstance flux` |
| 3 | Cria `sops-age` com a chave age (não sobrescreve se já existir) | `make init-sops` |
| 4 | Espera as fases 00 a 04 e o pod do OpenBao (que depende do PVC no Ceph) | `make status`; PVC pendente costuma ser Ceph/CSI |
| 5 | `bao operator init`: as chaves aparecem **só** no terminal | — |
| 6 | Unseal de cada réplica, em ordem, esperando cada uma entrar no raft | `make bao-status` |
| 7 | Exporta a CA (`openbao-ca.crt`) e usa `openbao.lappis.rocks` ou port-forward | — |
| 8 | Configura o OpenBao com o root token (lido sem eco) | `make openbao-bootstrap` |
| 9 | Cria o seu login e revoga o root | `make openbao-operator` |
| 10 | Dispara o rotator para o Flux já ter token | `make rotate-token` |

**Depois de um OpenBao novo,** os arquivos de `security/` e `apps/` cifrados com o OpenBao anterior precisam ser cifrados de novo (ver [Recuperação](#openbao-novo)).

Nunca cole a saída da etapa 5 em chat, ticket ou log.

---

## 2. Mudança no Git até o cluster (GitOps)

```mermaid
flowchart LR
    Dev[Merge request] --> Main[(main)]
    Main -- "poll a cada 1-2 min" --> SC[source-controller]
    SC --> KC[kustomize-controller]
    KC -- "decifra SOPS<br/>(fases 03-config, 04, 05)" --> KC
    KC -- "server-side apply" --> API[API do Kubernetes]
    API -- "admission" --> Ky[Kyverno]
    Ky -- "permite / altera / bloqueia" --> API
    KC -- "HelmRelease" --> HC[helm-controller]
    HC --> API
```

1. A mudança entra na `main` por merge request (as regras de `governance/` passam por revisão).
2. O `source-controller` baixa a revisão nova.
3. Cada `Kustomization` (fase) cujas dependências estão prontas renderiza o seu caminho,
   decifra os Secrets (se a fase tiver `decryption`) e aplica.
4. Toda escrita passa pelo Kyverno. Uma violação faz a fase falhar com a mensagem da política.
5. `HelmRelease`s viram releases Helm pelo `helm-controller`.
6. `prune: true`: o que sai do Git sai do cluster (namespaces de plataforma têm
   `prune: disabled`).

Para não esperar o poll: `make reconcile` (tudo) ou `make reconcile-apps` (só a fase 05).

---

## 3. Deploy de uma app nova

```mermaid
sequenceDiagram
    actor Dev
    participant Git
    participant F as Flux (apps-deployer)
    participant Ky as Kyverno
    participant H as helm-controller
    participant NS as Namespace da app

    Dev->>Git: make template APP=x; edita; registra; push
    F->>NS: cria o Namespace x
    Ky->>NS: PSA restricted (MutatingPolicy)
    Ky->>NS: default-isolation, Roles view/dev,<br/>RoleBindings Teleport e apps-deployer
    F->>H: HelmRelease x (SA apps-deployer)
    Ky-->>H: valida: SA, namespace, storageNamespace
    H->>NS: Deployment, Service, IngressRoute, Certificate...
    Ky-->>NS: valida pods (tag, SA token, nodeName) e rota (auth)
```

O que cada camada garante sem a app pedir:

| Camada | O que a app ganha |
|---|---|
| PSA `restricted` | sem root, sem `hostPath`, sem `privileged` |
| `default-isolation` | só recebe do Traefik e do próprio namespace; só sai para o próprio namespace e o DNS |
| RBAC | grupos `teleport:x:view/dev/admin` prontos; o Flux é `admin` só ali |
| `app-template` | root FS só leitura, sem token de SA, HTTPS, cabeçalhos de segurança |
| Kyverno | não sobe imagem `latest`, rota sem decisão de auth ou pod no control-plane |

Comunicação com outros namespaces, IPs externos ou internet: `networkPolicy` do
[app-template](ferramentas/app-template.md#rede) ou label `allow-traffic-from`.

---

## 4. Cifrar um segredo

```mermaid
sequenceDiagram
    actor P as Pessoa
    participant B as OpenBao
    participant S as sops (local)
    participant G as Git

    P->>B: bao login -method=userpass (token de 8h)
    P->>S: make encrypt FILE=secret.yaml
    S->>S: gera data key, cifra data/stringData
    S->>S: divide a data key em 3 partes (Shamir 2 de 3)
    S->>S: parte 1 → age do cluster; parte 3 → age break-glass
    S->>B: transit/encrypt/sops-key (parte 2)
    B-->>S: parte 2 cifrada (audit registra quem cifrou)
    S->>G: arquivo cifrado (com o endereço do OpenBao dentro)
```

Quem só tem `sops-encrypt` cifra, mas não consegue ler o que existe. Detalhes em
[SOPS](ferramentas/sops.md).

---

## 5. Flux decifrando um segredo

```mermaid
sequenceDiagram
    participant CJ as CronJob rotator (a cada 4h)
    participant B as OpenBao
    participant SA as Secret sops-age
    participant KC as kustomize-controller
    participant DNS as CoreDNS
    participant T as Traefik

    CJ->>B: login auth kubernetes (JWT da SA sops-token-rotator)
    B-->>CJ: token 12h, só transit/decrypt
    CJ->>SA: patch sops.vault-token

    Note over KC: reconciliação de uma fase com decryption
    KC->>SA: lê age.agekey e sops.vault-token
    KC->>KC: parte 1 da data key com a chave age
    KC->>DNS: openbao.lappis.rocks?
    DNS-->>KC: Service do Traefik (split-horizon)
    KC->>T: TLS (SNI openbao.lappis.rocks)
    T->>B: passthrough
    B-->>KC: parte 2 decifrada (audit registra o Flux)
    KC->>KC: 2 de 3 partes: data key → Secret em claro, só em memória
    KC->>KC: aplica o Secret no cluster
```

Pontos que já quebraram:

- **Sem token** (rotator ainda não rodou, ou OpenBao selado por mais de 12h): `cannot get sops
  data key`. Resolva o OpenBao e rode `make rotate-token`.
- **OpenBao novo:** o token é válido, mas a `sops-key` é outra. Mesmo erro. Ver
  [Recuperação](#openbao-novo).
- **Nome não resolve no pod:** falta o split-horizon do CoreDNS.

---

## 6. Requisição externa até a app

```mermaid
flowchart LR
    C[Cliente] -- "443" --> Borda[Roteador de borda]
    Borda -- "nó:31973" --> T["Traefik (DaemonSet)<br/>externalTrafficPolicy: Local"]
    T -- "HTTP → 301 HTTPS" --> C
    T -- "TLS (Let's Encrypt)<br/>auth + allowlist + headers" --> Svc[Service da app]
    Svc --> Pod[Pod]
```

1. A borda encaminha 80 → `<nó>:31972` e 443 → `<nó>:31973`.
2. Sem SNAT (`externalTrafficPolicy: Local`): o Traefik vê o IP real do cliente.
3. HTTP é redirecionado para HTTPS.
4. A IngressRoute aplica os middlewares da app: autenticação (forward auth, basic auth ou
   allowlist) e cabeçalhos de segurança.
5. A NetworkPolicy `default-isolation` aceita o tráfego porque ele vem do namespace `traefik`.
6. O access log em JSON registra origem, host, rota e status.

---

## 7. Acesso ao OpenBao

| De onde | Caminho |
|---|---|
| Máquina de operador (rede interna/VPN) | `https://openbao.lappis.rocks` → borda → Traefik (SNI, passthrough, allowlist) → OpenBao |
| Pod no cluster (Flux) | mesmo nome → CoreDNS reescreve para o Service do Traefik → passthrough → OpenBao |
| Rotator de token | direto no Service `openbao-openbao.openbao.svc:8200` |
| Sem DNS/borda (bootstrap) | `kubectl -n openbao port-forward svc/openbao-openbao 8200:8200` |

Em todos, o TLS termina no próprio OpenBao, com o certificado da CA interna
(`VAULT_CACERT=openbao-ca.crt`). Port-forward para o **Traefik** não funciona: a origem
`127.0.0.1` está fora da allowlist e o handshake fica em loop.

---

## 8. Audit

| Fonte | O que registra | Para onde vai |
|---|---|---|
| OpenBao | toda operação, com a identidade (login, cifrar, decifrar, mudar política) | stdout do pod e VM de audit (Vector, mTLS) |
| API do Kubernetes | requisições à API (política do RKE2) | `/var/lib/rancher/rke2/server/logs/audit.log` nos control-planes → Wazuh |
| Traefik | access log JSON (IP real) | stdout dos pods do Traefik → Wazuh |
| Teleport | sessões de kubectl e SSH, gravadas | Teleport (fora do cluster) |
| Kyverno | violações de política | PolicyReports, [Policy Reporter](ferramentas/policy-reporter.md) |

O audit do OpenBao nunca trava o cofre: se a VM de audit cair, o Vector guarda até 1 GiB em
disco e a cópia no stdout continua completa. Detalhes em
[OpenBao › Audit](ferramentas/openbao.md#audit).

Pendentes: endereço da VM de audit, agente Wazuh nos nós e coleta do audit log da API e do
access log do Traefik.

---

## 9. Acesso de pessoas ao cluster

```mermaid
flowchart LR
    P[Pessoa] -- "tsh login<br/>SSO + MFA" --> TP[Teleport Proxy<br/>fora do cluster]
    TP -- "role → grupo K8s" --> Ag[teleport-kube-agent<br/>conexão de saída]
    Ag --> API[API do Kubernetes]
    API -- "RBAC do grupo" --> R{teleport:ns:view/dev/admin<br/>teleport:platform:view/admin}
```

- A role do Teleport define o grupo; o RBAC no cluster define o que o grupo pode.
- Os grupos de app são gerados pelo Kyverno em cada namespace; os de plataforma estão em
  `platform-rbac.yaml`.
- `platform-admin` (cluster-admin) só por Access Request aprovado por outra pessoa, por 1h.
- Ninguém tem kubeconfig de longa duração no dia a dia.

O agente está suspenso até o Teleport ser configurado (ver [Teleport](ferramentas/teleport.md)).

---

## 10. Recuperação

### Réplica do OpenBao reiniciou

Ela volta selada. `make bao-status` mostra qual; `make bao-unseal POD=<pod>` pede 3 chaves.
Enquanto houver uma réplica ativa, o cluster segue funcionando.

### Todas as réplicas reiniciaram

O OpenBao fica indisponível até o unseal. O Flux continua com o último token por até 12h;
depois disso, as fases 04 e 05 param de decifrar (o que já está aplicado continua rodando).
Faça o unseal e rode `make rotate-token`.

### OpenBao novo

Bootstrap do zero ou raft perdido: a `sops-key` é outra e os arquivos antigos não decifram pelo
caminho do Flux. Com as duas chaves age (cluster + break-glass):

```bash
export SOPS_AGE_KEY_FILE=<arquivo com as duas chaves age>
export VAULT_ADDR=... VAULT_CACERT=... VAULT_TOKEN=...   # login no OpenBao novo
sops rotate --in-place <arquivo>                        # para cada arquivo de security/ e apps/
```

Depois: commit, push e `make reconcile`.

### Root perdido ou revogado

Root novo só com o quórum de custodiantes: `bao operator generate-root`. Use, faça o que
precisa e revogue de novo.

### Chaves de unseal expostas

Gere chaves novas com o quórum atual: `bao operator rotate-keys -init -key-shares=5
-key-threshold=3`, entregue as novas aos custodiantes e descarte as antigas.

### Cluster perdido

1. Provisionar os nós (Ch-aOS).
2. `make bootstrap`.
3. Recifrar os segredos para o OpenBao novo (acima).
4. Restaurar os dados com o Velero (quando o RustFS existir).
