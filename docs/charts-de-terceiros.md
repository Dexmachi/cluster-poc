# Charts de terceiros (Airflow, JupyterHub, Bitnami...)

Como subir um Helm chart que não é o [app-template](ferramentas/app-template.md) e que precisa
ser aceito pelas regras do cluster. O exemplo do fim é o Airflow do repositório
`continuous-deployment`, traduzido do ArgoCD + kustomize para o Flux.

## O que o cluster resolve sozinho

Nos namespaces de aplicação, as policies do Kyverno **preenchem** o que o chart não declarou.
Nada precisa ser repetido em values ou postRenderers:

| Exigência | Quem resolve | Observação |
|---|---|---|
| PSA `restricted`: `runAsNonRoot`, seccomp `RuntimeDefault`, `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]` | `pod-security-defaults` | Só preenche o que falta; o que o chart declarar é respeitado e continua validado |
| Sem token de ServiceAccount montado | `pod-security-defaults` | Grava `automountServiceAccountToken: false` e remove o volume do token. Exceção: annotation no pod (abaixo) |
| NodePort alcançável e filtrado por IP de origem | `nodeport-preserve-source-ip` | Grava `externalTrafficPolicy: Local`; a liberação por CIDR é da app (abaixo) |
| Volumes compartilhados (RWX) | StorageClass `ceph-filesystem` | CephFS; o `ceph-block` padrão é RWO |

O que continua **barrado**, de propósito:

- **Imagem que precisa de root.** O pod sobe com `runAsNonRoot: true` e o kubelet recusa o
  container (`container has runAsNonRoot and image will run as root`). Use a variante sem root
  da imagem ou defina um `runAsUser` diferente de 0 nos values.
- **Recursos de cluster** (CRD, ClusterRole, ClusterRoleBinding, webhooks, PriorityClass): o
  `apps-deployer` só tem `admin` no namespace da app. Charts assim são de plataforma (operadores
  como spark-operator ou CloudNativePG) e entram numa fase de infra, com revisão. Muitos charts
  desligam isso nos values (`rbac.create: false`, `crds.install: false`, ou o modo
  multi-namespace desligado).
- `hostPath`, `hostNetwork`, privileged, `nodeName`, tolerations de control-plane e tag
  `latest`.

## Pods que precisam da API do Kubernetes

Por padrão, nenhum pod de app recebe token. Um componente que fala com a API (ex.: o scheduler
do Airflow com KubernetesExecutor, que cria os pods das tasks) recebe a annotation **no pod**,
com a justificativa, que é revisada no merge request:

```yaml
scheduler:
  podAnnotations:
    security.lappis.rocks/sa-token: "KubernetesExecutor: cria os pods das tasks"
```

A annotation devolve o token; o que ele pode fazer continua sendo o Role que o chart cria no
namespace. Vale lembrar do incidente: o ponto de entrada foi um worker do Airflow com token e
`pods:create`. Hoje, mesmo com o token, o PSA `restricted` recusa pod privilegiado, `hostPath`
e root, então o token não vira mais "root no nó". Ainda assim, dê o token só a quem precisa.

## NodePort

Acesso pela rede interna, sem Traefik e sem URL pública. Dois passos:

1. o Service do chart como `NodePort` (a policy grava `externalTrafficPolicy: Local`);
2. uma NetworkPolicy no diretório da app liberando as redes de origem na porta **do container**
   (a NetworkPolicy é avaliada depois do DNAT do Service):

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: webserver-nodeport
  namespace: airflow
spec:
  podSelector:
    matchLabels:
      component: webserver
  policyTypes: [Ingress]
  ingress:
    - from:
        - ipBlock: { cidr: 10.0.0.0/24 }   # ex.: rede da VPN
      ports:
        - port: 8080
          protocol: TCP
