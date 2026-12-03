# Velero

> ⏸️ **Desligado.** O Velero gravava num bucket do object store do Ceph, que foi removido. Os
> manifestos continuam em `clusters/dev/base/security/velero/`, fora da fase 04
> (`clusters/dev/base/security/kustomization.yaml`), e voltam quando o RustFS existir.

## O que é

Ferramenta de backup e restore do Kubernetes. Salva os manifestos de cada namespace num bucket
S3 e, com o plugin CSI, tira snapshots dos volumes.

## Por que está aqui

Para recuperar namespaces apagados ou corrompidos e reconstruir o cluster depois de um
desastre. O Git recupera a configuração; o Velero recupera os **dados**.

## Onde está

| O quê | Arquivo |
|---|---|
| Instalação (chart 12.2.5, plugin AWS v1.14.5) | `clusters/dev/base/security/velero/release.yaml` |
| Bucket (OBC do Ceph, obsoleto) | `clusters/dev/base/security/velero/bucket.yaml` |
| Credenciais (SOPS) | `clusters/dev/base/security/velero/secret.yaml` |

## Desenho previsto

- Backup diário às 03:00, retenção de 30 dias, todos os namespaces menos `kube-system`,
  `flux-system`, `kyverno` e `rook-ceph`.
- Snapshots CSI dos volumes RBD (`features: EnableCSI`).
- Container sem root, sem capabilities e com root filesystem só leitura.
- Um segundo `BackupStorageLocation` fora do cluster (comentado em `release.yaml`). Um backup
  que fica no mesmo Ceph que ele protege se perde junto com o Ceph.

## Religar

1. Subir o RustFS (fora do Ceph do cluster).
2. Em `release.yaml`, apontar `s3Url` e `bucket` para o RustFS.
3. Trocar `bucket.yaml` (o OBC não existe mais) e recriar `secret.yaml` com as credenciais do
   RustFS, cifrado com SOPS.
4. Descomentar `- velero` em `clusters/dev/base/security/kustomization.yaml`.

Para levar também os dados dos volumes para fora do Ceph (e não só os snapshots, que ficam no
próprio Ceph), habilite `deployNodeAgent` e `defaultSnapshotMoveData`. O node-agent usa
`hostPath`, então o namespace `velero` passa a precisar de PSA `privileged`.

## Operação (quando religado)

```bash
make backup NS=example-app
make backup-list
velero backup describe <nome>
```
