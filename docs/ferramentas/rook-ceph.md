# Rook-Ceph

## O que é

- **Ceph:** sistema de storage distribuído. Junta os discos dos nós num pool e replica os dados
  entre eles.
- **Rook:** operador que instala e mantém o Ceph dentro do Kubernetes.
- **ceph-csi:** driver que cria e monta os volumes quando um PVC pede `ceph-block` (RBD) ou
  `ceph-filesystem` (CephFS).

## Por que está aqui

PVCs que sobrevivem à perda de um nó, sem depender de storage externo. O OpenBao (raft) e os
bancos das apps gravam aqui.

## Onde está

| O quê | Arquivo |
|---|---|
| Operador (Rook v1.21.3) | `clusters/dev/base/storage/rook-ceph-operator/operator.yaml` |
| CephCluster (Ceph v19.2.0) | `clusters/dev/base/storage/rook-ceph-cluster/cluster.yaml` |
| Pool e StorageClass `ceph-block` | `clusters/dev/base/storage/rook-ceph-cluster/pools.yaml` |
| CephFS e StorageClass `ceph-filesystem` | `clusters/dev/base/storage/rook-ceph-cluster/filesystem.yaml` |
| Drivers CSI RBD e CephFS (ceph-csi-operator) | `clusters/dev/base/storage/rook-ceph-cluster/csi-drivers.yaml` |
| RBAC dos plugins CSI | `clusters/dev/base/storage/rook-ceph-cluster/csi-rbac.yaml` (RBD) e `csi-rbac-cephfs.yaml` (CephFS) |

Fases `02-storage-operator` e `02-storage-cluster`.

## Como funciona aqui

- **3 mons e 2 mgrs**, no máximo um por nó (`allowMultiplePerNode: false`).
- **Pool `builtin-blockpool`:** 3 réplicas, uma por host (`failureDomain: host`),
  `requireSafeReplicaSize: true`.
- **Só discos dedicados:** `deviceFilter: ^(sd[b-z]|vd[b-z]|nvme[1-9]n1)$`. O primeiro disco
  de cada barramento (normalmente o do sistema) fica de fora. **Confira no hardware real antes
  do bootstrap:** um disco que case com o filtro é apagado.
- **Dashboard** do Ceph com TLS.
- **StorageClass `ceph-block`:** padrão do cluster, RWO, ext4, `reclaimPolicy: Delete`,
  expansão de volume ligada.
- **StorageClass `ceph-filesystem`:** CephFS, **RWX** (vários pods, em nós diferentes, montando o
  mesmo volume). Para apps como Airflow (dags, tmp, backups) e JupyterHub (storage
  compartilhado). Filesystem `ceph-fs` com 1 MDS ativo + 1 standby-replay, anti-afinidade
  preferencial entre eles. Usa os mesmos OSDs do `ceph-block`.
- **Sem object store (RGW/S3):** foi removido; S3 vem do RustFS (ver [Velero](velero.md)).

### CSI no Rook 1.21

No Rook 1.21 os drivers CSI são gerenciados pelo **ceph-csi-operator**. Por isso:

- o operador sozinho não cria driver nenhum: os `Driver` `rook-ceph.rbd.csi.ceph.com` e
  `rook-ceph.cephfs.csi.ceph.com` e o `OperatorConfig` ficam em `csi-drivers.yaml`;
- as SAs e o RBAC dos plugins ficam em `csi-rbac.yaml` (RBD) e `csi-rbac-cephfs.yaml` (CephFS),
  iguais ao `csi-operator.yaml` oficial;
- o prefixo das SAs precisa ser `ceph-csi-` (`csiServiceAccountPrefix` em `operator.yaml`).

### cephcsi fixado em v3.17.0

A partir da v3.18, a imagem do cephcsi é baseada em Rocky Linux 10, que exige CPU
**x86-64-v3 (AVX2)**. O lappis2 não tem AVX2, e as VMs usam o tipo de CPU `x86-64-v2-AES`.
Na v3.18 o plugin morre com `Fatal glibc error: CPU does not support x86-64-v3`.

A v3.17.0 (EL9) roda em x86-64-v2. Só suba a versão quando todas as lâminas suportarem v3.

## Operação

```bash
make ceph-status
kubectl -n rook-ceph get cephcluster,cephblockpool,cephfilesystem
kubectl get pvc -A
```

## Laboratório com poucos nós

Com menos de 3 nós de storage, o cluster não fica saudável com os valores de produção. Para
um lab de 1 nó: `mon.count: 1` e `allowMultiplePerNode: true` em `cluster.yaml`, e
`size: 1` com `requireSafeReplicaSize: false` em `pools.yaml` e nos dois pools de
`filesystem.yaml` (o Rook recusa `size: 1` com `true`). Não envie esses valores para o Git de produção.

## Avisos conhecidos

- `RADOS permission denied` nos `rook-ceph-crashcollector-*`: inofensivo. O ping do
  crashcollector usa `client.admin`, que ele não tem.

## Pendências

- Backup dos volumes fora do Ceph: depende do [Velero](velero.md) com o RustFS.
