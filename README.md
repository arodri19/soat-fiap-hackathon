# FIAP X — Processador de Vídeos

Hackathon **SOAT — Fase 5 (FIAP Pós Tech)**. O usuário envia vídeos e baixa um `.zip` com os frames extraídos.

Esta versão reescreve o [projeto base](legacy/) com arquitetura de microsserviços e mensageria. A versão nova processa vários vídeos ao mesmo tempo, não perde requisições em picos, exige usuário e senha, lista o status dos vídeos de cada usuário e avisa por e-mail quando um processamento falha.

## Documentação

| Documento | Conteúdo |
|---|---|
| [docs/arquitetura.md](docs/arquitetura.md) | Requisitos × solução, diagramas C4, fluxos (login, upload, falha), mensageria, dados, escalabilidade, segurança, observabilidade, CI/CD |
| [docs/adr](docs/adr) | Decisões de arquitetura (monorepo, Go × NestJS, banco por serviço, outbox, RabbitMQ, S3, JWT, SQL puro, frontend separado, Kubernetes com ArgoCD) |
| [contracts](contracts) | Contratos HTTP (OpenAPI) e de mensagens (AsyncAPI) |

### Entregáveis do hackathon

- [x] **Documentação da arquitetura:** [docs/arquitetura.md](docs/arquitetura.md) + [ADRs](docs/adr)
- [x] **Script de criação do banco e dos demais recursos:**
  - [infra/db/init](infra/db/init/01-create-databases.sh): databases e usuários por serviço;
  - migrations [auth](services/auth/migrations/001_init.sql) e [video-api](services/video-api/migrations/001_init.sql), além do [schema consolidado](infra/db/schema.sql);
  - [filas do RabbitMQ](infra/rabbitmq/definitions.json) e [buckets](infra/minio/create-buckets.sh).
