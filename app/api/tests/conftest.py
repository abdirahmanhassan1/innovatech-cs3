"""Shared test fixtures: a local signing key that plays the role of Cognito, a fake workflow client,
and (for integration tests) a real PostgreSQL database from DATABASE_URL."""
import os
import time

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa
from fastapi.testclient import TestClient

from hr_api.auth import TokenVerifier
from hr_api.config import Settings
from hr_api.db import Database
from hr_api.main import create_app

ISSUER = "https://cognito-idp.eu-central-1.amazonaws.com/eu-central-1_TEST"
CLIENT_ID = "test-client"
KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)


def make_token(email="hr@innovatech.com", groups=("hr-staff",), token_use="id", audience=CLIENT_ID,
               issuer=ISSUER, expires_in=600, key=KEY):
    now = int(time.time())
    claims = {"email": email, "name": email.split("@")[0], "cognito:groups": list(groups), "token_use": token_use,
              "aud": audience, "iss": issuer, "iat": now, "exp": now + expires_in}
    return jwt.encode(claims, key, algorithm="RS256")


def auth(**kwargs):
    return {"Authorization": f"Bearer {make_token(**kwargs)}"}


@pytest.fixture
def verifier():
    return TokenVerifier(ISSUER, CLIENT_ID, lambda token: KEY.public_key())


class FakeWorkflows:
    """Stands in for Step Functions: records started executions and returns a configurable result."""

    def __init__(self):
        self.started = []
        self.results = {}

    def start(self, kind, employee):
        arn = f"arn:aws:states:eu-central-1:000000000000:execution:innovatech-cs3-{kind}:{kind}-{employee['id']}"
        self.started.append((kind, employee["email"], arn))
        self.results[arn] = ("RUNNING", {})
        return arn

    def result(self, arn):
        return self.results[arn]


@pytest.fixture
def workflows():
    return FakeWorkflows()


@pytest.fixture
def settings():
    return Settings(aws_region="eu-central-1", cognito_user_pool_id="eu-central-1_TEST", cognito_client_id=CLIENT_ID,
                    onboarding_sfn_arn="on", offboarding_sfn_arn="off",
                    database_url=os.environ.get("DATABASE_URL", ""))


@pytest.fixture
def client(settings, workflows, verifier):
    if not settings.database_url:
        pytest.skip("integration test: set DATABASE_URL to a PostgreSQL database")
    db = Database(settings)
    db.init_schema()
    with db.connection() as conn:
        conn.execute("TRUNCATE audit_log, employees RESTART IDENTITY CASCADE")
    with TestClient(create_app(settings, db, workflows, verifier)) as c:
        yield c
