# Traefik

## O que é

Proxy reverso e Ingress Controller. Recebe o tráfego HTTP(S) que chega aos nós e o encaminha
para o Service certo, pelo nome do host.

## Por que está aqui

É a única porta de entrada das apps e do OpenBao. Concentra TLS, redirecionamento para HTTPS,
autenticação (middlewares), allowlist de IP e access log.

## Onde está

| O quê | Arquivo |
|---|---|
| Instalação (chart 43.0.0, namespace `traefik`) | `clusters/dev/base/platform/traefik/traefik-release.yaml` |
| Dashboard (rota, basic auth, allowlist) | `clusters/dev/base/platform/traefik-config/ir.yaml`, `middleware.yaml`, `dashboard-auth.yaml` |
| ClusterIssuer do Let's Encrypt | `clusters/dev/base/platform/traefik-config/cluster-issuer.yaml` |
| DNS interno (split-horizon) | `clusters/dev/base/platform/traefik-config/coredns-split-horizon.yaml` |
| Rota do OpenBao | `clusters/dev/base/security/openbao/ir.yaml` |

Fases `03-platform` (instalação) e `03-platform-config` (o que usa os CRDs).

## Como funciona aqui

- **DaemonSet + `externalTrafficPolicy: Local`:** um Traefik por nó, sem SNAT. O Traefik vê o
  IP real do cliente, e por isso os `ipAllowList` funcionam e o access log mostra a origem
  real. No incidente, o SNAT escondeu o IP do atacante.
- **NodePorts fixos:** `web` em 31972 (porta 80) e `websecure` em 31973 (porta 443). A borda
  encaminha 80 → `<nó>:31972` e 443 → `<nó>:31973`.
- **Só HTTPS:** todo HTTP é redirecionado para HTTPS no entrypoint.
- **Sem rotas entre namespaces:** `allowCrossNamespace: false`. Uma IngressRoute só usa
  Services e Middlewares do próprio namespace.
- **Access log em JSON**, para o Wazuh.
- **Toda rota declara a autenticação** (`security.lappis.rocks/auth`) ou a justificativa para
  ser pública (`security.lappis.rocks/public`). Regra do [Kyverno](kyverno.md); o
  [app-template](app-template.md) preenche as annotations.

### Dashboard

`https://traefik.lappis.rocks` (pela borda) ou `https://traefik.lappis.rocks:31973` (direto no
nó), só no entrypoint `websecure`, com basic auth e allowlist de redes RFC 1918. Em HTTP, ou
fora do host certo, responde 404.

### OpenBao em TLS passthrough

A `IngressRouteTCP` do OpenBao roteia por SNI (`openbao.lappis.rocks`) **sem terminar o TLS**:
o certificado que o cliente vê é o do próprio OpenBao (CA interna). Tem allowlist de redes
internas.

Consequência: um `kubectl port-forward` para o Service do **Traefik** chega com origem
`127.0.0.1`, fora da allowlist, e o handshake TLS nunca termina. Para acessar por
port-forward, use o Service do OpenBao direto
(`kubectl -n openbao port-forward svc/openbao-openbao 8200:8200`).

## DNS interno (split-horizon)

O SOPS grava o endereço do OpenBao **dentro de cada arquivo cifrado**
(`https://openbao.lappis.rocks/v1/transit/keys/sops-key`). Quem decifra no cluster é o
`kustomize-controller`, de dentro de um pod, onde esse nome não resolveria (ou resolveria para a
borda, por fora).

O `coredns-split-horizon.yaml` é um `HelmChartConfig` do `rke2-coredns` com o plugin
`rewrite`: dentro do cluster, `openbao.lappis.rocks` vira
`traefik-traefik.traefik.svc.cluster.local`. O pod chega ao Traefik na 443 e segue pelo mesmo
caminho TLS passthrough de quem vem de fora. A allowlist aceita o IP do pod (10.42.0.0/16).

O campo `servers` do chart substitui a lista inteira, por isso o arquivo copia o bloco padrão do
CoreDNS do RKE2 e acrescenta só o `rewrite`. Ao atualizar o RKE2, confira se o bloco padrão
mudou.

## Operação

```bash
make ingress
kubectl -n traefik logs ds/traefik-traefik -f   # access log JSON
```

## Pendências

- Provedor de autenticação para as apps (oauth2-proxy + IdP). Hoje as apps usam basic auth,
  allowlist ou justificativa pública.
- Ajustar as allowlists (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) para as faixas reais
  da VPN e da rede de administração.
