# Documentação do cluster

Ponto de partida para entender o que roda no cluster, por que cada peça existe e como elas se
conectam. O [README principal](../README.md) traz a visão geral e o guia do dia a dia; as
regras ficam em [`governance/`](../governance/README.md).

| Documento | Para quê |
|---|---|
| [Fluxos](fluxos.md) | Como as peças trabalham juntas: bootstrap, GitOps, deploy de app, segredos, tráfego, audit, acesso de pessoas, recuperação |
| [Ferramentas](ferramentas/README.md) | Uma página por ferramenta: o que faz, onde está configurada, como operar e o que falta |
| [Charts de terceiros](charts-de-terceiros.md) | Como subir Airflow, JupyterHub e outros charts: o que o cluster resolve sozinho, NodePort, tokens, segredos e o Airflow traduzido do ArgoCD |
| [Ferramenta nova](nova-ferramenta.md) | Padrão para instalar uma ferramenta de plataforma (operador, monitoramento, S3...): fase, namespace, policies, rede, segredos, RBAC, CRDs, teste e checklist |

## Mapa rápido

```mermaid
flowchart LR
    subgraph Fora["Fora do cluster"]
        Git[(Git)]
        Ops[Operadores<br/>sops + bao]
        TP[Teleport]
        AuditVM[VM de audit]
        Wazuh[Wazuh]
    end

    subgraph Cluster["Cluster RKE2 (Cilium)"]
        Flux[Flux]
        Kyverno[Kyverno<br/>+ Policy Reporter]
        CM[cert-manager]
        Ceph[Rook-Ceph]
        Traefik[Traefik]
        Bao[OpenBao<br/>+ Vector]
        Apps[Apps<br/>app-template]
    end

    Git --> Flux
    Flux --> Kyverno & CM & Ceph & Traefik & Bao & Apps
    Flux -. "decifra SOPS<br/>(age + transit)" .-> Bao
    Ops -- "cifra / decifra" --> Bao
    Traefik --> Apps
    Traefik -- "TLS passthrough" --> Bao
    Ceph -- "PVC ceph-block" --> Bao & Apps
    CM -- "certificados" --> Traefik & Bao
    Kyverno -- "onboarding e regras" --> Apps
    Bao -- "audit (mTLS)" --> AuditVM
    TP -- "kubectl auditado" --> Cluster
    Wazuh -. "agentes nos nós" .-> Cluster
```
