FROM maven:3.9-eclipse-temurin-17 AS MAVEN_BUILD
WORKDIR /build/
COPY pom.xml /build/
# Cache dependencies in their own layer so code changes don't re-download them
RUN mvn -B -q dependency:go-offline
COPY src /build/src/
RUN mvn -B package

FROM eclipse-temurin:17-jre-alpine
RUN addgroup boot && adduser -D -h /home/boot -s /bin/ash boot -G boot
USER boot
WORKDIR /home/boot
COPY --from=MAVEN_BUILD /build/target/gitops.jar /home/boot/gitops.jar
EXPOSE 8080
CMD ["java", "-jar", "/home/boot/gitops.jar"]
