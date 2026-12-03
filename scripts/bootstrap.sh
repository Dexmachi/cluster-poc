#!/usr/bin/env bash
# Bootstrap guiado do cluster, do zero até o OpenBao configurado (make bootstrap).
#
# Etapas (cada uma é pulada se já estiver feita, então dá para rodar de novo):
#   1. Confirma o cluster de destino (evita aplicar no cluster errado).
#   2. Instala o Flux Operator (helm) e o FluxInstance; o operador instala o Flux e as fases.
#   3. Cria o Secret sops-age (chave age do POC).
#   4. Espera as fases de plataforma e o pod do OpenBao.
#   5. Inicializa o OpenBao (operator init): as chaves aparecem SÓ no seu terminal.
#   6. Destrava (unseal) com 3 das 5 chaves, digitadas por você.
#   7. Exporta a CA interna e descobre como alcançar o OpenBao (DNS ou port-forward).
#   8. Configura o OpenBao (governance/openbao/bootstrap.sh) com o root token.
#   9. Cria o seu login pessoal e revoga o root token.
#  10. Dispara o rotator uma vez, para o Flux ter token do OpenBao sem esperar o CronJob (4h).
#
# Nada de segredo é gravado em arquivo: chaves de unseal e root token só passam pelo terminal.
#
# Variáveis (opcionais):
#   KUBECONFIG        cluster de destino (o padrão é o do kubectl)
#   CLUSTER_PATH      clusters/dev
#   AGE_KEY_FILE      sops.agekey (cai para ~/.config/sops/age/keys.txt)
#   OPENBAO_HOST      openbao.lappis.rocks
#   OPENBAO_CA_FILE   openbao-ca.crt (CA pública, não é segredo)
#   PHASE_TIMEOUT     20m
set -euo pipefail

CLUSTER_PATH="${CLUSTER_PATH:-clusters/dev}"
AGE_KEY_FILE="${AGE_KEY_FILE:-sops.agekey}"
OPENBAO_HOST="${OPENBAO_HOST:-openbao.lappis.rocks}"
OPENBAO_CA_FILE="${OPENBAO_CA_FILE:-openbao-ca.crt}"
PHASE_TIMEOUT="${PHASE_TIMEOUT:-20m}"
FLUX_DIR="$CLUSTER_PATH/flux-system"

C='\033[36m'; G='\033[32m'; Y='\033[33m'; R='\033[31m'; N='\033[0m'
step() { echo -e "\n${C}==> $*${N}"; }
ok()   { echo -e "  ${G}✔ $*${N}"; }
warn() { echo -e "  ${Y}! $*${N}"; }
die()  { echo -e "${R}ERRO: $*${N}" >&2; exit 1; }
pause() { echo -e "${Y}$*${N}"; read -r -p "  Pressione Enter para continuar (Ctrl+C para parar)... " _; }

PF_PID=""
cleanup() { [ -n "$PF_PID" ] && kill "$PF_PID" 2>/dev/null || true; }
trap cleanup EXIT

# --- 0. Pré-requisitos ---------------------------------------------------------------
for bin in kubectl helm curl; do command -v "$bin" >/dev/null || die "'$bin' não encontrado no PATH."; done
BAO="${BAO:-bao}"
command -v "$BAO" >/dev/null 2>&1 || BAO=vault
command -v "$BAO" >/dev/null 2>&1 || die "CLI do OpenBao não encontrada. Instale: brew install openbao"
[ -d "$FLUX_DIR" ] || die "diretório $FLUX_DIR não existe (rode na raiz do repositório)."

# --- 1. Cluster de destino -----------------------------------------------------------
step "1/10 Cluster de destino"
CTX="$(kubectl config current-context 2>/dev/null || echo '?')"
SERVER="$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null || echo '?')"
echo "  KUBECONFIG: ${KUBECONFIG:-~/.kube/config}"
echo "  contexto:   $CTX"
echo "  servidor:   $SERVER"
kubectl get nodes -o wide 2>/dev/null | sed 's/^/  /' || die "não foi possível falar com o cluster."
read -r -p "  É este o cluster que vai receber o POC? Digite 'sim' para continuar: " answer
[ "$answer" = "sim" ] || die "abortado pelo usuário."

