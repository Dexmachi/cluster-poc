# RKE2 e Cilium

Estas peças ficam **fora deste repositório**: são instaladas nos nós pela role `rke2` do Ch-aOS
(`chaos-proxmox/src/roles/rke2.py`), antes de o Flux existir. Ficam documentadas aqui porque o
cluster depende delas.

## RKE2

### O que é

Distribuição Kubernetes da Rancher/SUSE, focada em conformidade (CIS, FIPS). Traz containerd,
CoreDNS, metrics-server e um controlador de `HelmChart`/`HelmChartConfig` para os componentes
do sistema.

### Como está configurado

| Item | Para quê |
|---|---|
| `profile: cis` | Aplica o hardening do CIS: PSA no cluster, kubelet endurecido, parâmetros de kernel exigidos (`/etc/sysctl.d/60-rke2-cis.conf`) |
| Audit log da API | Política em `/etc/rancher/rke2/audit-policy.yaml`, log em `/var/lib/rancher/rke2/server/logs/audit.log`. Base para o Wazuh |
| kube-vip | VIP do control-plane em modo ARP (DaemonSet no diretório de manifests do RKE2) |
| Topologia | etcd, control-plane e workers em nós separados |

No incidente, a escalada aconteceu justamente nesta camada (root no nó e cópia do certificado
de admin).

### Dependências do hardware

- As VMs usam o tipo de CPU `x86-64-v2-AES`, porque o lappis2 não tem AVX2 (x86-64-v3). Isso
  fixa o cephcsi em v3.17.0 (ver [Rook-Ceph](rook-ceph.md#cephcsi-fixado-em-v3170)).
- Discos de storage separados do disco do sistema, para o `deviceFilter` do Ceph.

## Cilium

### O que é

CNI baseado em eBPF. Faz a rede dos pods, aplica as NetworkPolicies padrão do Kubernetes e as
`CiliumNetworkPolicy` (L7, por nome de domínio). O Hubble dá visibilidade dos fluxos.

### Como está configurado

- Instalado pelo RKE2 (`cni: cilium`), via `HelmChartConfig` do `rke2-cilium`. O CNI precisa
  estar definido antes do primeiro start: o RKE2 não troca o CNI de um cluster rodando.
- Hubble ligado.
- O namespace `cilium-secrets` é de sistema (está na lista do [Kyverno](kyverno.md)).
- Saída de pods para fora do cluster sai com SNAT para o IP do nó (por isso a VM de audit libera
  a porta pelos IPs dos nós).

### Uso no cluster

- NetworkPolicies L3/L4 do onboarding e do `app-template`.
- `networkPolicy.egress.toFQDNs` no [app-template](app-template.md) gera uma
  `CiliumNetworkPolicy` com egress por nome de domínio.

### Pendências

- Hubble só por CLI/port-forward; sem UI publicada.
- Sem políticas L7 ainda.
