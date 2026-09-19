SHELL := /bin/bash
.DEFAULT_GOAL := help

# Colors
CYAN   := \033[36m
GREEN  := \033[32m
YELLOW := \033[33m
RED    := \033[31m
RESET  := \033[0m

CLUSTER_PATH ?= clusters/dev
SOPS_CONFIG  ?= $(CLUSTER_PATH)/.sops.yaml
AGE_KEY_FILE ?= sops.agekey

##@ Ajuda
.PHONY: help
help: ## Exibe este menu de ajuda
	@awk 'BEGIN {FS = ":.*##"; printf "\n"} /^[a-zA-Z_-]+:.*?##/ { printf "  $(GREEN)%-20s$(RESET) %s\n", $$1, $$2 } /^##@/ { printf "\n$(YELLOW)%s$(RESET)\n", substr($$0, 5) } ' $(MAKEFILE_LIST)
	@echo ""

##@ Setup Hooks
.PHONY: install-hooks
install-hooks: ## Ativa os Git Hooks do repositório (.githooks)
	@git config core.hooksPath .githooks
	@chmod +x .githooks/pre-commit
	@echo -e "$(GREEN)✔ Git hooks configurados com sucesso (.githooks/pre-commit)!$(RESET)"

##@ GitOps & Flux CD
.PHONY: status
status: ## Exibe o status dinâmico de Kustomizations, Sources e HelmReleases
	@echo -e "\n$(YELLOW)─── Flux Sources ───$(RESET)"
	@flux get sources git -n flux-system 2>/dev/null || kubectl get gitrepositories -A
	@echo -e "\n$(YELLOW)─── Flux Kustomizations ───$(RESET)"
	@flux get kustomizations -n flux-system 2>/dev/null || kubectl get kustomizations -A
	@echo -e "\n$(YELLOW)─── Helm Releases ───$(RESET)"
	@flux get helmreleases -A 2>/dev/null || kubectl get helmreleases -A

.PHONY: reconcile
reconcile: ## Reconcilia dinamicamente o repositório Git e todas as Kustomizations ativas
	@echo -e "$(CYAN)Sincronizando repositório Git com o Flux...$(RESET)"
	@flux reconcile source git flux-system -n flux-system || true
	@echo -e "$(CYAN)Descobrindo e reconciliando todas as Kustomizations...$(RESET)"
	@KS_LIST=$$(kubectl get kustomizations -n flux-system -o jsonpath='{.items[*].metadata.name}' 2>/dev/null | tr ' ' '\n' | sort); \
	if [ -n "$$KS_LIST" ]; then \
		for ks in $$KS_LIST; do \
			echo -e "  $(CYAN)↻ Reconciliando: $$ks$(RESET)"; \
			flux reconcile kustomization "$$ks" --with-source || true; \
		done; \
	else \
		flux reconcile kustomization 01-governance --with-source 2>/dev/null || true; \
		flux reconcile kustomization 02-storage-operator --with-source 2>/dev/null || true; \
		flux reconcile kustomization 02-storage-cluster --with-source 2>/dev/null || true; \
		flux reconcile kustomization 03-platform --with-source 2>/dev/null || true; \
		flux reconcile kustomization 04-security --with-source 2>/dev/null || true; \
		flux reconcile kustomization 05-apps --with-source 2>/dev/null || true; \
	fi
	@echo -e "$(GREEN)✔ Reconciliamento concluído!$(RESET)"

.PHONY: reconcile-apps
reconcile-apps: ## Reconcilia apenas a fase 05-apps (Aplicações)
	@echo -e "$(CYAN)Reconciliando 05-apps...$(RESET)"
	@flux reconcile kustomization 05-apps --with-source
	@echo -e "$(GREEN)✔ 05-apps sincronizado!$(RESET)"

.PHONY: logs-flux
logs-flux: ## Acompanha os logs em tempo real de todos os controladores do Flux
	@flux logs -f --all-namespaces

##@ Segredos & SOPS
.PHONY: init-sops
init-sops: ## Injeta a chave Age local no secret sops-age do Flux
	@if [ -f "$(AGE_KEY_FILE)" ]; then \
		echo -e "$(CYAN)Injetando $(AGE_KEY_FILE) no namespace flux-system...$(RESET)"; \
		kubectl create secret generic sops-age -n flux-system \
			--from-file=age.agekey=$(AGE_KEY_FILE) \
			--dry-run=client -o yaml | kubectl apply -f -; \
		echo -e "$(GREEN)✔ Secret sops-age configurado!$(RESET)"; \
	elif [ -f "$$HOME/.config/sops/age/keys.txt" ]; then \
		echo -e "$(CYAN)Injetando ~/.config/sops/age/keys.txt no namespace flux-system...$(RESET)"; \
		kubectl create secret generic sops-age -n flux-system \
			--from-file=age.agekey=$$HOME/.config/sops/age/keys.txt \
			--dry-run=client -o yaml | kubectl apply -f -; \
		echo -e "$(GREEN)✔ Secret sops-age configurado!$(RESET)"; \
	else \
		echo -e "$(RED)❌ Nenhuma chave Age encontrada em $(AGE_KEY_FILE) ou ~/.config/sops/age/keys.txt$(RESET)"; \
		exit 1; \
	fi

.PHONY: encrypt
encrypt: ## Criptografa um arquivo com SOPS. Uso: make encrypt FILE=path/to/secret.yaml
	@if [ -z "$(FILE)" ]; then \
		echo -e "$(RED)Erro: Especifique o arquivo. Exemplo: make encrypt FILE=clusters/dev/apps/meu-app/secret.yaml$(RESET)"; \
		exit 1; \
	fi
	@echo -e "$(CYAN)Criptografando $(FILE)...$(RESET)"
	@sops --config $(SOPS_CONFIG) --encrypt --in-place $(FILE)
	@echo -e "$(GREEN)✔ $(FILE) criptografado com sucesso!$(RESET)"

.PHONY: decrypt
decrypt: ## Visualiza o conteúdo decriptado de um arquivo. Uso: make decrypt FILE=path/to/secret.yaml
	@if [ -z "$(FILE)" ]; then \
		echo -e "$(RED)Erro: Especifique o arquivo. Exemplo: make decrypt FILE=clusters/dev/apps/meu-app/secret.yaml$(RESET)"; \
		exit 1; \
	fi
	@sops --config $(SOPS_CONFIG) --decrypt $(FILE)

.PHONY: check-secrets
check-secrets: ## Verifica via sops filestatus se todos os segredos YAML estão criptografados
	@echo -e "$(CYAN)Verificando integridade dos segredos no repositório...$(RESET)"
	@FAILED=0; \
	for f in $$(find clusters -type f \( -name "*secret*.yaml" -o -name "*unseal-keys*.yaml" \) 2>/dev/null); do \
		STATUS=$$(sops filestatus "$$f" 2>/dev/null || echo '{"encrypted":false}'); \
		if echo "$$STATUS" | grep -q '"encrypted":false'; then \
			echo -e "  $(RED)✖ NÃO CRIPTOGRAFADO: $$f$(RESET)"; \
			FAILED=1; \
		else \
			echo -e "  $(GREEN)✔ Criptografado: $$f$(RESET)"; \
		fi \
	done; \
	if [ $$FAILED -eq 1 ]; then \
		echo -e "\n$(RED)Atenção: Existem arquivos em texto claro!$(RESET)"; \
		exit 1; \
	else \
		echo -e "\n$(GREEN)✔ Todos os segredos estão devidamente criptografados!$(RESET)"; \
	fi

##@ OpenBao
.PHONY: bao-status
bao-status: ## Inspeciona o estado de seal e saúde em TODAS as réplicas do OpenBao
	@echo -e "$(CYAN)Descobrindo réplicas do OpenBao no namespace openbao...$(RESET)"
	@PODS=$$(kubectl get pods -n openbao -l app.kubernetes.io/name=openbao -o jsonpath='{.items[*].metadata.name}' 2>/dev/null); \
	if [ -z "$$PODS" ]; then \
		PODS=$$(kubectl get pods -n openbao -o jsonpath='{.items[*].metadata.name}' 2>/dev/null | tr ' ' '\n' | grep -E '^openbao-' || true); \
	fi; \
	if [ -z "$$PODS" ]; then \
		echo -e "$(YELLOW)Nenhum pod do OpenBao encontrado.$(RESET)"; \
		kubectl get pods -n openbao 2>/dev/null || true; \
	else \
		for pod in $$PODS; do \
			echo -e "\n$(YELLOW)─── Status da Réplica: $$pod ───$(RESET)"; \
			kubectl exec -n openbao "$$pod" -- bao status 2>&1 || true; \
		done; \
	fi

.PHONY: bao-unseal
bao-unseal: ## Destrava réplica(s) do OpenBao. Uso: make bao-unseal [POD=openbao-1]
	@if [ -n "$(POD)" ]; then \
		echo -e "$(CYAN)Iniciando unseal na réplica específica: $(POD)...$(RESET)"; \
		kubectl exec -it -n openbao "$(POD)" -- bao operator unseal; \
	else \
		PODS=$$(kubectl get pods -n openbao -l app.kubernetes.io/name=openbao -o jsonpath='{.items[*].metadata.name}' 2>/dev/null); \
		if [ -z "$$PODS" ]; then \
			PODS=$$(kubectl get pods -n openbao -o jsonpath='{.items[*].metadata.name}' 2>/dev/null | tr ' ' '\n' | grep -E '^openbao-' || true); \
		fi; \
		if [ -z "$$PODS" ]; then \
			echo -e "$(RED)Nenhum pod do OpenBao encontrado para unseal.$(RESET)"; \
			exit 1; \
		fi; \
		for pod in $$PODS; do \
			SEALED=$$(kubectl exec -n openbao "$$pod" -- bao status 2>/dev/null | grep -i "^Sealed" | awk '{print $$2}' || echo "unknown"); \
			if [ "$$SEALED" = "true" ]; then \
				echo -e "\n$(YELLOW)⚠️  Réplica '$$pod' está SELADA. Iniciando unseal interativo...$(RESET)"; \
				kubectl exec -it -n openbao "$$pod" -- bao operator unseal || true; \
			elif [ "$$SEALED" = "false" ]; then \
				echo -e "  $(GREEN)✔ Réplica '$$pod' já está DESTRAVADA (Unsealed).$(RESET)"; \
			else \
				echo -e "  $(YELLOW)Tentando unseal na réplica '$$pod'...$(RESET)"; \
				kubectl exec -it -n openbao "$$pod" -- bao operator unseal || true; \
			fi; \
		done; \
	fi

.PHONY: rotate-token
rotate-token: ## Dispara a execução de todos os CronJobs de rotação de token do OpenBao
	@echo -e "$(CYAN)Descobrindo CronJobs de rotação no namespace openbao...$(RESET)"
	@CRONJOBS=$$(kubectl get cronjob -n openbao -o jsonpath='{.items[*].metadata.name}' 2>/dev/null); \
	if [ -z "$$CRONJOBS" ]; then \
		echo -e "$(YELLOW)Nenhum CronJob encontrado em 'openbao'. Tentando 'openbao-sops-token-rotator'...$(RESET)"; \
		kubectl create job --from=cronjob/openbao-sops-token-rotator manual-token-rotate-$$(date +%s) -n openbao 2>/dev/null || true; \
	else \
		for cj in $$CRONJOBS; do \
			echo -e "  $(CYAN)↻ Disparando job para: $$cj$(RESET)"; \
			kubectl create job --from=cronjob/$$cj manual-$$cj-$$(date +%s) -n openbao; \
		done; \
	fi; \
	echo -e "$(GREEN)✔ Job(s) de rotação disparados! Acompanhe com: kubectl get jobs -n openbao$(RESET)"

##@ Storage & Rook-Ceph
.PHONY: ceph-status
ceph-status: ## Exibe a saúde de todos os CephClusters, BlockPools e ObjectStores
	@echo -e "$(YELLOW)─── Ceph Clusters ───$(RESET)"
	@kubectl get cephcluster -n rook-ceph 2>/dev/null || kubectl get cephcluster -A
	@echo -e "\n$(YELLOW)─── Ceph BlockPools ───$(RESET)"
	@kubectl get cephblockpools -n rook-ceph 2>/dev/null || kubectl get cephblockpools -A
	@echo -e "\n$(YELLOW)─── Ceph ObjectStores (S3) ───$(RESET)"
	@kubectl get cephobjectstores -n rook-ceph 2>/dev/null || kubectl get cephobjectstores -A

.PHONY: ceph-buckets
ceph-buckets: ## Lista todos os ObjectBucketClaims (OBC) e buckets S3 ativos em todos os namespaces
	@kubectl get obc -A

##@ Backup & DR (Velero)
.PHONY: backup-list
backup-list: ## Lista todos os backups disponíveis no Velero
	@velero backup get 2>/dev/null || kubectl get backups.velero.io -n velero

.PHONY: backup
backup: ## Dispara um backup manual. Uso: make backup NS=example-app [NAME=meu-backup]
	@if [ -z "$(NS)" ]; then \
		echo -e "$(RED)Erro: Informe o namespace. Exemplo: make backup NS=example-app$(RESET)"; \
		exit 1; \
	fi
	@BKP_NAME=$${NAME:-manual-$(NS)-$$(date +%Y%m%d%H%M%S)}; \
	echo -e "$(CYAN)Criando backup '$$BKP_NAME' para o namespace '$(NS)'...$(RESET)"; \
	velero backup create $$BKP_NAME --include-namespaces=$(NS) --wait

##@ Infos Gerais do Cluster
.PHONY: nodes
nodes: ## Lista todos os nós do cluster, roles e IPs
	@kubectl get nodes -o wide

.PHONY: pods
pods: ## Lista todos os pods no cluster em todos os namespaces
	@kubectl get pods -A

.PHONY: ingress
ingress: ## Lista todas as rotas de Ingress/Traefik e certificados TLS
	@echo -e "$(YELLOW)─── Traefik IngressRoutes ───$(RESET)"
	@kubectl get ingressroutes -A
	@echo -e "\n$(YELLOW)─── Cert-Manager Certificates ───$(RESET)"
	@kubectl get certificates -A