# --- 2. Flux Operator e Flux -----------------------------------------------------------
# O Flux não é mais instalado por gotk-components.yaml: o Flux Operator lê o FluxInstance
# (flux-instance.yaml) e instala os controllers e o sync deste repositório. O operador entra
# por helm só aqui; depois, o HelmRelease flux-operator (Git) assume o release.
step "2/10 Flux Operator, Flux e fases"
OPERATOR_CHART="oci://ghcr.io/controlplaneio-fluxcd/charts/flux-operator"
OPERATOR_VERSION="$(sed -n 's/^ *tag: *"\{0,1\}\([0-9][^"]*\)"\{0,1\}$/\1/p' "$FLUX_DIR/flux-operator.yaml" | head -1)"
[ -n "$OPERATOR_VERSION" ] || die "não achei a versão do operador em $FLUX_DIR/flux-operator.yaml."

if kubectl -n flux-system get fluxinstance flux >/dev/null 2>&1; then
  ok "Flux Operator e FluxInstance já existem (o Git gerencia os dois)."
else
  if kubectl -n flux-system get kustomization flux-system >/dev/null 2>&1; then
    # Cluster instalado pelo flux bootstrap antigo (gotk-components). A migração no lugar
    # depende de ordem (o operador precisa assumir antes de o Flux antigo ler o commit sem os
    # gotk-*, senão ele mesmo apaga os controllers) e o Kyverno bloqueia criar o operador à
    # mão no flux-system. Para a POC, o caminho suportado é recriar o cluster.
    die "este cluster tem Flux do flux bootstrap antigo, sem FluxInstance. Recrie o cluster e rode make bootstrap de novo (ver docs/ferramentas/flux.md, seção Migração)."
  fi
  helm upgrade -i flux-operator "$OPERATOR_CHART" --version "$OPERATOR_VERSION" \
    --namespace flux-system --create-namespace \
    -f "$FLUX_DIR/flux-operator/values.yaml" --wait --timeout 5m >/dev/null \
    || die "falha ao instalar o Flux Operator $OPERATOR_VERSION."
  ok "Flux Operator $OPERATOR_VERSION instalado."
  kubectl apply --server-side -f "$FLUX_DIR/flux-instance.yaml" >/dev/null
  ok "FluxInstance aplicado; o operador instala o Flux e o sync do Git."
fi
kubectl -n flux-system wait fluxinstance/flux --for=condition=Ready --timeout=10m >/dev/null \
  || die "FluxInstance não ficou pronto. Veja: kubectl -n flux-system describe fluxinstance flux"
ok "Flux pronto; a partir daqui o Git manda (inclusive no FluxInstance e no operador)."

# --- 3. sops-age ---------------------------------------------------------------------
step "3/10 Secret sops-age"
if kubectl -n flux-system get secret sops-age >/dev/null 2>&1; then
  ok "sops-age já existe (não sobrescrevo: pode conter o token do OpenBao)."
else
  KEY="$AGE_KEY_FILE"
  [ -f "$KEY" ] || KEY="$HOME/.config/sops/age/keys.txt"
  [ -f "$KEY" ] || die "chave age não encontrada ($AGE_KEY_FILE nem ~/.config/sops/age/keys.txt)."
  kubectl -n flux-system create secret generic sops-age --from-file=age.agekey="$KEY" >/dev/null
  ok "sops-age criado a partir de $KEY."
fi

# --- 4. Fases ------------------------------------------------------------------------
step "4/10 Esperando as fases (timeout $PHASE_TIMEOUT cada)"
for ks in 00-governance-baseline 01-governance 01-governance-policies 02-storage-operator \
          02-storage-cluster 03-platform 03-platform-config 04-security; do
  if kubectl -n flux-system wait "kustomization/$ks" --for=condition=Ready --timeout="$PHASE_TIMEOUT" >/dev/null 2>&1; then
    ok "$ks"
  else
    kubectl -n flux-system get kustomization "$ks" 2>&1 | sed 's/^/  /'
    die "fase $ks não ficou pronta. Veja: kubectl -n flux-system describe kustomization $ks"
  fi
done
echo "  Esperando o pod do OpenBao (depende do PVC no Ceph)..."
for _ in $(seq 1 120); do
  POD="$(kubectl -n openbao get pods -l app.kubernetes.io/name=openbao -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  PHASE="$(kubectl -n openbao get pod "$POD" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  [ "$PHASE" = "Running" ] && break
  sleep 5
done
[ "${PHASE:-}" = "Running" ] || die "o pod do OpenBao não chegou a Running. Veja: kubectl -n openbao describe pod"
ok "OpenBao rodando ($POD)."

bao_status() { kubectl -n openbao exec "$1" -c openbao -- bao status -format=json 2>/dev/null || true; }
json_bool() { grep -o "\"$2\": *[a-z]*" <<<"$1" | awk '{print $2}'; }

# --- 5. Init -------------------------------------------------------------------------
step "5/10 Inicialização do OpenBao"
STATUS="$(bao_status "$POD")"
if [ "$(json_bool "$STATUS" initialized)" = "true" ]; then
  ok "já inicializado."
else
  pause "Vai aparecer na tela: 5 chaves de unseal e o root token.
  - Entregue cada chave a um custodiante diferente (fora do Git, fora do cluster, fora de chats).
  - Guarde o root token só até o fim deste script: ele é revogado na etapa 9."
  kubectl -n openbao exec -it "$POD" -c openbao -- bao operator init -key-shares=5 -key-threshold=3
  pause "Confirme que as 5 chaves e o root token estão guardados. Eles NÃO serão mostrados de novo."
fi

# --- 6. Unseal -----------------------------------------------------------------------
step "6/10 Unseal (3 de 5 chaves)"
# Ordem importa em HA: a réplica 0 (inicializada) primeiro; as outras entram no raft sozinhas
# (retry_join) depois que ela é destravada, e só então aceitam unseal.
for pod in $(kubectl -n openbao get pods -l app.kubernetes.io/name=openbao -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | sort); do
  for _ in $(seq 1 60); do
    [ "$(json_bool "$(bao_status "$pod")" initialized)" = "true" ] && break
    echo "  esperando $pod entrar no raft..."
    sleep 5
  done
  [ "$(json_bool "$(bao_status "$pod")" initialized)" = "true" ] || die "$pod não entrou no raft (veja: kubectl -n openbao logs $pod -c openbao)."
  for _ in 1 2 3 4 5; do
    [ "$(json_bool "$(bao_status "$pod")" sealed)" = "false" ] && break
    echo "  $pod está selado. Digite uma chave de unseal (não aparece na tela):"
    kubectl -n openbao exec -it "$pod" -c openbao -- bao operator unseal >/dev/null || true
  done
  [ "$(json_bool "$(bao_status "$pod")" sealed)" = "false" ] || die "$pod continua selado."
  ok "$pod destravado."
done

# --- 7. Acesso -----------------------------------------------------------------------
step "7/10 Acesso ao OpenBao"
kubectl -n cert-manager get secret internal-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > "$OPENBAO_CA_FILE"
export VAULT_CACERT="$PWD/$OPENBAO_CA_FILE"
ok "CA interna em $OPENBAO_CA_FILE (pública; use em VAULT_CACERT)."
if [ -n "${VAULT_ADDR:-}" ] && curl -s --max-time 5 --cacert "$VAULT_CACERT" "$VAULT_ADDR/v1/sys/health" -o /dev/null; then
  ok "usando VAULT_ADDR=$VAULT_ADDR"
elif curl -s --max-time 5 --cacert "$VAULT_CACERT" "https://$OPENBAO_HOST/v1/sys/health" -o /dev/null; then
  export VAULT_ADDR="https://$OPENBAO_HOST"
  ok "usando $VAULT_ADDR"
else
  warn "$OPENBAO_HOST não está acessível (sem DNS/borda); abrindo port-forward em localhost:8200."
  kubectl -n openbao port-forward svc/openbao-openbao 8200:8200 >/dev/null 2>&1 &
  PF_PID=$!
  for _ in $(seq 1 20); do
    curl -s --max-time 2 --cacert "$VAULT_CACERT" https://localhost:8200/v1/sys/health -o /dev/null && break
    sleep 1
  done
  export VAULT_ADDR="https://localhost:8200"
  ok "usando $VAULT_ADDR (port-forward, fecha no fim do script)"
fi

# --- 8. Configuração -----------------------------------------------------------------
step "8/10 Configuração do OpenBao (transit, políticas, auth)"
if [ -z "${VAULT_TOKEN:-}" ]; then
  read -r -s -p "  Root token (não aparece na tela): " VAULT_TOKEN; echo
  export VAULT_TOKEN
fi
./governance/openbao/bootstrap.sh

# --- 9. Login pessoal e revogação do root --------------------------------------------
step "9/10 Login pessoal e revogação do root token"
read -r -p "  Seu usuário no OpenBao (vazio para pular): " OPERATOR
if [ -n "$OPERATOR" ]; then
  read -r -p "  Perfil [admin]: " PROFILE
  ./governance/openbao/add-operator.sh "$OPERATOR" "${PROFILE:-admin}"
fi
SELF_POLICIES="$("$BAO" token lookup -format=json 2>/dev/null | grep -o '"root"' || true)"
if [ -n "$SELF_POLICIES" ]; then
  read -r -p "  Revogar o root token agora? Digite 'sim' (recomendado depois de criar seu login): " revoke
  if [ "$revoke" = "sim" ]; then
    "$BAO" token revoke -self >/dev/null && ok "root token revogado."
  else
    warn "root token NÃO revogado. Revogue depois: bao token revoke -self"
  fi
fi

# --- 10. Token do Flux -----------------------------------------------------------------
# O CronJob só roda a cada 4h; sem um token no sops-age o Flux não decifra nada com OpenBao.
step "10/10 Token do OpenBao para o Flux (primeira execução do rotator)"
ROTATOR_JOB="openbao-sops-token-rotator-bootstrap-$(date +%s)"
if kubectl -n flux-system create job --from=cronjob/openbao-sops-token-rotator "$ROTATOR_JOB" >/dev/null; then
  if kubectl -n flux-system wait --for=condition=complete "job/$ROTATOR_JOB" --timeout=3m >/dev/null 2>&1; then
    ok "token do Flux gravado no sops-age (job $ROTATOR_JOB)."
  else
    warn "o job $ROTATOR_JOB não terminou em 3m. Veja: kubectl -n flux-system logs job/$ROTATOR_JOB"
  fi
else
  warn "não consegui criar o job. Rode depois:"
  warn "kubectl -n flux-system create job --from=cronjob/openbao-sops-token-rotator rotator-init"
fi

echo -e "\n${G}Bootstrap concluído.${N}"
echo "  - Login pessoal: bao login -method=userpass username=<usuario>"
echo "  - VAULT_ADDR=$VAULT_ADDR  VAULT_CACERT=$VAULT_CACERT"
echo "  - O CronJob openbao-sops-token-rotator grava o token do Flux no sops-age a cada 4h."
echo "  - Estado das fases: make status"
