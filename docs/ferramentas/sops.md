# SOPS + age

## O que é

- **SOPS:** cifra só os valores de um YAML (aqui, `data` e `stringData`), deixando as chaves e a
  estrutura legíveis. O arquivo cifrado vai para o Git.
- **age:** formato de chave assimétrica simples. As chaves deste repositório são pós-quânticas
  (`age1pq1...`).
- **Transit do OpenBao:** o SOPS também pode cifrar com uma chave que fica no
  [OpenBao](openbao.md), sem nunca sair dele (`hc_vault`).

## Por que está aqui

O Git guarda todo o estado do cluster, inclusive senhas. O SOPS deixa isso seguro e ainda
permite revisar a mudança em merge request (os nomes das chaves ficam visíveis).

## Onde está

| O quê | Arquivo |
|---|---|
| Regras de criptografia | `clusters/dev/.sops.yaml` |
| Chave age do cluster (POC) | `sops.agekey` (versionada de propósito na POC; rotacionar antes de produção) |
| Secret de decriptação do Flux | `flux-system/sops-age` (criado por `make init-sops` ou `make bootstrap`) |

## Como funciona aqui

Cada arquivo cifrado tem uma **data key** aleatória. Os valores são cifrados com ela, e ela é
cifrada para cada "grupo de chaves". O `.sops.yaml` define duas regras:

| Caminho | Grupos | Para decifrar |
|---|---|---|
| `base/**` | 1 grupo: age (cluster + break-glass) | qualquer uma das duas chaves age |
| `security/**`, `apps/**` | 3 grupos, `shamir_threshold: 2` | **2 dos 3**: age do cluster, OpenBao transit, age break-glass |

`base/` usa só age porque esses segredos são aplicados antes de o OpenBao existir (ex.: senha
do dashboard do Traefik).

Em `security/` e `apps/`, as combinações que decifram são:

| Combinação | Quem tem | Uso |
|---|---|---|
| age do cluster + OpenBao | Flux; pessoas da plataforma | dia a dia |
| age do cluster + age break-glass | quem guarda a chave offline | OpenBao perdido ou fora do ar |
| OpenBao + age break-glass | — | possível, mas não é um caminho previsto |

Só o OpenBao, ou só uma chave age, **não** decifra.

### O endereço do OpenBao fica no arquivo

O `.sops.yaml` só é lido na hora de **cifrar**. O endereço
`https://openbao.lappis.rocks/v1/transit/keys/sops-key` fica gravado dentro de cada arquivo
cifrado, e é ele que o SOPS usa para decifrar. Trocar o endereço no `.sops.yaml` não muda os
arquivos que já existem: é preciso cifrá-los de novo. Por isso o mesmo nome precisa funcionar
de fora (borda) e de dentro do cluster ([split-horizon](traefik.md#dns-interno-split-horizon)).

## Operação

```bash
# Login pessoal no OpenBao (o sops lê VAULT_TOKEN)
export VAULT_ADDR=https://openbao.lappis.rocks VAULT_CACERT=$PWD/openbao-ca.crt
bao login -method=userpass username=<usuario>
export VAULT_TOKEN="$(bao print token)"

# Secret novo, sem arquivo em texto claro: pede os valores sem eco e já grava cifrado
make secret APP=meu-app NAME=meu-app-db KEYS="username password"
# ou: scripts/new-secret.sh clusters/dev/apps/meu-app meu-app-tls tls.crt=@cert.pem

make encrypt FILE=clusters/dev/apps/meu-app/secret.yaml
make decrypt FILE=...      # exige sops-decrypt no OpenBao E uma chave age
make check-secrets         # confere se nenhum segredo foi commitado em texto claro
```

Devs só cifram, então `sops edit` num segredo existente não funciona para eles (editar exige
decifrar). Para trocar um valor, gere o arquivo de novo (`scripts/new-secret.sh -f ...`).

## Recuperação

### OpenBao novo (bootstrap do zero, raft perdido)

Um OpenBao novo tem outra `sops-key`. Os arquivos cifrados com o anterior não decifram mais pelo
caminho "age + OpenBao", e a fase que os contém falha com `cannot get sops data key`.

Com as duas chaves age (cluster + break-glass) no `SOPS_AGE_KEY_FILE`, e logado no OpenBao novo
com `sops-encrypt`:

```bash
sops rotate --in-place <arquivo>
```

O `rotate` decifra com os dois fatores age, gera uma data key nova e cifra de novo para os três
grupos, agora com a `sops-key` atual. Faça isso para cada arquivo de `security/` e `apps/`,
commite e reconcilie.

### Rotação da chave transit

`bao write -f transit/keys/sops-key/rotate` cria uma versão nova da chave; as antigas continuam
decifrando. Para trazer os arquivos para a versão nova, quem tem `sops-decrypt` roda
`sops rotate` (ou usa `transit/rewrap`).

## Pendências

- Rotacionar as chaves age antes de produção: a do cluster está versionada no repositório
  público.
- `clusters/dev/security/secrets-test.yaml` aponta para o Vault antigo e não decifra mais.
