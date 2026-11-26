# mattermost-load-test-ng's agent, built from a pinned release for the host's
# own architecture. There is no published image, and the release binaries are
# amd64 only.
FROM docker.io/library/golang:1.27.4-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280 AS build
# v1.33.0
ARG LOADTEST_COMMIT=568b1af6c451bdd2539315e9e7c4b68ade4adfb0
WORKDIR /src
RUN wget -qO- "https://codeload.github.com/mattermost/mattermost-load-test-ng/tar.gz/${LOADTEST_COMMIT}" \
      | tar -xz --strip-components=1
RUN CGO_ENABLED=0 go build -trimpath -o /ltagent ./cmd/ltagent

FROM docker.io/library/alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f
COPY --from=build /ltagent /usr/local/bin/ltagent
ENTRYPOINT ["ltagent"]
# 10 users at a steady rate, for as long as the container runs (ten years).
# `init` instead creates the teams and channels the users work in.
CMD ["-c", "/etc/loadtest/config.json", "--controller-config", "/etc/loadtest/simulcontroller.json", "-n", "10", "-r", "1.0", "-d", "315360000"]
