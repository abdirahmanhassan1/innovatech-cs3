"""Starts the onboarding and offboarding workflows (AWS Step Functions) and reads their results."""
import json
import time


class WorkflowClient:
    def __init__(self, sfn_client, onboarding_arn: str, offboarding_arn: str):
        self._sfn = sfn_client
        self._arns = {"onboarding": onboarding_arn, "offboarding": offboarding_arn}

    def start(self, kind: str, employee: dict) -> str:
        payload = {
            "employee_id": employee["id"],
            "email": employee["email"],
            "name": employee["name"],
            "department": employee["department"],
            "role": employee["role"],
        }
        # The execution name makes each run easy to find in the console: <kind>-<employee id>-<timestamp>.
        resp = self._sfn.start_execution(
            stateMachineArn=self._arns[kind],
            name=f"{kind}-{employee['id']}-{int(time.time())}",
            input=json.dumps(payload),
        )
        return resp["executionArn"]

    def result(self, execution_arn: str):
        """Returns (status, output). Status is RUNNING, SUCCEEDED, FAILED, TIMED_OUT or ABORTED."""
        resp = self._sfn.describe_execution(executionArn=execution_arn)
        output = json.loads(resp["output"]) if resp.get("output") else {}
        return resp["status"], output
