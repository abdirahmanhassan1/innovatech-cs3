"""Authentication and role checks.

Every request must carry a Cognito ID token. The API verifies the signature (Cognito's public keys), the issuer,
the audience (this app client), the expiry and the token type. The user's roles come from the cognito:groups claim.
Nothing is trusted because of where a request comes from: that is the Zero Trust part.
"""
from dataclasses import dataclass, field

import jwt
from fastapi import Depends, HTTPException, Request, status


@dataclass(frozen=True)
class User:
    email: str
    name: str
    groups: frozenset = field(default_factory=frozenset)


class TokenVerifier:
    def __init__(self, issuer: str, audience: str, key_resolver):
        self.issuer = issuer
        self.audience = audience
        self._key_for = key_resolver  # returns the public key for a token

    @staticmethod
    def for_cognito(region: str, user_pool_id: str, client_id: str) -> "TokenVerifier":
        issuer = f"https://cognito-idp.{region}.amazonaws.com/{user_pool_id}"
        jwks = jwt.PyJWKClient(f"{issuer}/.well-known/jwks.json", cache_keys=True)
        return TokenVerifier(issuer, client_id, lambda token: jwks.get_signing_key_from_jwt(token).key)

    def verify(self, token: str) -> User:
        try:
            claims = jwt.decode(
                token, self._key_for(token), algorithms=["RS256"],
                audience=self.audience, issuer=self.issuer,
                options={"require": ["exp", "iat", "iss", "aud", "token_use"]},
            )
        except jwt.PyJWTError as exc:
            raise HTTPException(status.HTTP_401_UNAUTHORIZED, f"invalid token: {exc}") from exc
        if claims.get("token_use") != "id":
            raise HTTPException(status.HTTP_401_UNAUTHORIZED, "an ID token is required")
        return User(
            email=claims.get("email", ""),
            name=claims.get("name", claims.get("email", "")),
            groups=frozenset(claims.get("cognito:groups", [])),
        )


def current_user(request: Request) -> User:
    header = request.headers.get("authorization", "")
    if not header.lower().startswith("bearer "):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "missing bearer token")
    return request.app.state.verifier.verify(header[7:])


def require_groups(*allowed: str):
    """Dependency: the user must be in at least one of the allowed groups (RBAC)."""
    def check(user: User = Depends(current_user)) -> User:
        if not user.groups & set(allowed):
            raise HTTPException(status.HTTP_403_FORBIDDEN, f"requires one of: {', '.join(allowed)}")
        return user
    return check
