from functools import lru_cache
import os
from pathlib import Path
from typing import Optional

from pydantic_settings import BaseSettings, SettingsConfigDict


_BACKEND_ENV = str(Path(__file__).resolve().parent.parent / ".env")


DEFAULT_JWT_SECRET = "genie-dev-secret-key-change-in-production"


class Settings(BaseSettings):
    """Application settings loaded from .env file."""

    # API Keys
    GEMINI_API_KEY_1: str = ""
    GEMINI_API_KEY_2: str = ""
    GROQ_API_KEY: str = ""
    GROQ_WHISPER_MODEL: str = "whisper-large-v3-turbo"
    TAVILY_API_KEY: str = ""
    OPENROUTER_API_KEY: str = ""
    HUGGINGFACE_API_KEY: str = ""
    GITHUB_API_KEY: str = ""
    MISTRAL_API_KEY: str = ""
    SUPPORT_ADMIN_EMAILS: str = ""
    
    @property
    def gemini_keys(self) -> list[str]:
        """Returns the list of configured Gemini keys."""
        return [k for k in [self.GEMINI_API_KEY_1, self.GEMINI_API_KEY_2] if k]
    
    # Google Auth & Firebase Admin
    GOOGLE_CLIENT_ID: Optional[str] = None
    GOOGLE_CLIENT_ID_WEB: Optional[str] = None
    FIREBASE_SERVICE_ACCOUNT_PATH: str = ""

    # Database & Memory
    MONGO_URI: str = "mongodb://localhost:27017"
    DB_NAME: str = "ai_code_assistant"
    REDIS_URL: Optional[str] = None
    CHROMADB_URL: Optional[str] = None
    
    # Runtime environment
    ENVIRONMENT: str = "development"

    # Local/Offline AI & Observability (100% Free & Offline)
    LOCAL_LLM_ENABLED: bool = True
    LOCAL_LLM_BASE_URL: str = "http://127.0.0.1:8080/v1"
    LOCAL_LLM_MODEL: str = ""
    LOCAL_LLM_API_KEY: str = "local-no-key"
    LOCAL_LLM_HEALTH_TIMEOUT_MS: int = 500
    LOCAL_LLM_TTFT_TIMEOUT_S: float = 3.0
    LOCAL_LLM_MAX_TOKENS: int = 512
    LOCAL_LLM_CONTEXT_LIMIT: int = 2048
    LOCAL_ROUTER_TOKEN_THRESHOLD: int = 1500
    OLLAMA_BASE_URL: str = "http://localhost:11434"
    OLLAMA_MODEL: str = "qwen2.5-coder:7b"
    PHOENIX_ENABLED: bool = False
    PHOENIX_COLLECTOR_ENDPOINT: str = "http://localhost:6006/v1/traces"

    # Optional ngrok Tunneling
    NGROK_AUTH_TOKEN: str = ""
    NGROK_DOMAIN: str = ""

    # AI Config
    GEMINI_MODEL: str = "gemini-2.5-flash"
    LLM_LOG: bool = True
    CACHE_ENABLED: bool = True
    SEMANTIC_CACHE_SIMILARITY_THRESHOLD: float = 0.95
    CACHE_TTL_SECONDS: int = 86400
    ALLOWED_ORIGINS: str = "http://localhost,http://localhost:8000,http://127.0.0.1:8000"

    # Risky operational capabilities are opt-in and must stay disabled in production.
    ENABLE_HOTPATCH: bool = False
    HOTPATCH_WORKSPACE: str = "."
    ALLOW_NATIVE_CODE_EXECUTION: bool = False
    ALLOW_EXECUTION_AUTO_INSTALL: bool = False
    ALLOW_REMOTE_PISTON_FALLBACK: bool = False
    
    # Paths (Safe defaults that work in any environment)
    ARTIFACTS_PATH: str = "data/artifacts"
    UPLOAD_PATH: str = "data/uploads"
    EXECUTION_TIMEOUT: float = 10.0

    # Optional S3 / Cloudflare R2 object storage for uploads (empty = local disk)
    S3_BUCKET: str = ""
    S3_ENDPOINT_URL: str = ""
    S3_ACCESS_KEY_ID: str = ""
    S3_SECRET_ACCESS_KEY: str = ""
    S3_REGION: str = "auto"

    # Plan & Build configurable safety limits
    PLAN_MAX_STEPS: int = 10
    PLAN_MAX_FILE_BYTES: int = 200_000
    PLAN_MAX_RUN_SECONDS: float = 180.0
    PLAN_MAX_TOKENS: int = 60_000
    PLAN_MAX_ATTEMPTS: int = 3
    
    # Auth Settings (default is allowed only for local development)
    JWT_SECRET: str = DEFAULT_JWT_SECRET
    JWT_ALGORITHM: str = "HS256"
    ACCESS_TOKEN_EXPIRE_MINUTES: int = 60 * 24 * 7
    SESSION_TTL_DAYS: int = 30

    # Optional SMTP settings for 2FA email OTP delivery (stdlib smtplib)
    SMTP_HOST: str = ""
    SMTP_PORT: int = 587
    SMTP_USERNAME: str = ""
    SMTP_PASSWORD: str = ""
    SMTP_FROM_EMAIL: str = ""
    SMTP_USE_TLS: bool = True

    # Rate Limiting Settings
    RATE_LIMIT_FREE: int = 20
    RATE_LIMIT_PREMIUM: int = 200
    RATE_LIMIT_WINDOW_SECONDS: int = 3600

    # Pydantic Config: Allow extra fields in .env without crashing
    model_config = SettingsConfigDict(
        env_file=(_BACKEND_ENV, ".env"),
        extra="ignore", 
        env_file_encoding="utf-8"
    )

    @property
    def is_production(self) -> bool:
        """True when running in a deployed production-like environment."""
        env = (self.ENVIRONMENT or os.getenv("RAILWAY_ENVIRONMENT", "")).lower()
        return env in {"prod", "production"} or bool(os.getenv("RAILWAY_ENVIRONMENT"))

    @property
    def allowed_origins(self) -> list[str]:
        """Parse comma-separated CORS origins, dropping blanks."""
        return [origin.strip().rstrip("/") for origin in self.ALLOWED_ORIGINS.split(",") if origin.strip()]

    def validate_production_safety(self) -> None:
        """Fail fast when production is configured with unsafe development defaults."""
        if not self.is_production:
            return

        if (
            self.JWT_SECRET == DEFAULT_JWT_SECRET
            or len(self.JWT_SECRET) < 32
            or len(set(self.JWT_SECRET)) < 8
        ):
            raise RuntimeError(
                "JWT_SECRET must be replaced with a strong secret before running in production."
            )

        if "*" in self.allowed_origins:
            raise RuntimeError(
                "ALLOWED_ORIGINS cannot be '*' when credentials are enabled in production."
            )

        if "localhost" in self.MONGO_URI or "127.0.0.1" in self.MONGO_URI:
            raise RuntimeError(
                "MONGO_URI must point to a production database before running in production."
            )

        if self.ENABLE_HOTPATCH:
            raise RuntimeError("ENABLE_HOTPATCH must stay disabled in production.")

        if self.ALLOW_NATIVE_CODE_EXECUTION:
            raise RuntimeError("ALLOW_NATIVE_CODE_EXECUTION must stay disabled in production.")

        if self.ALLOW_EXECUTION_AUTO_INSTALL:
            raise RuntimeError("ALLOW_EXECUTION_AUTO_INSTALL must stay disabled in production.")

        if not os.environ.get("GENIE_AES_KEY"):
            raise RuntimeError("GENIE_AES_KEY must be set in production to avoid data loss on restart.")


@lru_cache()
def get_settings() -> Settings:
    """Cached settings singleton."""
    return Settings()
