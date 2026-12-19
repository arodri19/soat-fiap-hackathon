.DEFAULT_GOAL := help
COMPOSE := docker compose

.PHONY: help keys up update-frontend down clean ps logs scale load e2e config lint-contracts processor-test processor-lint \
	k8s-up k8s-status k8s-watch k8s-password k8s-down k8s-validate

help: ## Lista os comandos
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

INIT_JOBS := minio-init
LONG_RUNNING := $(filter-out $(INIT_JOBS),$(shell $(COMPOSE) config --services 2>/dev/null))

keys: ## Gera a chave RS256 do JWT em infra/secrets (uma vez)
	@mkdir -p infra/secrets
	@test -f infra/secrets/jwt-private.pem \
		|| (openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out infra/secrets/jwt-private.pem 2>/dev/null \
		&& chmod 644 infra/secrets/jwt-private.pem && echo "Chave criada em infra/secrets/jwt-private.pem")

up: keys ## Sobe a infraestrutura e os serviços (gera a chave do JWT se faltar)
	$(COMPOSE) up -d --build --wait $(LONG_RUNNING)
	$(COMPOSE) up --no-log-prefix $(INIT_JOBS)

update-frontend: ## Baixa a última imagem publicada do frontend e recria o container
	$(COMPOSE) pull frontend
	$(COMPOSE) up -d --no-deps --wait frontend

down: ## Derruba os containers (mantém os dados)
	$(COMPOSE) down

clean: ## Derruba os containers e apaga os volumes
	$(COMPOSE) down -v

ps: ## Status dos containers
	$(COMPOSE) ps

logs: ## Acompanha os logs (ex.: make logs s=rabbitmq)
	$(COMPOSE) logs -f $(s)

scale: ## Escala o worker (ex.: make scale n=3)
	$(COMPOSE) up -d --no-recreate --scale processor=$(or $(n),2) processor

load: ## Teste de carga: rajada de uploads (ex.: make load VIDEOS=100 VUS=30)
	docker run --rm --network host -v $(CURDIR)/tests:/tests -w /tests/load \
		-e VIDEOS=$(or $(VIDEOS),30) -e VUS=$(or $(VUS),15) \
		grafana/k6:1.4.2 run --quiet upload-burst.js

e2e: ## Teste E2E do sistema completo (requer make up)
	node --test tests/e2e/*.test.mjs

config: ## Valida o docker-compose.yml
	$(COMPOSE) config -q && echo "docker-compose.yml válido"

lint-contracts: ## Valida os contratos OpenAPI e AsyncAPI
	npx --yes @redocly/cli@1.25.11 lint --config contracts/redocly.yaml contracts/openapi/auth.yaml contracts/openapi/videos.yaml
	npx --yes @asyncapi/cli@2.7.1 validate contracts/asyncapi.yaml

# ---------------------------------------------------------------- Kubernetes local (opcional): Kind + ArgoCD + KEDA
k8s-up: keys ## Sobe tudo no Kubernetes local, com deploy pelo ArgoCD (antes: make down)
	infra/k8s/cluster.sh up

k8s-status: ## Aplicações do ArgoCD, pods e escala do worker
	infra/k8s/cluster.sh status

k8s-watch: ## Acompanha o KEDA escalando o worker (Ctrl+C para sair)
	infra/k8s/cluster.sh watch

k8s-password: ## Senha do usuário admin do ArgoCD
	infra/k8s/cluster.sh password

k8s-down: ## Apaga o cluster Kubernetes local e os dados dele
	infra/k8s/cluster.sh down

k8s-validate: ## Valida os manifests com os schemas do Kubernetes, ArgoCD e KEDA
	for dir in app apps argocd; do \
		echo "== $$dir" && kubectl kustomize infra/k8s/$$dir | docker run --rm -i ghcr.io/yannh/kubeconform:v0.8.0 \
			-strict -summary -kubernetes-version 1.36.4 -skip CustomResourceDefinition -schema-location default \
			-schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/3b743852b824013b4c6f16fbe7668882adb3e9af/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
			- || exit 1; \
	done

# ---------------------------------------------------------------- processor (Go via Docker: não precisa de Go instalado)
GO_DEV_IMAGE := fiapx-processor-dev
GO_CACHE := $(HOME)/.cache/fiapx-go
UID_GID := $(shell id -u):$(shell id -g)
DOCKER_GID := $(shell stat -c %g /var/run/docker.sock 2>/dev/null)
GO_ENV := -e HOME=/tmp -e GOMODCACHE=/cache/mod -e GOCACHE=/cache/build -e GOFLAGS=-buildvcs=false

processor-test: ## Testes do processor (unitários + E2E com Testcontainers) em container
	@mkdir -p $(GO_CACHE)
	docker build -q --target dev -t $(GO_DEV_IMAGE) services/processor >/dev/null
	docker run --rm -u $(UID_GID) --group-add $(DOCKER_GID) --network host \
		-v /var/run/docker.sock:/var/run/docker.sock -v $(CURDIR):/repo -v $(GO_CACHE):/cache \
		$(GO_ENV) -e TESTCONTAINERS_RYUK_DISABLED=true -w /repo/services/processor \
		$(GO_DEV_IMAGE) go test -race -cover -timeout 10m ./...

processor-lint: ## golangci-lint v2 + govulncheck do processor em container
	@mkdir -p $(GO_CACHE)
	docker run --rm -u $(UID_GID) -v $(CURDIR)/services/processor:/app -v $(GO_CACHE):/cache \
		$(GO_ENV) -e GOLANGCI_LINT_CACHE=/cache/lint -w /app \
		golangci/golangci-lint:v2.15.0 golangci-lint run ./...
	docker build -q --target dev -t $(GO_DEV_IMAGE) services/processor >/dev/null
	docker run --rm -u $(UID_GID) -v $(CURDIR):/repo -v $(GO_CACHE):/cache $(GO_ENV) \
		-w /repo/services/processor $(GO_DEV_IMAGE) go run golang.org/x/vuln/cmd/govulncheck@latest ./...