```

Com `Local`, **só respondem os nós que têm um pod do Service**. Aponte os clientes para esses
nós (ou rode réplicas em todos). Se o acesso precisar entrar por qualquer nó, a alternativa é a
annotation `security.lappis.rocks/nodeport-cluster` no Service, liberar a origem `world` com
uma CiliumNetworkPolicy e restringir quem chega na porta pelo firewall dos nós. Nesse modo o
cluster não vê o IP real, então o filtro por CIDR dentro do cluster deixa de funcionar.

Testado no klab-dev (kube-proxy + Cilium em túnel): com `Cluster`, a origem chega trocada pelo IP
do nó e a NetworkPolicy recusa até a rede liberada; com `Local`, a rede liberada passa e as
outras são recusadas.

## Segredos

Nada de `kubectl create secret` à mão. Cada Secret vira um arquivo cifrado no diretório da app,
criado pelo script (pede os valores sem eco, nada em texto claro no disco):

```bash
bao login -method=userpass username=<usuario>; export VAULT_TOKEN="$(bao print token)"
make secret APP=airflow NAME=airflow-fernet-key KEYS="fernet-key"
make secret APP=airflow NAME=airflow-smtp KEYS="host starttls ssl user password port mail_from"
```

Acrescente cada `secret-<nome>.yaml` ao `kustomization.yaml` da app. A fase `05-apps` decifra.

## Estrutura de uma app com chart de terceiro

Equivalência com o `continuous-deployment` (kustomize `helmCharts` + plugin do ArgoCD):

| Hoje (kustomize + ArgoCD) | Aqui (Flux) |
|---|---|
| `helmCharts[].repo` / `version` | `HelmRepository` + `HelmRelease.spec.chart` |
| `valuesFile` | ConfigMap gerado do arquivo + `valuesFrom` |
| `valuesInline` (por ambiente) | `spec.values` |
| `patches:` com `target.labelSelector` | `spec.postRenderers[].kustomize.patches` (mesma sintaxe) |
| `resources:` (PVC, Issuer, Quota) | arquivos no diretório da app |
| `production/` vs `homolog/` | um diretório por cluster (`clusters/<cluster>/apps/...`) |
| Secret via `kubectl apply` | `secret-*.yaml` cifrado (acima) |
| annotations `argocd.argoproj.io/hook` | não se aplicam; use os hooks do Helm |

```
clusters/<cluster>/apps/airflow/
├── kustomization.yaml
├── namespace.yaml
├── source.yaml               # HelmRepository (no flux-system)
├── release.yaml              # HelmRelease (no flux-system)
├── values.yaml               # o base/values.yaml de hoje
├── pvcs.yaml                 # os PVCs RWX, agora em ceph-filesystem
├── networkpolicy.yaml        # NodePort + saídas (Postgres, MinIO, SMTP, GitLab)
├── patches/                  # os patches dos Jobs de hoje
└── secret-*.yaml             # gerados pelo make secret
```

Registre `- airflow` em `clusters/<cluster>/apps/kustomization.yaml`.

## Exemplo: Airflow

Ponto de partida, a partir de `airflow/production` do `continuous-deployment`. Ainda não foi
aplicado em nenhum cluster: renderize e teste no klab-dev antes (abaixo).

**kustomization.yaml**

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - namespace.yaml
  - source.yaml
  - release.yaml
  - pvcs.yaml
  - networkpolicy.yaml
  - secret-airflow-fernet-key.yaml
  - secret-airflow-webserver-secret-key.yaml
  - secret-airflow-metadata.yaml
  - secret-airflow-broker-url.yaml
  - secret-airflow-redis-password.yaml
  - secret-airflow-smtp.yaml
  - secret-airflow-git-credentials.yaml
  - secret-airflow-webserver-admin-credentials.yaml
  - secret-minio-airflow-svcacct.yaml
configMapGenerator:
  - name: airflow-values
    namespace: flux-system
    files:
      - values.yaml
generatorOptions:
  disableNameSuffixHash: true
```

**source.yaml**

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: airflow-lappis
  namespace: flux-system
spec:
  interval: 1h
  url: https://gitlab.com/api/v4/projects/55454661/packages/helm/stable
```

**release.yaml**

```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: airflow
  namespace: flux-system
