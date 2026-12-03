# Administração do OpenBao (substitui o uso do root token, que deve ser revogado após o setup).
# Concedida só a quem mantém a plataforma, e auditada pelo audit device.

# Políticas
path "sys/policies/acl/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}
path "sys/policies/acl" {
  capabilities = ["list"]
}

# Métodos de autenticação e seus usuários/roles
path "sys/auth" {
  capabilities = ["read"]
}
path "sys/auth/*" {
  capabilities = ["create", "read", "update", "sudo"]
}
path "auth/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

# Audit devices (nunca "delete": desligar a auditoria exige root/quórum)
path "sys/audit" {
  capabilities = ["read", "sudo"]
}
path "sys/audit/*" {
  capabilities = ["create", "update", "sudo"]
}

# Engines
path "sys/mounts" {
  capabilities = ["read"]
}
path "sys/mounts/*" {
  capabilities = ["create", "read", "update"]
}

# Chave do transit: configurar e rotacionar. Sem "delete" e sem exportar.
path "transit/keys/sops-key" {
  capabilities = ["create", "read", "update"]
}
path "transit/keys/sops-key/config" {
  capabilities = ["update"]
}
path "transit/keys/sops-key/rotate" {
  capabilities = ["update"]
}

path "auth/token/lookup-self" {
  capabilities = ["read"]
}
