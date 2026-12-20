# syntax=docker/dockerfile:1.7

# Base images are pinned by digest (docs/adr/0003-container-image.md)

############################
# Stage 1: build
############################
FROM eclipse-temurin:17-jdk-alpine@sha256:c4ca466f9ff25bdb4d28ff87199655c027d37b00226469e61d53f5fa11aae873 AS build
WORKDIR /workspace

# Dependencies first: cached until the pom or wrapper changes
COPY .mvn/ .mvn/
COPY mvnw pom.xml ./
RUN --mount=type=cache,target=/root/.m2 ./mvnw -B -ntp -q dependency:go-offline

COPY src/ src/
# Tests run before the build (they need Docker for Testcontainers)
RUN --mount=type=cache,target=/root/.m2 ./mvnw -B -ntp -q -DskipTests package \
 && java -Djarmode=tools -jar target/*.jar extract --layers --launcher --destination /extract

############################
# Stage 2: runtime
############################
FROM eclipse-temurin:17-jre-alpine@sha256:2b4113ae80e31f103b284dd3bc3e008add670cf8555417b5b289fa1128f2f0a3 AS runtime

ARG VERSION=dev
ARG REVISION=unknown
LABEL org.opencontainers.image.title="releaseops-app" \
      org.opencontainers.image.description="Crewmeister challenge user API (Spring Boot)" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}"

# Fixed unprivileged uid so Kubernetes runAsNonRoot can verify it
RUN addgroup -g 10001 -S app && adduser -u 10001 -S -G app -H -h /app -s /sbin/nologin app
WORKDIR /app

# Least-changing layers first; source edits rebuild only the small layer
COPY --from=build --chown=10001:10001 /extract/dependencies/ ./
COPY --from=build --chown=10001:10001 /extract/spring-boot-loader/ ./
COPY --from=build --chown=10001:10001 /extract/snapshot-dependencies/ ./
COPY --from=build --chown=10001:10001 /extract/application/ ./

USER 10001:10001
EXPOSE 8080

# - MaxRAMPercentage: size the heap from the container limit
# - ExitOnOutOfMemoryError: die and let Kubernetes restart
# - exec form: java is PID 1, so SIGTERM reaches graceful shutdown
ENV TZ=UTC
ENTRYPOINT ["java", \
  "-XX:MaxRAMPercentage=70.0", \
  "-XX:+ExitOnOutOfMemoryError", \
  "-Djava.security.egd=file:/dev/urandom", \
  "org.springframework.boot.loader.launch.JarLauncher"]

# For docker run; Kubernetes ignores HEALTHCHECK and uses its own probes
HEALTHCHECK --interval=15s --timeout=3s --start-period=60s --retries=3 \
  CMD wget -q -O /dev/null "http://127.0.0.1:${MANAGEMENT_SERVER_PORT:-8080}/actuator/health/readiness" || exit 1
