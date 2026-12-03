#!/usr/bin/env bash
# Configuração do OpenBao para o fluxo SOPS (idempotente: pode rodar de novo a qualquer momento).
#
# Pré-requisitos:
#   - OpenBao inicializado e destravado (README, "Inicializar e destravar o OpenBao");
#   - acesso a https://openbao.lappis.rocks a partir da VPN/rede interna;
#   - VAULT_ADDR, VAULT_CACERT e VAULT_TOKEN exportados. No primeiro setup, VAULT_TOKEN é o
#     root token; depois, sempre o token PESSOAL de alguém com a política openbao-admin.
#
# Uso:
#   export VAULT_ADDR=https://openbao.lappis.rocks
#   export VAULT_CACERT=$PWD/openbao-ca.crt
#   export VAULT_TOKEN=...            # root (só no primeiro setup) ou token pessoal admin
#   ./governance/openbao/bootstrap.sh
set -euo pipefail

: "${VAULT_ADDR:?exporte VAULT_ADDR}"
: "${VAULT_TOKEN:?exporte VAULT_TOKEN (root só no primeiro setup; depois, token pessoal)}"

BAO="${BAO:-bao}"
command -v "$BAO" >/dev/null 2>&1 || BAO=vault
if ! command -v "$BAO" >/dev/null 2>&1; then
  echo "ERRO: CLI do OpenBao não encontrada (nem 'bao' nem 'vault' no PATH)." >&2
  echo "Instale a CLI 'bao': https://openbao.org/docs/install/ (ex.: brew install openbao)." >&2
  exit 1
fi
DIR="$(cd "$(dirname "$0")" && pwd)"

has_path() { # $1 = saída JSON de "list", $2 = caminho com barra final
  printf '%s' "$1" | grep -q "\"$2\""
}

echo "==> Audit devices (declarados no config do servidor; ver clusters/dev/base/security/openbao)"
# Não habilitamos via API: desde a v2.3.2 isso exige unsafe_allow_api_audit_creation = true.
# Sem esconder o erro: se o "audit list" falhar (endereço, CA, token), mostre o motivo
# em vez de acusar os devices.
if ! AUDITS="$($BAO audit list -format=json 2>&1)"; then
  echo "ERRO: '$BAO audit list' falhou (confira VAULT_ADDR, VAULT_CACERT e VAULT_TOKEN):" >&2
  echo "$AUDITS" >&2
  exit 1
fi
for dev in stdout/ audit-vm/; do
  if ! has_path "$AUDITS" "$dev"; then
    echo "ERRO: audit device $dev não está ativo. Confira o bloco audit em release.yaml e os logs do pod." >&2
    exit 1
  fi
done

echo "==> Transit engine e chave sops-key"
MOUNTS="$($BAO secrets list -format=json)"
if ! has_path "$MOUNTS" "transit/"; then
  $BAO secrets enable transit
fi
if ! $BAO read transit/keys/sops-key >/dev/null 2>&1; then
  $BAO write -f transit/keys/sops-key type=aes256-gcm96
fi
# A chave não pode ser apagada (perder a chave = perder todos os segredos do Git).
$BAO write transit/keys/sops-key/config deletion_allowed=false >/dev/null

echo "==> Políticas (governance/openbao/policies/*.hcl)"
for f in "$DIR"/policies/*.hcl; do
  name="$(basename "$f" .hcl)"
  $BAO policy write "$name" "$f" >/dev/null
  echo "    - $name"
done

echo "==> Auth kubernetes (Flux) e role flux-sops"
AUTHS="$($BAO auth list -format=json)"
if ! has_path "$AUTHS" "kubernetes/"; then
  $BAO auth enable kubernetes
fi
# Rodando dentro do cluster, o OpenBao usa a própria SA (com system:auth-delegator, criada
# pelo chart) para validar os JWTs. Só é preciso informar o endereço da API.
$BAO write auth/kubernetes/config kubernetes_host="https://kubernetes.default.svc:443" >/dev/null
$BAO write auth/kubernetes/role/flux-sops \
  bound_service_account_names=sops-token-rotator \
  bound_service_account_namespaces=flux-system \
  token_policies=flux-sops-decrypt \
  token_ttl=12h \
  token_max_ttl=12h \
  token_no_default_policy=true >/dev/null
# Role antiga (antes do endurecimento), ligada à SA do kustomize-controller: remover.
$BAO delete auth/kubernetes/role/sops-kustomize >/dev/null 2>&1 || true

echo "==> Auth de pessoas (userpass) com tokens de 8h"
if ! has_path "$AUTHS" "userpass/"; then
  $BAO auth enable userpass
fi
$BAO auth tune -default-lease-ttl=8h -max-lease-ttl=12h userpass/ >/dev/null
# Com um IdP (Keycloak, Google Workspace, GitLab), prefira OIDC no lugar do userpass:
#   $BAO auth enable oidc
#   $BAO write auth/oidc/config oidc_discovery_url=... oidc_client_id=... oidc_client_secret=- default_role=pessoa
#   e mapeie grupos do IdP para as políticas via identity groups.

echo
echo "Pronto. Próximos passos:"
echo "  - criar operadores: ./governance/openbao/add-operator.sh <usuario> <dev|platform|admin>"
echo "  - se este foi o primeiro setup: revogar o root token (bao token revoke -self)"