- [x] **Links do GitHub:** este repositório e o do [frontend](https://github.com/arodri19/soat-fiap-hackathon-frontend)
- [ ] **Vídeo de até 10 minutos**

## Arquitetura

```mermaid
flowchart LR
    U[Navegador<br/>Vue 3 + Vuetify] --> GW[Gateway nginx]
    GW -->|/api/auth| AUTH[auth-service<br/>NestJS]
    GW -->|/api/videos| API[video-api<br/>NestJS]
    AUTH --> PGA[(Postgres<br/>auth_db)]
    AUTH --> R[(Redis)]
    API -. JWKS .-> AUTH
    API --> PGV[(Postgres<br/>video_db)]
    API --> S3[(MinIO / S3)]
    API -->|video.requested| MQ{{RabbitMQ}}
    MQ --> W[processor-worker × N<br/>Go + ffmpeg]
    W --> S3
    W -->|processing / done / failed| MQ
    MQ -->|status| API
    MQ -->|video.failed| N[notification-service<br/>NestJS]
    N --> MAIL[E-mail]
```

| Serviço | Pasta | Stack | Status |
|---|---|---|---|
| auth-service | [services/auth](services/auth) | Node + NestJS | ✅ Implementado |
| video-api | [services/video-api](services/video-api) | Node + NestJS | ✅ Implementado |
| processor-worker | [services/processor](services/processor) | Go + ffmpeg | ✅ Implementado |
| notification-service | [services/notification](services/notification) | Node + NestJS | ✅ Implementado |
| frontend | [soat-fiap-hackathon-frontend](https://github.com/arodri19/soat-fiap-hackathon-frontend) (outro repositório) | Vue 3 + Vuetify | ✅ Implementado |

**Decisões principais**
- **Banco por serviço.** O worker não acessa banco: ele publica eventos de status e a video-api atualiza o próprio banco.
- **Outbox transacional + filas quorum + ack manual + retry/DLQ.** Nenhum upload aceito fica sem processamento.
- **JWT RS256.** Os serviços validam o token localmente pela chave pública (JWKS), sem chamar o auth a cada requisição.
- **Monorepo no backend, frontend em repositório próprio.** Cada serviço tem `package.json`/`go.mod`, Dockerfile e pipeline próprios e nenhum importa código de outro, então podem virar repositórios separados sem retrabalho.

## Estrutura

```
services/        microsserviços (um projeto independente por pasta)
contracts/       OpenAPI (HTTP) e AsyncAPI (mensagens): fonte única dos contratos
infra/
  db/            criação dos databases por serviço + schema.sql de referência
  rabbitmq/      exchanges, filas, DLQ e retry (definitions.json)
  minio/         criação dos buckets
  gateway/       roteamento /api/*
  monitoring/    Prometheus e Grafana
  k8s/           Kubernetes local: manifests, ArgoCD e KEDA
legacy/          projeto base original, mantido como referência
.github/         CI (por serviço, com check consolidado ci-ok) e CD (GHCR)
```

## Como rodar

O deploy é local, com Docker Compose. Não precisa de conta em nuvem nem de login em registry. Testado em Linux. Há também a opção de rodar em [Kubernetes com ArgoCD](#kubernetes-com-argocd-opcional).

### 1. Pré-requisitos

- **Docker** com **Compose v2** (`docker compose version`), **git**, **make** e **openssl**
- **Node 22**, só para rodar o teste E2E (`make e2e`)
- **Portas livres:** 8080 (aplicação), 3000, 3001, 3002, 1025, 5432, 5672, 6379, 8025, 9000, 9001, 9090, 15672 e 15692

### 2. Subir

```bash
git clone https://github.com/arodri19/soat-fiap-hackathon.git
cd soat-fiap-hackathon
make up
```

O `make up` faz tudo: gera a chave do JWT, builda os serviços, baixa a imagem publicada do [frontend](https://github.com/arodri19/soat-fiap-hackathon-frontend), cria databases, filas e buckets e espera os serviços ficarem saudáveis. A primeira vez demora mais, por causa do download das imagens.

### 3. Conferir

```bash
make ps     # os serviços com health check aparecem como "healthy"
make e2e    # 7 cenários do sistema completo; o resumo termina com "fail 0"
```

Para conferir pela tela, abra **http://localhost:8080** e crie uma conta:
1. Envie `tests/fixtures/sample-5s.mp4`. Ele passa para "Concluído", com 5 frames, e libera o botão "Baixar zip".
2. Envie um arquivo de texto renomeado para `.mp4`. Ele passa para "Erro", e o e-mail aparece em http://localhost:8025.

### 4. Desligar

```bash
make down   # mantém os dados
make clean  # apaga também os volumes
```

### Outros comandos

```bash
make scale n=3          # 3 réplicas do worker processando em paralelo
make load VIDEOS=200    # rajada de uploads simultâneos: confere que nenhum se perde
make update-frontend    # baixa a versão mais recente do frontend
make logs s=processor   # logs de um serviço
make help               # todos os comandos
```

### Endereços

| Componente | URL local | Acesso |
|---|---|---|
| **Aplicação (front + API)** | **http://localhost:8080** | Crie uma conta na tela de cadastro; API em `/api/auth/*` e `/api/videos/*` |
| RabbitMQ | http://localhost:15672 | `fiapx` / `fiapx` |
| MinIO (console) | http://localhost:9001 | `minioadmin` / `minioadmin` |
| Mailpit (e-mails) | http://localhost:8025 | — |
| Grafana | http://localhost:3000 | Dashboard "FIAP X — Visão geral" abre sem login; `admin` / `admin` para editar |
| Prometheus | http://localhost:9090 | — |
| PostgreSQL | `localhost:5432` | `auth_user`/`auth_pass` em `auth_db`, `video_user`/`video_pass` em `video_db` |
| Redis | `localhost:6379` | — |

> As credenciais acima valem apenas para o ambiente local.

### Se algo falhar

| Sintoma | O que fazer |
|---|---|
| `port is already allocated` | Outro programa usa a porta. As do PostgreSQL e da aplicação mudam no `.env` (`cp .env.example .env`, depois `POSTGRES_PORT` ou `GATEWAY_PORT`). Nas demais, encerre o outro programa |
| Serviço `unhealthy` | `make logs s=<serviço>` mostra a causa |
| Voltar ao estado inicial | `make clean && make up` |

## Kubernetes com ArgoCD (opcional)

O mesmo sistema em um cluster Kubernetes local, com deploy automatizado e o worker escalando sozinho:

- **[Kind](https://kind.sigs.k8s.io):** cria o cluster dentro do Docker.
- **[ArgoCD](https://argo-cd.readthedocs.io):** aplica o que está em [infra/k8s](infra/k8s) na `main`. Quando o CD publica uma imagem nova, ele também faz o rollout.
- **[KEDA](https://keda.sh):** aumenta e diminui as réplicas do worker conforme a fila do RabbitMQ.

```mermaid
flowchart LR
    PR[PR mergeado<br/>na main] --> CD[CD publica<br/>imagem no GHCR]
    PR --> GIT[(manifests<br/>infra/k8s)]
    subgraph Kind
      IU[Image Updater] -->|digest novo| ARGO[ArgoCD]
      ARGO -->|sync| APP[FIAP X]
      KEDA -->|réplicas| W[worker × 1 a 6]
    end
    CD -.->|consulta a cada 1 min| IU
    GIT -.->|consulta a cada 1 min| ARGO
    APP --- W
```

### Subir

Pré-requisitos: Linux amd64, **Docker**, **git**, **make**, **openssl** e **curl**. O `kind` e o `kubectl` são baixados para `.tools/`, sem instalar nada no sistema nem alterar o `~/.kube/config`.

```bash
make down      # se o Docker Compose estiver no ar: as portas são as mesmas
make k8s-up    # cluster + ArgoCD + KEDA + aplicação; termina mostrando a senha do ArgoCD
make e2e       # os mesmos 7 cenários, agora no Kubernetes
```

A primeira vez levou cerca de 4 minutos no teste, quase tudo em download de imagens. A aplicação e os painéis ficam nos [mesmos endereços](#endereços) do Compose, e o **ArgoCD em http://localhost:8081** (usuário `admin`, senha em `make k8s-password`). PostgreSQL e Redis não ficam expostos. Os dados do Compose e os do cluster são separados.

### Ver funcionando

| O quê | Como |
|---|---|
| Worker escalando | `make k8s-watch` em um terminal e `make load VIDEOS=500 VUS=40` em outro: as réplicas vão de 1 a 6 e voltam a 1 |
| Autocorreção | `export KUBECONFIG=$PWD/.tools/kubeconfig PATH=$PWD/.tools/bin:$PATH` e depois `kubectl -n fiapx delete deploy gateway`: o ArgoCD recria em segundos |
| Deploy pelo git | Um merge na `main` que altere `infra/k8s` aparece no ArgoCD em 1 a 2 minutos |
| Situação geral | `make k8s-status` |

Para testar os manifests de uma branch já enviada ao GitHub: `K8S_REVISION=feat/minha-branch make k8s-up`.

### Desligar

```bash
make k8s-down   # apaga o cluster e os dados dele
```

### Se algo falhar

| Sintoma | O que fazer |
|---|---|
| `o Docker Compose está no ar` | `make down` e tente de novo |
| `tempo esgotado esperando` | Em conexão lenta, rode `make k8s-up` de novo: ele continua de onde parou. Se persistir, `make k8s-status` mostra o motivo |
| `too many open files` nos logs dos pods | `sudo sysctl fs.inotify.max_user_instances=512` |

## Observabilidade e testes do sistema

- **Dashboard no Grafana**, provisionado automaticamente ([fiapx-overview.json](infra/monitoring/grafana/dashboards/fiapx-overview.json)). Mostra:
  - vídeos recebidos × concluídos × falhas e a vazão por minuto;
  - fila do worker (aguardando, em processamento, em retry), outbox pendente e DLQs;
  - workers ativos, vídeos em processamento por réplica e tempo de processamento (p50/p95);
  - latência p95 e erros 5xx por serviço, logins e e-mails enviados.
- **Métricas:** todos os serviços expõem `/metrics`. As réplicas do worker são descobertas por DNS, e o RabbitMQ expõe métricas por fila.
- **E2E do sistema** ([tests/e2e](tests/e2e/system.test.mjs)): testa a stack real pela porta da frente.
  - Autenticação: rotas protegidas, `/me`, refresh por cookie e logout.
  - Upload de um vídeo real, que fica `DONE` e gera um zip com 5 frames.
  - 6 uploads em paralelo.
  - Arquivo inválido, que fica `FAILED` e gera e-mail no Mailpit.
  - Validações e isolamento entre usuários.
  - Roda no CI a cada PR que muda a aplicação.
- **Teste de carga** ([tests/load](tests/load/upload-burst.js), k6): rajada de uploads simultâneos. Ele confere que todos foram aceitos e que a fila drena com tudo concluído. Por exemplo, 200 uploads com 40 usuários virtuais e 3 workers drenam em cerca de 10 s, sem nenhum perdido.

## Contratos

- [contracts/openapi/auth.yaml](contracts/openapi/auth.yaml): cadastro, login, refresh, logout, JWKS
- [contracts/openapi/videos.yaml](contracts/openapi/videos.yaml): upload, listagem de status, download
- [contracts/asyncapi.yaml](contracts/asyncapi.yaml): eventos `video.requested`, `video.processing`, `video.done`, `video.failed`

Para validar: `make lint-contracts`.

## Fluxo de desenvolvimento

`main` ⇒ `homologacao` ⇒ `feat/*`. Toda branch nasce de `homologacao` e volta para ela por PR; `homologacao` vai para `main` por PR. Não há push direto em `main` nem em `homologacao`.

- **CI:** roda lint, testes, cobertura e build apenas dos serviços alterados. O check `ci-ok` consolida o resultado e é obrigatório para o merge.
- **CD:** a cada merge, builda e publica no GHCR as imagens alteradas, com a tag `:homolog` ou `:latest` conforme a branch. O deploy é local: manual com [Docker Compose](#como-rodar) ou automatizado com [ArgoCD](#kubernetes-com-argocd-opcional).

Imagens públicas (não precisam de login):

| Imagem | Repositório |
|---|---|
| `ghcr.io/arodri19/fiapx-auth` | este |
| `ghcr.io/arodri19/fiapx-video-api` | este |
| `ghcr.io/arodri19/fiapx-processor` | este |
| `ghcr.io/arodri19/fiapx-notification` | este |
| `ghcr.io/arodri19/soat-fiap-hackathon-frontend` | [soat-fiap-hackathon-frontend](https://github.com/arodri19/soat-fiap-hackathon-frontend) |
