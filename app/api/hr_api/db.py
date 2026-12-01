"""Database access: schema, connections and credentials.

RDS rotates the master password automatically. The credentials are therefore cached for a few minutes only, and
fetched again when a login fails, so a rotation never needs a restart of the API.
"""
import json
import time
from contextlib import contextmanager

import psycopg
from psycopg.conninfo import make_conninfo
from psycopg.rows import dict_row

SCHEMA = """
CREATE TABLE IF NOT EXISTS employees (
    id                    SERIAL PRIMARY KEY,
    name                  TEXT NOT NULL,
    email                 TEXT NOT NULL UNIQUE,
    department            TEXT NOT NULL,
    role                  TEXT NOT NULL,
    status                TEXT NOT NULL DEFAULT 'onboarding'
                          CHECK (status IN ('onboarding', 'active', 'offboarding', 'offboarded', 'failed')),
    workplace_instance_id TEXT,
    execution_arn         TEXT,
    created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS audit_log (
    id          BIGSERIAL PRIMARY KEY,
    at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    actor       TEXT NOT NULL,
    action      TEXT NOT NULL,
    employee_id INTEGER REFERENCES employees (id),
    details     JSONB NOT NULL DEFAULT '{}'::jsonb
);
"""

CACHE_SECONDS = 300


class Database:
    def __init__(self, settings, secrets_client=None):
        self.settings = settings
        self._secrets = secrets_client
        self._cached = None
        self._cached_at = 0.0

    def _conninfo(self, refresh: bool = False) -> str:
        s = self.settings
        if s.database_url:
            return s.database_url
        if refresh or self._cached is None or time.time() - self._cached_at > CACHE_SECONDS:
            secret = json.loads(self._secrets.get_secret_value(SecretId=s.db_secret_arn)["SecretString"])
            self._cached = make_conninfo(
                host=s.db_host, dbname=s.db_name, user=secret["username"], password=secret["password"],
                sslmode="require", connect_timeout=5,
            )
            self._cached_at = time.time()
        return self._cached

    def _connect(self):
        try:
            return psycopg.connect(self._conninfo(), row_factory=dict_row)
        except psycopg.OperationalError as exc:
            if "password authentication failed" not in str(exc):
                raise
            # The password was rotated since it was cached: fetch it again and retry once.
            return psycopg.connect(self._conninfo(refresh=True), row_factory=dict_row)

    @contextmanager
    def connection(self):
        conn = self._connect()
        try:
            with conn:  # commits on success, rolls back on an exception
                yield conn
        finally:
            conn.close()

    def init_schema(self):
        with self.connection() as conn:
            conn.execute(SCHEMA)
