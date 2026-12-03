# Pessoas que criam ou alteram segredos no Git (devs).
# Cifrar não dá acesso a ler: quem só tem esta política consegue adicionar um segredo,
# mas não consegue abrir os que já existem.
path "transit/encrypt/sops-key" {
  capabilities = ["update"]
}

# Ver o próprio token (TTL, políticas).
path "auth/token/lookup-self" {
  capabilities = ["read"]
}
