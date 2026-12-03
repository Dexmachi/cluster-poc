# Pessoas que precisam LER segredos (equipe de plataforma).
# Com shamir_threshold 2 no .sops.yaml, decifrar exige DOIS fatores: este token pessoal
# (fator hc_vault) E uma chave age. Ter só uma das duas coisas não basta.
path "transit/decrypt/sops-key" {
  capabilities = ["update"]
}

# Re-cifrar com a versão mais nova da chave depois de uma rotação.
path "transit/rewrap/sops-key" {
  capabilities = ["update"]
}
