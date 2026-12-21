# Elasticsearch with analysis-icu, which Mattermost's post index needs.
ARG VERSION
FROM docker.elastic.co/elasticsearch/elasticsearch:${VERSION}
RUN bin/elasticsearch-plugin install --batch analysis-icu
