"""Start an explicitly enabled first build using the Terraform caller's AWS CLI."""
import os
import subprocess


def main():
    cli = ["aws", "--region", os.environ["PROJECT_REGION"], "--output", "text"]
    account = subprocess.check_output(cli + ["sts", "get-caller-identity", "--query", "Account"], text=True)
    if account.strip() != os.environ["PROJECT_ACCOUNT"]:
        raise SystemExit("AWS CLI account does not match the CodeBuild project account")
    subprocess.run(cli + ["codebuild", "start-build", "--project-name", os.environ["PROJECT_NAME"],
                          "--query", "build.id"], check=True)


if __name__ == "__main__":
    main()
