# 0009 — Frontend em repositório próprio

- **Status:** aceita (2026-12-19). Altera em parte a [0001](0001-monorepo.md)

## Contexto
A [0001](0001-monorepo.md) colocou tudo em um repositório, com regras para permitir a separação depois. O frontend é o componente mais independente: usa outra stack, só depende dos contratos HTTP e não compartilha arquivos com os serviços.

## Decisão
- Mover o frontend para [soat-fiap-hackathon-frontend](https://github.com/arodri19/soat-fiap-hackathon-frontend), com as mesmas regras: `main` ⇒ `homologacao` ⇒ `feat/*`, PR obrigatório e check `ci-ok`.
- O `docker-compose.yml` daqui usa a imagem publicada `ghcr.io/arodri19/soat-fiap-hackathon-frontend:latest`, e o `make up` continua sendo o único comando para subir o sistema.
- Serviços, infraestrutura e contratos continuam juntos neste repositório.

## Alternativas
- **Separar também a infraestrutura:** os testes de integração dos serviços leem `infra/rabbitmq/definitions.json`, e uma fila nova exigiria PRs coordenados em dois repositórios.
- **Submódulo git:** mantém o build local, mas complica o clone e a atualização.

## Consequências
- O frontend tem histórico, pipeline e versão próprios.
- Uma mudança de contrato HTTP que afete a tela passa a exigir um PR em cada repositório. O backend deve continuar aceitando o formato antigo até o frontend ser publicado.
- O CI do frontend sobe esta stack com a imagem do próprio commit, para manter o teste do sistema completo.
- A imagem já baixada não se atualiza sozinha: é preciso rodar `make update-frontend`.
