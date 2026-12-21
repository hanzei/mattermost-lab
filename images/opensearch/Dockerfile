# OpenSearch with analysis-icu, which Mattermost's post index needs, and a log
# file next to the console log for the lab's log collector. ./lab passes the
# version from lab.env.
ARG VERSION
FROM opensearchproject/opensearch:${VERSION}
RUN bin/opensearch-plugin install --batch analysis-icu
COPY log4j2-file.properties /tmp/
RUN cat /tmp/log4j2-file.properties >> config/log4j2.properties
