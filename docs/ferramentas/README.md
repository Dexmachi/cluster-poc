# Ferramentas

Cada ferramenta tem uma página com: o que é, por que está aqui, onde está configurada, como
funciona neste cluster, como operar e o que ainda falta.

Para instalar uma ferramenta nova seguindo o mesmo padrão, veja [Ferramenta nova](../nova-ferramenta.md).

## No cluster (gerenciadas pelo Flux)

| Ferramenta | Camada | Fase | Namespace | Versão | Em uma frase |
|---|---|---|---|---|---|
| [Flux](flux.md) | GitOps | — | `flux-system` | v2.9.5 | Aplica o Git no cluster, em fases ordenadas, e decifra os segredos SOPS |
| [Flux Operator](flux.md#instalação-flux-operator--fluxinstance) | GitOps | — | `flux-system` | 0.64.0 | Instala e mantém o Flux a partir do `FluxInstance`; serve a [interface web](flux.md#interface-web) |
| [Kyverno](kyverno.md) | Governança | 01 | `kyverno` | chart 3.10.0 | Valida, altera e gera recursos: onboarding de namespaces e regras de segurança |
| [Policy Reporter](policy-reporter.md) | Governança | 01 | `kyverno` | chart 3.11.2 | Painel com as violações das políticas do Kyverno |
| [cert-manager](cert-manager.md) | Governança | 01 | `cert-manager` | v1.21.3 | Emite certificados: Let's Encrypt para rotas públicas e uma CA interna |
| [Rook-Ceph](rook-ceph.md) | Storage | 02 | `rook-ceph` | Rook v1.21.3, Ceph v19.2.0 | Storage em bloco replicado (`ceph-block`) para os PVCs |
| [Traefik](traefik.md) | Borda | 03 | `traefik` | chart 43.0.0 | Entrada HTTP(S) do cluster, TLS e roteamento por host |
| [CoreDNS (split-horizon)](traefik.md#dns-interno-split-horizon) | Borda | 03 | `kube-system` | do RKE2 | Faz `openbao.lappis.rocks` resolver para o Traefik dentro do cluster |
| [OpenBao](openbao.md) | Segredos | 04 | `openbao` | chart 0.30.8 | Cofre: chave transit do SOPS, logins pessoais e audit |
| [Vector](openbao.md#audit) | Segredos / detecção | 04 | `openbao` | 0.63.0 | Sidecar que leva o audit do OpenBao à VM de audit, com mTLS |
| [Teleport (agente)](teleport.md) | Acesso de pessoas | 04 | `teleport` | 18.11.14 | Liga o cluster ao Teleport externo (suspenso até configurar) |
| [Velero](velero.md) | Backup | — | `velero` | chart 12.2.5 | Backup do cluster (desligado até existir o RustFS) |
| [app-template](app-template.md) | Apps | 05 | por app | 1.1.0 | Helm chart próprio com padrões seguros para publicar apps |

## Na máquina dos operadores

| Ferramenta | Página | Para quê |
|---|---|---|
| SOPS + age | [sops.md](sops.md) | Cifrar segredos antes de irem para o Git |
| `bao` (CLI do OpenBao) | [openbao.md](openbao.md#operação) | Login pessoal, unseal, administração |
| `kubectl`, `flux` | [flux.md](flux.md#operação) | Operar o cluster |

## Fora do cluster e deste repositório

| Ferramenta | Onde | Página |
|---|---|---|
| RKE2 (CIS, audit log da API, kube-vip) e Cilium | role `rke2` do Ch-aOS (`chaos-proxmox/src/roles/rke2.py`) | [cilium-rke2.md](cilium-rke2.md) |
| Teleport (Auth/Proxy) | VM própria | [teleport.md](teleport.md) |
| VM de audit | VM própria | [openbao.md](openbao.md#audit) |
| RustFS (S3 para o Velero) | pendente | [velero.md](velero.md) |
