"""Integration tests: the API together with a real PostgreSQL database. Step Functions is replaced by a fake."""
from .conftest import auth

NEW = {"name": "Sara Jansen", "email": "Sara.Jansen@innovatech.com", "department": "HR", "role": "hr-staff"}


def onboard(client, body=NEW):
    return client.post("/api/employees", json=body, headers=auth())


def test_onboarding_stores_employee_and_starts_workflow(client, workflows):
    resp = onboard(client)
    assert resp.status_code == 201
    emp = resp.json()
    assert emp["status"] == "onboarding"
    assert emp["email"] == "sara.jansen@innovatech.com"  # stored in lower case
    assert workflows.started == [("onboarding", "sara.jansen@innovatech.com", emp["execution_arn"])]


def test_status_becomes_active_when_workflow_succeeds(client, workflows):
    emp = onboard(client).json()
    workflows.results[emp["execution_arn"]] = ("SUCCEEDED", {"instance_id": "i-0123456789abcdef0"})
    got = client.get(f"/api/employees/{emp['id']}", headers=auth()).json()
    assert got["status"] == "active"
    assert got["workplace_instance_id"] == "i-0123456789abcdef0"


def test_status_becomes_failed_when_workflow_fails(client, workflows):
    emp = onboard(client).json()
    workflows.results[emp["execution_arn"]] = ("FAILED", {})
    assert client.get(f"/api/employees/{emp['id']}", headers=auth()).json()["status"] == "failed"


def test_duplicate_email_is_rejected(client):
    onboard(client)
    assert onboard(client).status_code == 409


def test_invalid_role_is_rejected(client):
    assert onboard(client, {**NEW, "role": "it-admin"}).status_code == 422


def test_only_hr_can_onboard(client):
    resp = client.post("/api/employees", json=NEW, headers=auth(groups=["developer"]))
    assert resp.status_code == 403


def test_it_admin_can_read_but_not_onboard(client):
    assert client.get("/api/employees", headers=auth(groups=["it-admin"])).status_code == 200
    assert client.post("/api/employees", json=NEW, headers=auth(groups=["it-admin"])).status_code == 403


def test_offboarding_only_for_active_employees(client, workflows):
    emp = onboard(client).json()
    assert client.post(f"/api/employees/{emp['id']}/offboard", headers=auth()).status_code == 409  # still onboarding
    workflows.results[emp["execution_arn"]] = ("SUCCEEDED", {"instance_id": "i-1"})
    client.get(f"/api/employees/{emp['id']}", headers=auth())
    resp = client.post(f"/api/employees/{emp['id']}/offboard", headers=auth())
    assert resp.status_code == 200
    assert resp.json()["status"] == "offboarding"
    workflows.results[resp.json()["execution_arn"]] = ("SUCCEEDED", {"terminated": ["i-1"]})
    assert client.get(f"/api/employees/{emp['id']}", headers=auth()).json()["status"] == "offboarded"


def test_every_action_is_in_the_audit_log(client, workflows):
    emp = onboard(client).json()
    workflows.results[emp["execution_arn"]] = ("SUCCEEDED", {"instance_id": "i-1"})
    client.get("/api/employees", headers=auth())
    actions = [e["action"] for e in client.get("/api/audit", headers=auth()).json()]
    assert actions == ["onboarding-succeeded", "onboarding-started"]


def test_me_shows_own_record(client):
    onboard(client)
    me = client.get("/api/me", headers=auth(email="sara.jansen@innovatech.com", groups=["hr-staff"])).json()
    assert me["employee"]["name"] == "Sara Jansen"
    assert me["groups"] == ["hr-staff"]


def test_health_needs_no_token(client):
    assert client.get("/api/health").json() == {"status": "ok"}
    assert client.get("/api/ready").json() == {"status": "ready"}
