# app-template

## O que é

Helm chart do próprio repositório (`charts/app-template`, v1.1.0) para publicar uma aplicação
com um único `HelmRelease`. Gera Deployment, Service, IngressRoute, Middlewares, Certificate,
PVC, ServiceAccount e NetworkPolicies.

## Por que está aqui

No incidente, a porta de entrada foi uma app publicada sem autenticação e com padrões
inseguros. O chart faz o caminho mais fácil ser o caminho seguro: quem só preenche a imagem e
o host já sai com tudo endurecido.

## Onde está

| O quê | Arquivo |
|---|---|
| Chart | `charts/app-template/` |
| Valores padrão (comentados) | `charts/app-template/values.yaml` |
| Exemplo | `clusters/dev/apps/example-app/` |
| Gerador | `make template APP=meu-app` |

## Padrões

| Padrão | Valor |
|---|---|
| Usuário | não-root (UID/GID 101 explícito: com `USER` por nome na imagem, o kubelet recusa o pod), sem escalonamento, sem capabilities, seccomp `RuntimeDefault` |
| Root filesystem | só leitura; `tmpDirs` monta `emptyDir` em `/tmp`, `/var/cache/nginx` e `/run` |
| Token de SA | não montado (`automountServiceAccountToken: false`) |
| Service | `ClusterIP`; ou `NodePort` (rede interna, sem Traefik), que exige `networkPolicy.allowFromCIDRs` |
| Ingress | desligado; quando ligado, só `websecure`, TLS do Let's Encrypt e cabeçalhos de segurança |
| Autenticação | obrigatório escolher `ingress.auth.*` ou `ingress.public`, senão o chart não renderiza |
| Rede | herda o `default-isolation` do onboarding; liberações só pelo `networkPolicy` |
| Storage | PVC desligado; quando ligado, `ceph-block` RWO 5Gi (para RWX, `storageClassName: ceph-filesystem`) |

### Autenticação da rota

| Opção | Como |
|---|---|
| `ingress.auth.forwardAuth.address` | chama um serviço de auth (oauth2-proxy, Teleport) a cada request |
| `ingress.auth.basicAuthSecret` | Secret no namespace da app com a chave `users` (htpasswd) |
| `ingress.auth.ipAllowList` | só aceita as redes listadas (o Traefik vê o IP real) |
| `ingress.auth.middlewares` | middlewares de auth que já existem no namespace |
| `ingress.public` | justificativa para ficar aberta, registrada em annotation e no Git |

### Rede

| Campo | Efeito |
|---|---|
| `networkPolicy.allowFromNamespaces` | namespaces que podem chamar a app (a origem também precisa liberar egress) |
| `networkPolicy.allowFromCIDRs` | redes de fora do cluster que podem chamar a app (NodePort) |
| `networkPolicy.egress.toNamespaces` | namespaces que a app pode chamar |
| `networkPolicy.egress.toCIDRs` | IPs/redes fora do cluster, com portas opcionais |
| `networkPolicy.egress.internet` | internet pública (exclui RFC 1918) |
| `networkPolicy.egress.toFQDNs` | saída por nome de domínio (CiliumNetworkPolicy); prefira a `internet: true` |

### NodePort (rede interna, sem Traefik)

Para apps que não devem ter URL pública nem passar pelo Traefik:

```yaml
service:
  type: NodePort
  nodePort: 30007          # opcional; vazio = o Kubernetes escolhe
networkPolicy:
  allowFromCIDRs:          # obrigatório: quem pode chamar
    - 10.0.0.0/24
```

O Service sai com `externalTrafficPolicy: Local`. Com o padrão `Cluster`, o kube-proxy troca o
IP de origem pelo do nó e a NetworkPolicy recusa tudo (testado no klab-dev). Com `Local`, a
origem chega intacta, mas **só os nós que têm um pod da app respondem**: aponte os clientes
para eles, ou rode réplicas em todos os nós. Charts de terceiros recebem o `Local` da policy
`nodeport-preserve-source-ip` (ver [charts de terceiros](../charts-de-terceiros.md#nodeport)).

## Como usar

```bash
make template APP=meu-app
# edite clusters/dev/apps/meu-app/release.yaml (imagem, host, auth)
# registre meu-app em clusters/dev/apps/kustomization.yaml
git add clusters/dev/apps/meu-app && git commit && git push
```

O `make template` gera três arquivos em `clusters/dev/apps/meu-app/`:

- `namespace.yaml`: o namespace é declarado antes do Helm porque o RoleBinding do
  `apps-deployer` só é gerado pelo Kyverno quando o namespace existe, e o Helm precisa dele
  para instalar;
- `release.yaml`: `HelmRelease` com `storageNamespace` igual ao `targetNamespace`, remediação
  de install/upgrade e `reconcileStrategy: Revision`;
- `kustomization.yaml`: junta os dois. Registre o diretório (`- meu-app`) em
  `clusters/dev/apps/kustomization.yaml`.

### Mudou o chart? Suba a versão

O `HelmChart` vindo do `GitRepository` usa `reconcileStrategy: Revision`, então qualquer commit
novo faz o Flux reempacotar o chart. Mesmo assim, ao mudar `charts/app-template`, suba
`version` no `Chart.yaml`: é o que identifica a mudança no histórico do Helm.

## Cuidados

- Imagens que precisam rodar como root não sobem (PSA `restricted`). Use uma variante sem root
  (ex.: `nginx-unprivileged`, ou `nginxdemos/nginx-hello:*-plain-text` como no exemplo).
- Tag obrigatória e nunca `latest` (política `disallow-mutable-image-tags`).
