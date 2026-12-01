"""Configuration from environment variables. No secrets are passed this way: the database password is read
from AWS Secrets Manager at runtime (or from DATABASE_URL for local tests)."""
import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Settings:
    aws_region: str
    cognito_user_pool_id: str
    cognito_client_id: str
    onboarding_sfn_arn: str
    offboarding_sfn_arn: str
    database_url: str = ""
    db_host: str = ""
    db_name: str = "hr"
    db_secret_arn: str = ""

    @staticmethod
    def from_env() -> "Settings":
        e = os.environ
        return Settings(
            aws_region=e["AWS_REGION"],
            cognito_user_pool_id=e["COGNITO_USER_POOL_ID"],
            cognito_client_id=e["COGNITO_CLIENT_ID"],
            onboarding_sfn_arn=e["ONBOARDING_SFN_ARN"],
            offboarding_sfn_arn=e["OFFBOARDING_SFN_ARN"],
            database_url=e.get("DATABASE_URL", ""),
            db_host=e.get("DB_HOST", ""),
            db_name=e.get("DB_NAME", "hr"),
            db_secret_arn=e.get("DB_SECRET_ARN", ""),
        )
