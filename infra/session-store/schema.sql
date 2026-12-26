-- Install once as the owner of a dedicated session database, NOT in Supabase.
-- The runtime login is separately provisioned, never a superuser or schema owner.
BEGIN;
CREATE ROLE thinkframe_session_client NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE SCHEMA thinkframe_sessions;
REVOKE ALL ON SCHEMA thinkframe_sessions FROM PUBLIC;
CREATE TABLE thinkframe_sessions.meta (
    namespace text PRIMARY KEY CHECK (namespace ~ '^[0-9a-f]{64}$'),
    payload bytea NOT NULL CHECK (octet_length(payload) BETWEEN 28 AND 49180)
);
CREATE TABLE thinkframe_sessions.records (
    namespace text NOT NULL REFERENCES thinkframe_sessions.meta(namespace),
    kind text NOT NULL CHECK (kind IN ('session','flow')),
    identifier text NOT NULL CHECK (identifier ~ '^[A-Za-z0-9_-]{43}$'),
    expires timestamptz NOT NULL,
    payload bytea NOT NULL CHECK (octet_length(payload) BETWEEN 28 AND 49180),
    PRIMARY KEY(namespace,kind,identifier)
);
CREATE INDEX session_record_expiry ON thinkframe_sessions.records(namespace,kind,expires);
CREATE TABLE thinkframe_sessions.leases (
    namespace text NOT NULL REFERENCES thinkframe_sessions.meta(namespace),
    identifier text NOT NULL CHECK (identifier ~ '^[A-Za-z0-9_-]{43}$'),
    token text NOT NULL CHECK (token ~ '^[A-Za-z0-9_-]{43}$'),
    expires timestamptz NOT NULL,
    PRIMARY KEY(namespace,identifier)
);
CREATE INDEX session_lease_expiry ON thinkframe_sessions.leases(namespace,expires);
REVOKE ALL ON ALL TABLES IN SCHEMA thinkframe_sessions FROM PUBLIC;
GRANT USAGE ON SCHEMA thinkframe_sessions TO thinkframe_session_client;
GRANT SELECT, INSERT, UPDATE ON thinkframe_sessions.meta TO thinkframe_session_client;
GRANT SELECT, INSERT, DELETE, UPDATE ON thinkframe_sessions.records, thinkframe_sessions.leases TO thinkframe_session_client;
COMMIT;
