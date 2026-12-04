# Governança

Este diretório é o **lugar único** onde ficam as regras do cluster: quem pode o quê, o que pode
rodar, quem fala com quem e como os segredos são protegidos. Os componentes (Traefik, Ceph,
OpenBao...) são instalados em `clusters/`; as **regras** que valem para eles ficam aqui.

- Toda mudança de regra passa por merge request neste diretório.
- O Flux aplica `kubernetes/` automaticamente (fases `00-governance-baseline` e `01-governance-policies`).
- `openbao/` e `teleport/` são aplicados por uma pessoa, com o próprio login (instruções em cada arquivo).
- O **painel** (Policy Reporter) mostra em tempo real o que está em conformidade e o que viola as regras.

```text
governance/
├── kubernetes/
│   ├── baseline/     # fase 00: PSA de cada namespace, RBAC de plataforma, SA do Flux para apps
│   ├── policies/     # fase 01: políticas do Kyverno
│   └── reporting/    # fase 01: painel (Policy Reporter UI)
├── openbao/          # políticas e configuração do OpenBao (fluxo SOPS)
└── teleport/         # roles e token de join do Teleport (acesso de pessoas)
```

---

## Camadas de segurança

Cada ferramenta tem uma página em [`docs/ferramentas/`](../docs/ferramentas/README.md). **Status:** ✅ ativo · ⚠️ parcial · ⏳ pendente (precisa de algo externo).

| Camada | O que protege | Controle | Onde | Status |
|---|---|---|---|---|
| **Kyverno** | Regras de namespace e gestão | Onboarding automático de namespaces (PSA, NetworkPolicy, RBAC); bloqueio de workloads em namespaces de sistema | `kubernetes/policies/policy-onboarding.yaml`, `policy-layers.yaml` | ✅ |
| **Cilium** | Tráfego interno e L7; visibilidade | `cni: cilium` e Hubble (role rke2 do Ch-aOS); egress por domínio via `networkPolicy.egress.toFQDNs` do `app-template` | `chaos-proxmox/src/roles/rke2.py`, `charts/app-template/templates/cilium-networkpolicy.yaml` | ⚠️ visibilidade só via Hubble CLI/port-forward; sem políticas L7 ainda |
| **NWP** | Tráfego L3/L4 | Default-deny de ingress **e** egress em todo namespace de aplicação (só DNS e o próprio namespace liberados); liberações explícitas no `app-template` | `policy-onboarding.yaml`, `charts/app-template/templates/networkpolicy.yaml` | ✅ |
| **PSA** | Escalação de privilégio pelos pods | PSA `restricted` em apps (rebaixamento máximo: `baseline`); nível fixo por namespace de plataforma; sem `nodeName` nem tolerations de control-plane | `kubernetes/baseline/namespaces.yaml`, `policy-pod-security.yaml` | ✅ |
| **RB** | RBAC de serviços | Pods de app sem token de SA (`automountServiceAccountToken: false`, preenchido pela `pod-security-defaults` quando o chart não declara); Flux instala apps com SA restrita (`apps-deployer`); Kyverno sem `cluster-admin` | `policy-serviceaccount-token.yaml`, `policy-pod-defaults.yaml`, `baseline/apps-deployer.yaml`, `baseline/kyverno-rbac.yaml`, `policy-flux-tenancy.yaml` | ✅ |
| **TP** | RBAC de pessoas | Teleport: grupos `teleport:<ns>:view/dev/admin` e `teleport:platform:view/admin`; MFA por sessão; admin só por Access Request | `teleport/roles.yaml`, `baseline/platform-rbac.yaml`, `clusters/dev/base/security/teleport/` | ⏳ agente suspenso até preencher o endereço do Teleport |
| **Ingress** | Exposição externa | Traefik: só HTTPS; toda rota declara autenticação ou justificativa pública; IP real do cliente | `policy-ingress-auth.yaml`, `clusters/dev/base/platform/traefik*/` | ⚠️ falta um provedor de autenticação (oauth2-proxy/IdP) |
| **Segredos** | Credenciais | SOPS com 2 de 3 fatores (age + OpenBao transit); tokens **pessoais** no OpenBao; Flux com token de 12h só para decifrar | `openbao/`, `clusters/dev/.sops.yaml`, `clusters/dev/base/security/openbao/` | ✅ |
| **Detecção** | Ataques em andamento | Wazuh (agente nos nós, audit log do Kubernetes, audit device do OpenBao, access log do Traefik) | fora do cluster | ⏳ agente Wazuh e audit log do Kubernetes ainda não configurados |
| **Supply chain** | O que entra no cluster | Flux + Helm com versões fixas; sem imagens `latest`; apps não instalam recursos de cluster | `policy-images.yaml`, `policy-flux-tenancy.yaml`, HelmReleases | ⚠️ assinatura de commits e de imagens comentada (depende de chaves) |
| **Backup** | Recuperação | Velero (desligado) | `clusters/dev/base/security/velero/` | ⏳ desligado até existir o S3 dedicado (RustFS); o object store do Ceph foi removido |

