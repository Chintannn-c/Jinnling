import argparse
import os
from pathlib import Path
from urllib.parse import urlparse

from dotenv import load_dotenv
from pyngrok import ngrok


def start_tunnel(with_local_llm: bool = False) -> None:
    backend_env = Path(__file__).resolve().parent / ".env"
    if backend_env.exists():
        load_dotenv(backend_env)
    else:
        load_dotenv()

    auth_token = os.getenv("NGROK_AUTH_TOKEN", "").strip()
    if auth_token:
        ngrok.set_auth_token(auth_token)
        print("[INFO] NGROK_AUTH_TOKEN loaded.")
    else:
        print("[WARN] NGROK_AUTH_TOKEN not set; using default ngrok CLI config.")

    domain = os.getenv("NGROK_DOMAIN", "").strip() or None
    backend_tunnel = ngrok.connect(8000, proto="http", domain=domain)
    public_url = backend_tunnel.public_url

    print("\n" + "=" * 60)
    print("NGROK BACKEND TUNNEL IS LIVE")
    print(f"Backend HTTPS : {public_url}")
    print(f"WebSocket     : {public_url.replace('https://', 'wss://').replace('http://', 'ws://')}/ws/{{user_id}}")
    print(f"Flutter cmd   : flutter run -d R5CT20YLPQA --dart-define=BASE_URL={public_url}")

    if with_local_llm:
        local_url = os.getenv("LOCAL_LLM_BASE_URL", "http://127.0.0.1:8080/v1")
        local_port = urlparse(local_url).port or 8080
        llm_tunnel = ngrok.connect(local_port, proto="http")
        print(f"Local LLM URL : {llm_tunnel.public_url}/v1  (-> :{local_port})")

    print("=" * 60 + "\n")
    print("Press Ctrl+C to close the tunnel(s).\n")

    try:
        ngrok.get_ngrok_process().proc.wait()
    except KeyboardInterrupt:
        print("\nClosing ngrok tunnel(s)...")
        ngrok.kill()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Start free ngrok tunnel(s) for Code Genie.")
    parser.add_argument(
        "--with-local-llm",
        action="store_true",
        help="Also tunnel LOCAL_LLM_BASE_URL port for remote backend access.",
    )
    args = parser.parse_args()
    start_tunnel(with_local_llm=args.with_local_llm)
