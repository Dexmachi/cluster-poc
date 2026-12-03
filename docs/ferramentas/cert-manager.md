# cert-manager

## O que é

Operador que emite e renova certificados TLS a partir de `Certificate`s declarados no Git.

## Por que está aqui

Duas necessidades diferentes:

1. **Rotas públicas** (dashboard do Traefik, apps) precisam de certificado confiável pelos
   navegadores: Let's Encrypt.
2. **Tráfego interno** (OpenBao, audit) precisa de TLS sem depender de nome público: uma CA
   própria do cluster.

## Onde está

| O quê | Arquivo |
|---|---|
| Instalação (v1.21.3, namespace `cert-manager`) | `clusters/dev/base/platform/governance/cert-manager/release.yaml` |
| ClusterIssuer `letsencrypt-prod` (ACME HTTP-01 via Traefik) | `clusters/dev/base/platform/traefik-config/cluster-issuer.yaml` |
| CA interna e certificados do OpenBao | `clusters/dev/base/security/openbao/tls.yaml` |
| Certificado de cliente do Vector | `clusters/dev/base/security/openbao/audit-forwarder.yaml` |

## Como funciona aqui

### Let's Encrypt

`letsencrypt-prod` resolve o desafio HTTP-01 por um Ingress temporário do Traefik
(`cm-acme-http-solver-*`). O redirect HTTP→HTTPS do Traefik não atrapalha o desafio.
As políticas de rota e de token de SA ignoram esses solvers (exclusão em `matchConditions`).

### CA interna

```mermaid
flowchart TD
    SS[ClusterIssuer internal-selfsigned] --> CA["Certificate internal-ca<br/>(CA, ECDSA P-384, 10 anos)<br/>ns cert-manager"]
    CA --> CI[ClusterIssuer internal-ca]
    CI --> S["openbao-server-tls<br/>(servidor do OpenBao, 1 ano)"]
    CI --> B["openbao-ca-bundle<br/>(ns flux-system: só para expor o ca.crt)"]
    CI --> V["openbao-audit-forwarder-tls<br/>(cliente mTLS do Vector, 90 dias)"]
```

- `openbao-server-tls` tem nos SANs o nome público, o Service, o endereço de cada réplica do
  raft (`*.openbao-openbao-internal`) e os Services `active`/`standby`.
- `openbao-ca-bundle` existe só para colocar o `ca.crt` no `flux-system`, onde o
  `kustomize-controller` e o rotator de token o montam.
- A VM de audit usa um certificado de servidor emitido pela mesma CA.

Para exportar a CA (é pública):

```bash
kubectl -n cert-manager get secret internal-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > openbao-ca.crt
```

## Operação

```bash
kubectl get certificates -A
kubectl describe certificate <nome> -n <ns>
make ingress            # rotas e certificados
```

## Cuidados

- O OpenBao só relê o certificado ao reiniciar. Quando o cert-manager renovar o
  `openbao-server-tls` (30 dias antes de vencer), reinicie as réplicas uma por vez, e faça o
  unseal de cada uma.
- A CA interna vale 10 anos. Trocá-la exige redistribuir o `openbao-ca.crt` para os operadores
  e para a VM de audit.
