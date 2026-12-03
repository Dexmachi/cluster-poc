#!/usr/bin/env bash
# Cria/atualiza o login pessoal de um operador no OpenBao (auth userpass).
#
# Perfis (ver governance/README.md):
#   dev       -> sops-encrypt                              (cifra; não lê segredos)
#   platform  -> sops-encrypt + sops-decrypt               (lê segredos, com uma chave age)
#   admin     -> sops-encrypt + sops-decrypt + openbao-admin
#
# A senha é lida do terminal e enviada pelo stdin: não fica no histórico do shell
# nem na lista de processos.
#
# Uso: ./governance/openbao/add-operator.sh <usuario> <dev|platform|admin>
set -euo pipefail

: "${VAULT_ADDR:?exporte VAULT_ADDR}"
: "${VAULT_TOKEN:?exporte VAULT_TOKEN (token pessoal com openbao-admin)}"

user="${1:?uso: $0 <usuario> <dev|platform|admin>}"
profile="${2:?uso: $0 <usuario> <dev|platform|admin>}"

case "$profile" in
  dev)      policies="sops-encrypt" ;;
  platform) policies="sops-encrypt,sops-decrypt" ;;
  admin)    policies="sops-encrypt,sops-decrypt,openbao-admin" ;;
  *) echo "perfil inválido: $profile (use dev, platform ou admin)" >&2; exit 1 ;;
esac

if ! [[ "$user" =~ ^[a-z0-9][a-z0-9._-]{1,62}$ ]]; then
  echo "usuário inválido: use letras minúsculas, números, '.', '_' ou '-'" >&2
  exit 1
fi

BAO="${BAO:-bao}"
command -v "$BAO" >/dev/null 2>&1 || BAO=vault
if ! command -v "$BAO" >/dev/null 2>&1; then
  echo "ERRO: CLI do OpenBao não encontrada (nem 'bao' nem 'vault' no PATH)." >&2
  echo "Instale a CLI 'bao': https://openbao.org/docs/install/ (ex.: brew install openbao)." >&2
  exit 1
fi

read -r -s -p "Senha inicial para $user (mín. 16 caracteres): " password
echo
if [ "${#password}" -lt 16 ]; then
  echo "senha curta demais" >&2
  exit 1
fi

printf '%s' "$password" | $BAO write "auth/userpass/users/$user" \
  password=- \
  token_policies="$policies" \
  token_ttl=8h \
  token_max_ttl=12h >/dev/null
unset password

echo "Operador $user ($profile) configurado com as políticas: $policies"
echo "Login: bao login -method=userpass username=$user"
