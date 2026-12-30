"""Start the pinned release with the same idempotency token as the tag webhook."""
import hashlib
import os
import subprocess


def main():
    cli = ["aws", "--region", os.environ["PIPELINE_REGION"], "--output", "text"]
    account = subprocess.check_output(cli + ["sts", "get-caller-identity", "--query", "Account"], text=True)
    if account.strip() != os.environ["PIPELINE_ACCOUNT"]:
        raise SystemExit("AWS CLI account does not match the pipeline account")
    name = os.environ["PIPELINE_NAME"]
    version = os.environ["RELEASE_VERSION"]
    commit = os.environ["RELEASE_COMMIT"]
    token = hashlib.sha256(f"{name}:{version}:{commit}".encode()).hexdigest()
    subprocess.run(cli + [
        "codepipeline", "start-pipeline-execution", "--name", name,
        "--client-request-token", token,
        "--variables", f"name=ReleaseVersion,value={version}", f"name=ReleaseCommit,value={commit}",
        "--source-revisions", f"actionName=Source,revisionType=COMMIT_ID,revisionValue={commit}",
        "--query", "pipelineExecutionId",
    ], check=True)


if __name__ == "__main__":
    main()