Camadas que ficam **fora** do cluster e deste repositório (nó e host): RKE2 com CIS, audit log da
API, firewall da `:6443`, SSH só com chave. Ver [`docs/ferramentas/cilium-rke2.md`](../docs/ferramentas/cilium-rke2.md).

---

## Fluxo de segredos (SOPS + OpenBao)

```text
                    ┌──────────── .sops.yaml: shamir_threshold 2 ────────────┐
  arquivo no Git ──►│ fator 1: age (cluster)                                 │
  (security/, apps/)│ fator 2: OpenBao transit/sops-key  ◄── token PESSOAL   │
                    │ fator 3: age (break-glass, offline)                    │
                    └────────────────────────────────────────────────────────┘
```

| Quem | Como se autentica no OpenBao | Política | Pode |
|---|---|---|---|
| Dev | login pessoal (`bao login -method=userpass`), token de 8h | `sops-encrypt` | **cifrar** segredos novos; não consegue ler os existentes |
| Plataforma | login pessoal, token de 8h | `sops-encrypt` + `sops-decrypt` | ler segredos, **desde que também tenha uma chave age** (2 fatores) |
| Admin do OpenBao | login pessoal, token de 8h | + `openbao-admin` | configurar políticas, auth e a chave (não apagá-la nem exportá-la) |
| Flux | auth `kubernetes` pela SA `sops-token-rotator`, token de 12h renovado a cada 4h | `flux-sops-decrypt` | só decifrar |
| Root token | — | — | **revogado** após o setup; root novo só com quórum de custodians (`bao operator generate-root`) |

O audit device do OpenBao registra cada operação de cifrar/decifrar com a identidade de quem fez.
Ele vai para dois lugares, declarados no config do servidor: o stdout do pod (cópia local) e a VM
de audit, fora do cluster, por um sidecar Vector com mTLS e buffer em disco
(`clusters/dev/base/security/openbao/audit-forwarder.yaml`). A VM fora do ar não trava o OpenBao.

**Uso no dia a dia:**
```bash
export VAULT_ADDR=https://openbao.lappis.rocks
export VAULT_CACERT=$PWD/openbao-ca.crt          # CA interna (ver README principal)
bao login -method=userpass username=<seu-usuario>
export VAULT_TOKEN="$(bao print token)"          # o sops lê o token daqui
make encrypt FILE=clusters/dev/apps/meu-app/secret.yaml
```

Como devs só cifram, `sops edit` num segredo existente não funciona para eles (editar exige
decifrar). Para trocar um valor, o dev gera o arquivo de novo e cifra.

**Configuração do OpenBao** (idempotente): `governance/openbao/bootstrap.sh`.
**Novo operador:** `governance/openbao/add-operator.sh <usuario> <dev|platform|admin>`.

---

## Painel (Policy Reporter)

```bash
kubectl -n kyverno port-forward svc/policy-reporter-ui 8082:8080
# http://localhost:8082
```

Sem Ingress, de propósito. Quando o agente do Teleport estiver ativo, publique como Teleport
App Access (autenticado e auditado).

## Interface do Flux

```bash
make flux-ui
# http://localhost:9080
```

Servida pelo Flux Operator, só por port-forward. Roda com a identidade fixa `flux-web:view`,
que só tem o ClusterRole `view` (`kubernetes/baseline/flux-web-rbac.yaml`): vê o estado do
GitOps, mas não dispara reconcile, suspend nem restart. Detalhes em
[`docs/ferramentas/flux.md`](../docs/ferramentas/flux.md#interface-web).

---

## Exceções

Toda exceção a uma regra fica **explícita e revisável** no Git:

| Regra | Como pedir exceção |
|---|---|
| Rota sem autenticação | annotation `security.lappis.rocks/public: "<justificativa>"` (ou `ingress.public` no `app-template`) |
| Pod com token de SA | annotation `security.lappis.rocks/sa-token: "<justificativa>"` **no pod** (ex.: `podAnnotations` do chart) |
| NodePort com `externalTrafficPolicy: Cluster` | annotation `security.lappis.rocks/nodeport-cluster: "<justificativa>"` no Service; o filtro de origem passa a ser o firewall dos nós |
| Namespace com PSA `baseline` | label `pod-security.kubernetes.io/enforce: baseline` no Namespace (nunca `privileged`) |
| Namespace de plataforma novo | adicionar em `kubernetes/baseline/namespaces.yaml` **e** nas listas de exclusão das políticas |
