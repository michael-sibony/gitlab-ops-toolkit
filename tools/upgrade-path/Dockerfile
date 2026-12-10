# Image de l'outil, pour l'utiliser sans installer Python :
#   docker build -t gitlab-upgrade-path tools/upgrade-path
#   docker run --rm gitlab-upgrade-path 17.2.4 19.6.3
FROM python:3.14.11-alpine3.25 AS build
WORKDIR /src
COPY pyproject.toml README.md ./
COPY src ./src
RUN pip install --no-cache-dir --root-user-action=ignore --prefix=/install .

FROM python:3.14.11-alpine3.25
LABEL org.opencontainers.image.title="gitlab-upgrade-path" \
      org.opencontainers.image.description="Chemin de montée de version GitLab (arrêts obligatoires)" \
      org.opencontainers.image.source="https://github.com/michael-sibony/gitlab-ops-toolkit" \
      org.opencontainers.image.licenses="MIT"
COPY --from=build /install /usr/local
RUN adduser -D -H -u 10001 outil
USER 10001
HEALTHCHECK NONE
ENTRYPOINT ["gitlab-upgrade-path"]
CMD ["--help"]
