# OpenBao

## O que é

Cofre de segredos, fork aberto do HashiCorp Vault. Aqui ele não guarda os segredos das apps:
ele guarda uma **chave de criptografia** (transit) que o SOPS usa como um dos fatores para
cifrar e decifrar os arquivos do Git.

## Por que está aqui

- Com só a chave age, quem a tivesse (ela foi versionada) lia todos os segredos. Com o OpenBao
  como fator, decifrar exige também um login pessoal e autorizado, e cada operação fica
  registrada no audit com a identidade de quem fez.
- Devs podem **cifrar** sem conseguir **ler** o que já existe.

## Onde está

| O quê | Arquivo |
|---|---|
| Instalação (chart 0.30.8, namespace `openbao`) | `clusters/dev/base/security/openbao/release.yaml` |
| TLS (CA interna) | `clusters/dev/base/security/openbao/tls.yaml` |
| Rota (TLS passthrough) e NetworkPolicy | `clusters/dev/base/security/openbao/ir.yaml` |
| Rotator do token do Flux | `clusters/dev/base/security/openbao/token-rotator.yaml` |
| Audit para a VM (Vector) | `clusters/dev/base/security/openbao/audit-forwarder.yaml` |
| Políticas de acesso | `governance/openbao/policies/*.hcl` |
| Configuração (transit, políticas, auth) | `governance/openbao/bootstrap.sh` |
| Login de operador | `governance/openbao/add-operator.sh` |
| Bootstrap guiado | `scripts/bootstrap.sh` (`make bootstrap`) |

Fase `04-security`.

## Como funciona aqui

### Servidor

- **HA com raft, 3 réplicas** (`openbao-openbao-0..2`), cada uma com PVC `ceph-block` de 5Gi.
  O OpenBao 2.x não tem mais o backend `file`.
- As réplicas entram no raft sozinhas (`retry_join` para as outras duas), validando o TLS com a
  CA interna. Cada réplica precisa de unseal próprio.
- `service_registration "kubernetes"`: os Services `openbao-openbao-active` e `-standby`
  apontam para o líder e para os outros.
- **TLS no listener** (`openbao-server-tls`), TLS 1.2+. Service `ClusterIP`, sem NodePort.
- **NetworkPolicy:** só o `traefik` e o `flux-system` falam com a porta 8200.
- Container sem capabilities e sem escalonamento de privilégio (PSA `restricted`).
- **Unseal manual, Shamir 3 de 5.** As chaves ficam com custodiantes; nunca no Git, no cluster
  ou em chats.

### Acesso externo

`https://openbao.lappis.rocks` → borda → [Traefik](traefik.md#openbao-em-tls-passthrough) (TLS
passthrough, allowlist) → OpenBao. Dentro do cluster, o mesmo nome resolve para o Traefik pelo
[split-horizon](traefik.md#dns-interno-split-horizon).

### Quem pode o quê

| Quem | Autenticação | Política | Pode |
|---|---|---|---|
| Dev | `userpass`, token de 8h (máx. 12h) | `sops-encrypt` | cifrar; não lê o que existe |
| Plataforma | `userpass`, 8h | `sops-encrypt` + `sops-decrypt` | ler segredos, desde que também tenha uma chave age |
| Admin do OpenBao | `userpass`, 8h | + `openbao-admin` | políticas, auth, configurar e rotacionar a chave; não apaga a chave, não exporta, não desliga audit |
| Flux | auth `kubernetes`, SA `sops-token-rotator`, role `flux-sops`, 12h | `flux-sops-decrypt` | só `transit/decrypt/sops-key` |
| Root | — | — | revogado depois do setup; root novo só com quórum (`bao operator generate-root`) |

A chave `transit/sops-key` é `aes256-gcm96`, com `deletion_allowed=false` e não exportável.

### Token do Flux (rotator)

CronJob `openbao-sops-token-rotator` (`flux-system`, a cada 4h):

1. roda com a SA `sops-token-rotator`, que só tem `patch` no Secret `sops-age` (escreve o token,
   mas não lê a chave age que está no mesmo Secret);
2. faz login no OpenBao pelo auth `kubernetes` (role `flux-sops`) e recebe um token de 12h, só
   de decrypt;
3. grava o token na chave `sops.vault-token` do `sops-age`. O Flux relê o Secret a cada
   reconciliação.

Com token de 12h e execução a cada 4h, sobram duas tentativas antes de o token expirar.
O `make bootstrap` dispara a primeira execução na etapa 10; depois, `make rotate-token` força
uma nova.

### Audit

Dois audit devices, declarados no config do servidor (desde a v2.3.2 o OpenBao só aceita criar
audit device pela API com `unsafe_allow_api_audit_creation`):

```mermaid
flowchart LR
    Bao[OpenBao] -- "audit file" --> Stdout["stdout do pod<br/>(kubectl logs)"]
    Bao -- "audit socket<br/>127.0.0.1:9090" --> Vector["Vector<br/>(sidecar)"]
    Vector -- "TCP + mTLS<br/>JSON por linha" --> VM["VM de audit<br/>AUDIT_VM:6514"]
    Vector -. "VM fora do ar" .-> Buffer[("buffer em disco<br/>1 GiB, drop_newest")]
```

- **Por que o Vector no meio:** o device `socket` do OpenBao não tem TLS, e um audit device que
  trava **bloqueia todas as requisições** do OpenBao. Com o Vector em localhost, a VM fora do ar
  só enche o buffer; o OpenBao segue respondendo e o Flux segue decifrando.
- **Dois devices:** se um falhar, o OpenBao continua com audit pelo outro.
- **mTLS:** o Vector apresenta um certificado de cliente da CA interna
  (`openbao-audit-forwarder-tls`) e valida o servidor da VM pela mesma CA.
- Os valores sensíveis vão em HMAC no audit.

Na VM de audit, o receptor (rsyslog com gtls, Vector, Fluent Bit, syslog-ng...) precisa escutar
TCP com TLS, usar um certificado de servidor da CA interna com o IP/DNS da VM nos SANs, exigir
certificado de cliente e aceitar a porta só dos IPs dos nós.

## Operação

```bash
make bao-status                     # seal e saúde de todas as réplicas
make bao-unseal POD=openbao-openbao-1
make openbao-operator OPERATOR=fulano PROFILE=dev|platform|admin
make rotate-token                   # força a renovação do token do Flux

export VAULT_ADDR=https://openbao.lappis.rocks
export VAULT_CACERT=$PWD/openbao-ca.crt
bao login -method=userpass username=<usuario>
```

Depois de um restart, cada réplica volta **selada** e precisa de 3 chaves. Enquanto as réplicas
estiverem seladas, o rotator falha e, depois que o token atual expirar, o Flux para de decifrar.

## Pendências

- `AUDIT_VM:6514` em `audit-forwarder.yaml`: preencher quando a VM de audit existir. Até lá o
  Vector guarda os eventos no buffer.
- Backup do raft (`bao operator raft snapshot save`), junto com o Velero/RustFS. Perder o raft
  não perde os segredos (o break-glass age decifra, ver [SOPS](sops.md#recuperação)), mas perde
  logins, políticas e a chave transit.
- Auto-unseal (KMS externo ou transit de outro OpenBao), para não depender de custodiantes a
  cada restart.
- Login por OIDC no lugar do `userpass` (há um esqueleto comentado em `bootstrap.sh`).
