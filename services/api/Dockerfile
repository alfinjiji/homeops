# Multi-stage build. Build context is the REPO ROOT (see infra compose):
#   docker build -f services/api/Dockerfile .
FROM dart:stable AS build
WORKDIR /app
COPY packages/homeops_shared /app/packages/homeops_shared
COPY services/api/pubspec.yaml services/api/pubspec.lock* /app/services/api/
WORKDIR /app/services/api
RUN dart pub get
COPY services/api /app/services/api
RUN dart pub get --offline && dart compile exe bin/server.dart -o /usr/local/bin/homeops-api \
    && dart compile exe bin/bootstrap_admin.dart -o /usr/local/bin/homeops-bootstrap \
    && dart compile exe bin/reset_password.dart -o /usr/local/bin/homeops-reset-password \
    && dart compile exe bin/agent.dart -o /usr/local/bin/homeops-agent

FROM debian:stable-slim
RUN apt-get update && apt-get install -y --no-install-recommends wget ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --create-home homeops \
    && mkdir -p /data/receipts /data/media && chown -R homeops /data
COPY --from=build /usr/local/bin/homeops-api /usr/local/bin/homeops-bootstrap /usr/local/bin/homeops-reset-password /usr/local/bin/homeops-agent /usr/local/bin/
COPY --from=build /app/services/api/migrations /app/services/api/migrations
USER homeops
EXPOSE 8080
CMD ["/usr/local/bin/homeops-api"]
