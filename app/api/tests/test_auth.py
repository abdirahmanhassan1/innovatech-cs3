"""Unit tests: token verification and role checks. No database or AWS needed."""
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa
from fastapi import Depends, FastAPI, HTTPException
from fastapi.testclient import TestClient

from hr_api.auth import User, require_groups

from .conftest import auth, make_token


def test_valid_token_gives_user_with_groups(verifier):
    user = verifier.verify(make_token(email="a@innovatech.com", groups=["hr-staff", "it-admin"]))
    assert user.email == "a@innovatech.com"
    assert user.groups == {"hr-staff", "it-admin"}


@pytest.mark.parametrize("bad", [
    {"expires_in": -10},                                   # expired
    {"audience": "another-app"},                           # token for a different app client
    {"issuer": "https://evil.example.com/pool"},           # token from a different identity provider
    {"token_use": "access"},                               # access token instead of ID token
    {"key": rsa.generate_private_key(public_exponent=65537, key_size=2048)},  # signed with an unknown key
])
def test_invalid_tokens_are_rejected(verifier, bad):
    with pytest.raises(HTTPException) as exc:
        verifier.verify(make_token(**bad))
    assert exc.value.status_code == 401


def rbac_app(verifier):
    app = FastAPI()
    app.state.verifier = verifier

    @app.get("/hr-only")
    def hr_only(user: User = Depends(require_groups("hr-staff"))):
        return {"ok": True}

    return TestClient(app)


def test_rbac_allows_member_of_group(verifier):
    assert rbac_app(verifier).get("/hr-only", headers=auth(groups=["hr-staff"])).status_code == 200


def test_rbac_forbids_other_roles(verifier):
    assert rbac_app(verifier).get("/hr-only", headers=auth(groups=["developer"])).status_code == 403


def test_missing_token_is_unauthorized(verifier):
    assert rbac_app(verifier).get("/hr-only").status_code == 401
