-- A read-only role for the Postgres exporter. The lab's database never leaves
-- the lab network, so the password is a fixed lab default.
CREATE ROLE monitoring WITH LOGIN PASSWORD 'monitoring';
GRANT pg_monitor TO monitoring;
