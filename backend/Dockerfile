# Build only from the reviewed backend source and Maven Wrapper.
ARG JDK_IMAGE=eclipse-temurin:25-jdk-noble
ARG JRE_IMAGE=eclipse-temurin:25-jre-noble
FROM ${JDK_IMAGE} AS build
WORKDIR /workspace
COPY pom.xml ./
COPY .mvn/ .mvn/
COPY --chmod=0755 mvnw ./
COPY src/main/ src/main/
RUN --mount=type=cache,target=/root/.m2 ./mvnw -B -ntp -Dmaven.test.skip=true package

FROM ${JRE_IMAGE} AS runtime
# The HTTP/TLS diagnostics support health checks and private scanner verification.
# Headless Java report/image generation needs fonts in the Linux runtime.
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl openssl fontconfig fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 epms \
    && useradd --uid 10001 --gid 10001 --no-create-home --home-dir /tmp --shell /usr/sbin/nologin epms
WORKDIR /opt/epms
COPY --from=build /workspace/target/epms-0.0.1-SNAPSHOT.jar /opt/epms/app.jar
USER 10001:10001
EXPOSE 8080
HEALTHCHECK --interval=10s --timeout=5s --start-period=90s --retries=18 \
    CMD ["curl", "-fsS", "http://127.0.0.1:8081/actuator/health"]
ENTRYPOINT ["java", "-Djava.awt.headless=true", "-Duser.home=/tmp", "-Depms.clamav.host=scanner-tls", "-Depms.clamav.certificate=/run/epms/server.crt", "-jar", "/opt/epms/app.jar"]