spec:
  releaseName: airflow
  targetNamespace: airflow
  storageNamespace: airflow
  interval: 15m
  timeout: 15m
  install:
    remediation: { retries: 3 }
  upgrade:
    remediation: { retries: 3 }
  chart:
    spec:
      chart: airflow
      version: 1.12.0
      sourceRef: { kind: HelmRepository, name: airflow-lappis, namespace: flux-system }
  valuesFrom:
    - kind: ConfigMap
      name: airflow-values
      valuesKey: values.yaml
  values:
    # O que era valuesInline em production/
    workers:
      replicas: 2
      resources:
        limits: { cpu: 2, memory: 5Gi }
        requests: { cpu: 500m, memory: 5Gi }
    scheduler:
      replicas: 2
      # KubernetesExecutor (lado "kubernetes" do CeleryKubernetesExecutor): cria os pods das tasks.
      podAnnotations:
        security.lappis.rocks/sa-token: "KubernetesExecutor: cria os pods das tasks"
    triggerer:
      replicas: 2
    webserver:
      service:
        type: NodePort
        ports:
          - name: airflow-ui
            port: 8080
            targetPort: airflow-ui
            nodePort: 30007
    # Os Jobs voltam a ser hooks do Helm (no ArgoCD eram Jobs comuns). Sem isso, o upgrade
    # falha com "field is immutable" quando o template do Job muda.
    createUserJob:
      useHelmHooks: true
      jobAnnotations: {}
    migrateDatabaseJob:
      useHelmHooks: true
      jobAnnotations: {}
  postRenderers:
    - kustomize:
        # Os mesmos patches de hoje (base/*-job-patch.yaml), em linha: o postRenderer do Flux
        # não lê arquivo (não existe "path:"), só "patch: |".
        patches:
          - target: { kind: Job, labelSelector: component=run-airflow-migrations }
            patch: |
              apiVersion: batch/v1
              kind: Job
              metadata:
                name: airflow-run-airflow-migrations
              spec:
                template:
                  spec:
                    containers:
                      - name: run-airflow-migrations
                        env:
                          - name: PYTHONPATH
                            value: "..."   # o mesmo valor de hoje
          - target: { kind: Job, labelSelector: component=create-user-job }
            patch: |
              # conteúdo de base/create-user-job-patch.yaml
```

**values.yaml**: o `airflow/base/values.yaml` de hoje, com estas mudanças:

| Campo | Hoje | Aqui | Por quê |
|---|---|---|---|
| `executor` | `CeleryKubernetesExecutor` | igual | workers Celery continuam; tasks na fila `kubernetes` viram pods |
| `createUserJob` / `migrateDatabaseJob` `jobAnnotations` | hooks do ArgoCD | removidas | não se aplicam ao Flux |
| `webserver.service` | NodePort 30007 | igual | ver [NodePort](#nodeport) |
| `defaultAirflowTag` | `stable` + `pullPolicy: Always` | igual | permitido; a policy barra só `latest` |
| `redis` | chart embutido | confira o `runAsUser` no render | se o chart rodar o Redis como UID 0, defina um UID sem root nos values (a imagem oficial do Redis tem o usuário 999) |

**pvcs.yaml**: os quatro PVCs de hoje (`airflow-tmp`, `airflow-bkps`,
`airflow-great-expectations`, `airflow-dags-data`) são `ReadWriteMany`. Acrescente
`storageClassName: ceph-filesystem` em cada um; sem isso, eles caem no `ceph-block` (RWO) e
ficam `Pending`.

**networkpolicy.yaml**: o `default-isolation` só libera o próprio namespace, o Traefik e o DNS.
O Airflow precisa de:

- **entrada:** a NetworkPolicy do NodePort (acima);
- **saída:**
  - para o Postgres (`ipBlock` com o IP do banco na porta 5432);
  - para o MinIO dos logs (outro namespace ou IP);
  - para o SMTP (`smtp.gmail.com:587`);
  - para o GitLab do git-sync (`gitlab.com:443`).
  
  Para nomes de domínio, use uma CiliumNetworkPolicy com `toFQDNs`, como faz o app-template.

### O que o Airflow não precisa mais

Comparado com o `continuous-deployment`:

- sem `securityContext` à mão: o cluster preenche;
- sem `automountServiceAccountToken` à mão: só o scheduler tem token, pela annotation;
- sem `kubectl create secret` nem `kubectl create namespace`.

### Workers e tokens

Os workers Celery não precisam da API do Kubernetes para rodar as tasks. **Só precisam** se as
DAGs usarem `KubernetesPodOperator` a partir de um worker Celery. Nesse caso, dê a mesma
annotation em `workers.podAnnotations`, com a justificativa.

## Testar antes do push

```bash
# render local, com os mesmos values
helm repo add airflow-lappis https://gitlab.com/api/v4/projects/55454661/packages/helm/stable
helm template airflow airflow-lappis/airflow --version 1.12.0 -f values.yaml > /tmp/airflow.yaml
grep '^kind:' /tmp/airflow.yaml | sort | uniq -c     # nada de ClusterRole, CRD, webhook

# no klab-dev: passa pelos webhooks do Kyverno e pelo PSA sem criar nada
kubectl create namespace airflow
kubectl apply --dry-run=server -n airflow -f /tmp/airflow.yaml
```

Depois do push, os erros aparecem em:

- `kubectl -n flux-system describe helmrelease airflow`;
- nos eventos dos ReplicaSets e Jobs (`kubectl -n airflow get events`): um pod recusado pelo
  Kyverno aparece ali, com o nome da policy.
