"""Innovatech HR portal API.

HR staff onboard and offboard employees here. The API stores the employee in PostgreSQL, starts the matching
Step Functions workflow, and updates the status when the workflow has finished.
"""
import json
import logging
import sys
from contextlib import asynccontextmanager
from typing import Literal

import psycopg
from fastapi import Depends, FastAPI, HTTPException, Request, status
from pydantic import BaseModel, EmailStr, Field

from .auth import TokenVerifier, User, current_user, require_groups
from .config import Settings
from .db import Database
from .workflows import WorkflowClient

# Structured JSON logs to stdout: Kubernetes collects them, and the log stack can parse them field by field.
logging.basicConfig(stream=sys.stdout, level=logging.INFO, format="%(message)s")
log = logging.getLogger("hr_api")

HR = "hr-staff"
IT = "it-admin"
PENDING = ("onboarding", "offboarding")


class EmployeeIn(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    email: EmailStr
    department: str = Field(min_length=1, max_length=64)
    role: Literal["developer", "sales", "hr-staff"]


def audit(conn, actor: str, action: str, employee_id=None, **details):
    conn.execute(
        "INSERT INTO audit_log (actor, action, employee_id, details) VALUES (%s, %s, %s, %s)",
        (actor, action, employee_id, json.dumps(details)),
    )
    log.info(json.dumps({"event": "audit", "actor": actor, "action": action, "employee_id": employee_id, **details}))


def reconcile(conn, workflows: WorkflowClient, row: dict) -> dict:
    """Updates an employee whose workflow is still marked as running, from the workflow's real result."""
    if row["status"] not in PENDING or not row["execution_arn"]:
        return row
    wf_status, output = workflows.result(row["execution_arn"])
    if wf_status == "RUNNING":
        return row
    if wf_status == "SUCCEEDED":
        new = "active" if row["status"] == "onboarding" else "offboarded"
        instance = output.get("instance_id", row["workplace_instance_id"])
    else:
        new, instance = "failed", row["workplace_instance_id"]
    updated = conn.execute(
        "UPDATE employees SET status = %s, workplace_instance_id = %s, updated_at = now() WHERE id = %s RETURNING *",
        (new, instance, row["id"]),
    ).fetchone()
    audit(conn, "workflow", f"{row['status']}-{wf_status.lower()}", row["id"], execution_arn=row["execution_arn"])
    return updated


def create_app(settings: Settings, db: Database, workflows: WorkflowClient, verifier: TokenVerifier) -> FastAPI:
    @asynccontextmanager
    async def lifespan(app):
        db.init_schema()  # creates the tables on first start; idempotent afterwards
        yield

    app = FastAPI(title="Innovatech HR portal API", version="1.0.0", docs_url="/api/docs",
                  openapi_url="/api/openapi.json", lifespan=lifespan)
    app.state.verifier = verifier

    @app.get("/api/health", tags=["operations"])
    def health():
        """Liveness: the process runs. Does not touch the database, so a database outage does not restart pods."""
        return {"status": "ok"}

    @app.get("/api/ready", tags=["operations"])
    def ready():
        """Readiness: the database is reachable. Kubernetes only sends traffic to pods that are ready."""
        try:
            with db.connection() as conn:
                conn.execute("SELECT 1")
        except psycopg.Error as exc:
            raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "database unavailable") from exc
        return {"status": "ready"}

    @app.get("/api/me", tags=["self-service"])
    def me(user: User = Depends(current_user)):
        """Any signed-in employee: own account, roles and employee record."""
        with db.connection() as conn:
            record = conn.execute("SELECT * FROM employees WHERE email = %s", (user.email,)).fetchone()
        return {"email": user.email, "name": user.name, "groups": sorted(user.groups), "employee": record}

    @app.get("/api/employees", tags=["employees"])
    def list_employees(user: User = Depends(require_groups(HR, IT))):
        with db.connection() as conn:
            rows = conn.execute("SELECT * FROM employees ORDER BY id DESC").fetchall()
            return [reconcile(conn, workflows, r) for r in rows]

    @app.get("/api/employees/{employee_id}", tags=["employees"])
    def get_employee(employee_id: int, user: User = Depends(require_groups(HR, IT))):
        with db.connection() as conn:
            row = conn.execute("SELECT * FROM employees WHERE id = %s", (employee_id,)).fetchone()
            if not row:
                raise HTTPException(status.HTTP_404_NOT_FOUND, "employee not found")
            return reconcile(conn, workflows, row)

    @app.post("/api/employees", status_code=status.HTTP_201_CREATED, tags=["employees"])
    def onboard(body: EmployeeIn, user: User = Depends(require_groups(HR))):
        """Onboarding: stores the employee and starts the onboarding workflow."""
        with db.connection() as conn:
            try:
                row = conn.execute(
                    "INSERT INTO employees (name, email, department, role) VALUES (%s, %s, %s, %s) RETURNING *",
                    (body.name, body.email.lower(), body.department, body.role),
                ).fetchone()
            except psycopg.errors.UniqueViolation as exc:
                raise HTTPException(status.HTTP_409_CONFLICT, "an employee with this email already exists") from exc
            arn = workflows.start("onboarding", row)
            row = conn.execute(
                "UPDATE employees SET execution_arn = %s WHERE id = %s RETURNING *", (arn, row["id"])
            ).fetchone()
            audit(conn, user.email, "onboarding-started", row["id"], role=body.role, execution_arn=arn)
            return row

    @app.post("/api/employees/{employee_id}/offboard", tags=["employees"])
    def offboard(employee_id: int, user: User = Depends(require_groups(HR))):
        """Offboarding: starts the offboarding workflow for an active (or failed) employee."""
        with db.connection() as conn:
            row = conn.execute("SELECT * FROM employees WHERE id = %s FOR UPDATE", (employee_id,)).fetchone()
            if not row:
                raise HTTPException(status.HTTP_404_NOT_FOUND, "employee not found")
            if row["status"] not in ("active", "failed"):
                raise HTTPException(status.HTTP_409_CONFLICT, f"cannot offboard an employee with status {row['status']}")
            arn = workflows.start("offboarding", row)
            row = conn.execute(
                "UPDATE employees SET status = 'offboarding', execution_arn = %s, updated_at = now() WHERE id = %s RETURNING *",
                (arn, employee_id),
            ).fetchone()
            audit(conn, user.email, "offboarding-started", employee_id, execution_arn=arn)
            return row

    @app.get("/api/audit", tags=["employees"])
    def audit_log(user: User = Depends(require_groups(HR, IT))):
        with db.connection() as conn:
            return conn.execute("SELECT * FROM audit_log ORDER BY id DESC LIMIT 50").fetchall()

    @app.middleware("http")
    async def access_log(request: Request, call_next):
        response = await call_next(request)
        if request.url.path not in ("/api/health", "/api/ready"):
            log.info(json.dumps({"event": "request", "method": request.method, "path": request.url.path,
                                 "status": response.status_code}))
        return response

    return app


def create_app_from_env() -> FastAPI:
    """Entry point for uvicorn --factory in the container."""
    import boto3

    settings = Settings.from_env()
    session = boto3.session.Session(region_name=settings.aws_region)
    db = Database(settings, session.client("secretsmanager"))
    workflows = WorkflowClient(session.client("stepfunctions"), settings.onboarding_sfn_arn, settings.offboarding_sfn_arn)
    verifier = TokenVerifier.for_cognito(settings.aws_region, settings.cognito_user_pool_id, settings.cognito_client_id)
    return create_app(settings, db, workflows, verifier)
