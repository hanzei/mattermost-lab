# Elasticsearch with analysis-icu, which Mattermost's post index needs.
# ./lab passes the version from lab.env.
ARG VERSION
FROM docker.elastic.co/elasticsearch/elasticsearch:${VERSION}
RUN bin/elasticsearch-plugin install --batch analysis-icu
