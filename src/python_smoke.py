"""Run inside the built image with stdin and no external network access."""
import os
import sys


def check_grpc(script):
    import subprocess
    import time

    from importlib.util import find_spec

    # Check the bare image before EKS injects the ADOT Python distribution.
    if find_spec("opentelemetry") is not None:
        raise RuntimeError("Remove bundled OpenTelemetry packages to avoid mixing them with ADOT")

    import grpc
    from google import protobuf
    from grpc_health.v1 import health_pb2, health_pb2_grpc

    # Match the runtime on the injected ADOT Python v0.22.0 path in EKS.
    if protobuf.__version__ != "6.33.5":
        raise RuntimeError(f"Revalidate ADOT compatibility for protobuf {protobuf.__version__}")
    env = dict(os.environ, PORT="8080",
               PRODUCT_CATALOG_SERVICE_ADDR="127.0.0.1:3550", SES_FROM_ADDRESS="")
    server = subprocess.Popen([sys.executable, script], env=env)
    try:
        with grpc.insecure_channel("127.0.0.1:8080") as channel:
            health = health_pb2_grpc.HealthStub(channel)
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                if server.poll() is not None:
                    raise RuntimeError(f"{script} exited with {server.returncode}")
                try:
                    response = health.Check(health_pb2.HealthCheckRequest(), timeout=1)
                except grpc.RpcError as error:
                    if error.code() not in (grpc.StatusCode.UNAVAILABLE, grpc.StatusCode.DEADLINE_EXCEEDED):
                        raise
                    time.sleep(0.25)
                    continue
                if response.status == health_pb2.HealthCheckResponse.SERVING:
                    return
                time.sleep(0.25)
            raise TimeoutError(f"{script} did not report SERVING")
    finally:
        server.terminate()
        try:
            server.wait(timeout=5)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()


if __name__ == "__main__":
    service = sys.argv[1]
    if service == "loadgenerator":
        import locustfile
    elif service == "shoppingassistantservice":
        from shoppingassistantservice import app
        if app.test_client().post("/", json={}).status_code != 400:
            raise RuntimeError("Unexpected response to empty request")
    else:
        check_grpc({"emailservice": "email_server.py",
                    "recommendationservice": "recommendation_server.py"}[service])
    print(f"{service} smoke test passed")
