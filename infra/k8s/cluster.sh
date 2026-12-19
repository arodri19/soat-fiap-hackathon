#!/usr/bin/env bash
# Cluster Kubernetes local (Kind) com ArgoCD e KEDA. Use pelos alvos do Makefile:
#   make k8s-up      cria o cluster, instala o ArgoCD e espera a FIAP X ficar pronta
#   make k8s-status  aplicações do ArgoCD, pods e escala do worker
#   make k8s-down    apaga o cluster e os dados dele
#
# Não altera o ~/.kube/config: o acesso fica em .tools/kubeconfig.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLS="$ROOT/.tools"
KIND_VERSION=v0.33.0
KUBECTL_VERSION=v1.36.4
CLUSTER=fiapx
REVISION="${K8S_REVISION:-main}"
export KUBECONFIG="$TOOLS/kubeconfig"
export PATH="$TOOLS/bin:$PATH"

info() { printf '\n\033[36m==> %s\033[0m\n' "$*"; }
fail() { printf '\033[31mErro: %s\033[0m\n' "$*" >&2; exit 1; }

# download <url> <url do sha256> <destino>
download() {
  local sum
  curl -fsSL --retry 3 -o "$3.tmp" "$1"
  sum="$(curl -fsSL --retry 3 "$2" | awk '{print $1}')"
  echo "$sum  $3.tmp" | sha256sum -c --quiet - || fail "checksum inválido: $1"
  chmod +x "$3.tmp"
  mv "$3.tmp" "$3"
}

# Baixa kind e kubectl nas versões fixadas, sem instalar nada no sistema
tools() {
  local arch
  [ "$(uname -s)" = Linux ] || fail "testado só em Linux (no Windows, use o WSL2)"
  case "$(uname -m)" in
    x86_64) arch=amd64 ;;
    *) fail "as imagens dos serviços são publicadas só para amd64" ;;
  esac
  mkdir -p "$TOOLS/bin"
  if [[ "$("$TOOLS/bin/kind" version 2>/dev/null)" != *"$KIND_VERSION "* ]]; then
    info "Baixando kind $KIND_VERSION"
    local kind="https://github.com/kubernetes-sigs/kind/releases/download/$KIND_VERSION/kind-linux-$arch"
    download "$kind" "$kind.sha256sum" "$TOOLS/bin/kind"
  fi
  if [[ "$("$TOOLS/bin/kubectl" version --client 2>/dev/null)" != *"$KUBECTL_VERSION"* ]]; then
    info "Baixando kubectl $KUBECTL_VERSION"
    local kubectl="https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/$arch/kubectl"
    download "$kubectl" "$kubectl.sha256" "$TOOLS/bin/kubectl"
  fi
}

# wait_for <segundos> <descrição> <comando...>: repete até o comando dar certo
wait_for() {
  local deadline=$((SECONDS + $1)) what="$2"
  shift 2
  until "$@" >/dev/null 2>&1; do
    if ((SECONDS >= deadline)); then
      status || true
      fail "tempo esgotado esperando: $what"
    fi
    sleep 3
  done
}

# Sincronizada, saudável e já na revisão pedida (o status anterior pode ser de outra)
root_ready() {
  app_ready root && [ "$(kubectl -n argocd get application root \
    -o 'jsonpath={.status.sync.comparedTo.source.targetRevision}')" = "$REVISION" ]
}

app_ready() {
  [ "$(kubectl -n argocd get application "$1" \
    -o 'jsonpath={.status.sync.status}/{.status.health.status}/{.status.operationState.phase}')" \
    = "Synced/Healthy/Succeeded" ]
}

up() {
  tools
  if [[ $'\n'"$(kind get clusters 2>/dev/null)"$'\n' != *$'\n'"$CLUSTER"$'\n'* ]]; then
    if [ -n "$(cd "$ROOT" && docker compose ps -q 2>/dev/null)" ]; then
      fail "o Docker Compose está no ar e usa as mesmas portas. Rode 'make down' antes (os dados ficam guardados)"
    fi
    info "Criando o cluster Kind"
    kind create cluster --config "$ROOT/infra/k8s/kind.yaml" --wait 120s
  fi

  info "Criando o Secret com a chave do JWT (fora do git)"
  kubectl create namespace fiapx --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n fiapx create secret generic jwt-private-key \
    --from-file="$ROOT/infra/secrets/jwt-private.pem" --dry-run=client -o yaml | kubectl apply -f -

  info "Instalando o ArgoCD"
  kubectl apply --server-side --force-conflicts -k "$ROOT/infra/k8s/argocd" >/dev/null
  kubectl -n argocd rollout status deploy/argocd-server deploy/argocd-repo-server --timeout=5m
  kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=5m

  info "Entregando a aplicação ao ArgoCD (revisão: $REVISION)"
  sed "s|targetRevision: main|targetRevision: $REVISION|" "$ROOT/infra/k8s/root.yaml" | kubectl apply -f -
  echo "Esperando o ArgoCD sincronizar tudo. A primeira vez baixa as imagens e leva alguns minutos."
  local app
  wait_for 900 "aplicação root na revisão $REVISION" root_ready
  for app in keda image-updater fiapx; do
    wait_for 300 "aplicação $app" app_ready "$app"
    echo "  $app: pronta"
  done

  info "Pronto"
  echo "Aplicação  http://localhost:8080"
  echo "ArgoCD     http://localhost:8081   usuário admin, senha: $(password)"
}

password() {
  kubectl -n argocd get secret argocd-initial-admin-secret -o 'jsonpath={.data.password}' | base64 -d
}

status() {
  kubectl -n argocd get applications
  # Mostra o motivo quando o ArgoCD não consegue ler ou aplicar os manifests
  kubectl -n argocd get applications \
    -o 'jsonpath={range .items[*]}{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}{end}'
  echo
  kubectl -n fiapx get pods
  echo
  kubectl -n fiapx get hpa
}

case "${1:-}" in
  up) up ;;
  down) tools; kind delete cluster --name "$CLUSTER" ;;
  status) status ;;
  password) password; echo ;;
  watch) kubectl -n fiapx get hpa -w ;;
  *) fail "uso: $0 up|down|status|password|watch" ;;
esac
