# Usada SÓ pelo Flux (via CronJob sops-token-rotator, auth kubernetes, role flux-sops).
# Permite decifrar o data key dos arquivos SOPS. Não cifra, não lê chaves, não lista nada.
path "transit/decrypt/sops-key" {
  capabilities = ["update"]
}
