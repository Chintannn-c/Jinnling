import argparse
import os
from urllib.parse import urlparse

from pyngrok import ngrok

from app.config import get_settings


def start_tunnel(with_local_llm: bool = False) -> None:
    settings = get_settings()

    auth_token = settings.NGROK_AUTH_TOKEN.strip()
    if auth_token:
        ngrok.set_auth_token(auth_token)
        print("[INFO] NGROK_AUTH_TOKEN loaded.")
    else:
        print("[WARN] NGROK_AUTH_TOKEN not set; using default ngrok CLI config.")

    port = int(os.getenv("PORT", "8000"))
    domain = settings.NGROK_DOMAIN.strip() or None
    backend_tunnel = ngrok.connect(port, proto="http", domain=domain)
    public_url = backend_tunnel.public_url

    print("\n" + "=" * 60)
    print("NGROK BACKEND TUNNEL IS LIVE")
    print(f"Backend HTTPS : {public_url}")
    print(f"WebSocket     : {public_url.replace('https://', 'wss://').replace('http://', 'ws://')}/ws/{{user_id}}")
    print(f"Flutter cmd   : flutter run --dart-define=BASE_URL={public_url}")

    if with_local_llm:
        local_url = settings.LOCAL_LLM_BASE_URL or "http://127.0.0.1:8080/v1"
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
    parser = argparse.ArgumentParser(description="Start free ngrok tunnel(s) for Jinnling.")
    parser.add_argument(
        "--with-local-llm",
        action="store_true",
        help="Also tunnel LOCAL_LLM_BASE_URL port for remote backend access.",
    )
    args = parser.parse_args()
    start_tunnel(with_local_llm=args.with_local_llm)
