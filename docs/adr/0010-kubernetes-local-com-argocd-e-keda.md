# 0010 — Kubernetes local com ArgoCD e KEDA

- **Status:** aceita (2026-12-19)

## Contexto
O Docker Compose já atende ao projeto, mas a escala do worker (`make scale`) e o deploy (`make up`) são manuais. O ambiente de execução é local, sem nuvem.

## Decisão
- Manter o Docker Compose como caminho principal e oferecer o Kubernetes como opção (`make k8s-up`), nas mesmas portas.
- **Kind** cria o cluster em um container, com versão fixada.
- **ArgoCD** aplica os manifests de [infra/k8s/app](../../infra/k8s/app) a partir da `main` e corrige qualquer diferença entre o cluster e o git.
- **ArgoCD Image Updater** acompanha a tag `:latest` no GHCR e atualiza a aplicação com o digest novo.
- **KEDA** define as réplicas do worker pelo tamanho da fila: uma para cada 5 vídeos, de 1 a 6.
- **Kustomize** gera os ConfigMaps a partir dos mesmos arquivos de configuração que o Compose monta.

## Alternativas
- **Runner self-hosted do GitHub Actions:** em repositório público, um PR de terceiros poderia executar código na máquina.
- **CD gravar a tag nova no git:** exigiria push do robô na `main`, que só aceita PR.
- **HPA por CPU:** reage ao uso do processador, não à fila. O tamanho da fila mostra o trabalho pendente antes de a CPU subir.
- **Helm para a aplicação:** templates só compensariam com vários ambientes.

## Consequências
- O ArgoCD consulta o git e o registry de dentro do cluster. Nada externo precisa acessar a máquina.
- O digest em uso fica no cluster, não no git. Recriar o cluster sempre sobe o `:latest` atual.
- As credenciais locais estão no git, como no Compose. A chave do JWT não está: o `make k8s-up` cria o Secret. Em produção, as demais também viriam de um cofre (ex.: External Secrets).
- Bancos, fila e storage têm uma réplica cada. Serve para demonstração, não para alta disponibilidade.
- As imagens dos serviços são só amd64, então o cluster também é.
