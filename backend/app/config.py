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
    GROQ_API_KEY_2: str = ""
    GROQ_WHISPER_MODEL: str = "whisper-large-v3-turbo"
    TAVILY_API_KEY: str = ""
    OPENROUTER_API_KEY: str = ""
    OPENROUTER_API_KEY_1: str = ""
    OPENROUTER_API_KEY_2: str = ""
    SUPPORT_ADMIN_EMAILS: str = ""
    DEVELOPER_EMAILS: str = ""
    
    @property
    def gemini_keys(self) -> list[str]:
        """Returns the list of configured Gemini keys."""
        return [k for k in [self.GEMINI_API_KEY_1, self.GEMINI_API_KEY_2] if k]

    @property
    def groq_keys(self) -> list[str]:
        """Returns the deduplicated list of configured Groq keys."""
        return list(dict.fromkeys(k.strip() for k in (self.GROQ_API_KEY, self.GROQ_API_KEY_2) if k and k.strip()))

    @property
    def openrouter_key_1(self) -> str:
        """Accepts either OPENROUTER_API_KEY_1 or legacy OPENROUTER_API_KEY."""
        return (self.OPENROUTER_API_KEY_1 or self.OPENROUTER_API_KEY or "").strip()

    @property
    def openrouter_keys(self) -> list[str]:
        """Returns the deduplicated list of configured OpenRouter keys."""
        return list(dict.fromkeys(k.strip() for k in (self.openrouter_key_1, self.OPENROUTER_API_KEY_2) if k and k.strip()))
    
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

    # Local/Offline AI & Observability (100% Free & Offline, llama-server + Apache 2.0 model)
    LOCAL_LLM_ENABLED: bool = True
    LOCAL_LLM_BASE_URL: str = "http://127.0.0.1:8080/v1"
    LOCAL_LLM_MODEL: str = "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"
    LOCAL_LLM_API_KEY: str = "local-no-key"
    LOCAL_LLM_HEALTH_TIMEOUT_MS: int = 1500
    LOCAL_LLM_TTFT_TIMEOUT_S: float = 10.0
    LOCAL_LLM_MAX_TOKENS: int = 1024
    LOCAL_LLM_CONTEXT_LIMIT: int = 2048
    LOCAL_ROUTER_TOKEN_THRESHOLD: int = 1500
    PHOENIX_ENABLED: bool = False
    PHOENIX_COLLECTOR_ENDPOINT: str = "http://localhost:6006/v1/traces"

    # Optional ngrok Tunneling (dev only; auto-starts inside FastAPI lifespan when enabled)
    ENABLE_NGROK: bool = False
    NGROK_AUTH_TOKEN: str = ""
    NGROK_DOMAIN: str = ""

    # AI Config
    GEMINI_MODEL: str = "gemini-2.5-flash"
    GROQ_MODEL: str = "qwen/qwen3.8-27b"
    GROQ_MODEL_2: str = "openai/gpt-oss-120b"
    OPENROUTER_MODEL: str = ""
    OPENROUTER_MODEL_2: str = "google/gemma-4-31b-it:free"
    # Shared Jinnling Agent token limit per user (rolling window from first request)
    AGENT_WINDOW_TOKEN_LIMIT: int = 100_000
    AGENT_WINDOW_HOURS: float = 5.0
    AGENT_DEEP_MIN_TOKENS: int = 8_000
    AGENT_DEEP_TOKEN_MULTIPLIER: float = 3.0
    # Single source of truth for subscription plans (INR), model tiers, and cost weights.
    # Sized against Annual effective revenue at ~₹88/USD & 3:1 in:out ratio (>50% margin).
    PLAN_CATALOG: dict = {
        "free": {
            "id": "free",
            "name": "Free",
            "monthly_price_inr": 0,
            "annual_price_inr": 0,
            "limit_multiplier": 1,
            "monthly_weighted_limit": 1_000_000,
            "allowed_model_tiers": ["free"],
            "models_label": "Included Free models",
            "models": [
                "gemini-2.5-flash",
                "qwen/qwen3.8-27b",
                "google/gemma-4-31b-it:free",
            ],
        },
        "pro": {
            "id": "pro",
            "name": "Pro",
            "monthly_price_inr": 299,
            "annual_price_inr": 2990,
            "limit_multiplier": 1,
            "monthly_weighted_limit": 5_000_000,
            "allowed_model_tiers": ["free", "standard"],
            "models_label": "All Free models plus Standard models",
            "models": [
                "openai/gpt-oss-120b",
                "qwen/qwen3-coder-next",
                "deepseek/deepseek-chat",
                "mistralai/codestral-2508",
            ],
        },
        "max": {
            "id": "max",
            "name": "Max",
            "monthly_price_inr": 999,
            "annual_price_inr": 9990,
            "limit_multiplier": 2,
            "monthly_weighted_limit": 18_000_000,
            "allowed_model_tiers": ["free", "standard", "top-tier"],
            "models_label": "All Pro models plus Top-tier models",
            "models": [
                "openai/gpt-5-mini",
                "google/gemini-3-flash-preview",
                "google/gemini-3.8-flash",
            ],
        },
        "ultra": {
            "id": "ultra",
            "name": "Ultra",
            "monthly_price_inr": 2499,
            "annual_price_inr": 24990,
            "limit_multiplier": 20,
            "monthly_weighted_limit": 45_000_000,
            "allowed_model_tiers": ["free", "standard", "top-tier", "frontier"],
            "models_label": "All Max models plus Frontier models",
            "models": [
                "google/gemini-helium",
                "anthropic/claude-sonnet-5.6",
                "openai/gpt-6.3-astra",
            ],
        },
    }
    MODEL_DISPLAY_NAMES: dict = {
        "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf": "Qwen 2.5 Coder 1.5B (Local)",
        "gemini-2.5-flash": "Gemini 2.5 Flash",
        "qwen/qwen3.8-27b": "Qwen 3.8 27B",
        "google/gemma-4-31b-it:free": "Gemma 4 31B",
        "openai/gpt-oss-120b": "GPT OSS 120B",
        "qwen/qwen3-coder-next": "Qwen 3 Coder Next",
        "deepseek/deepseek-chat": "DeepSeek Chat",
        "mistralai/codestral-2508": "Codestral 2508",
        "openai/gpt-5-mini": "GPT-5 Mini",
        "google/gemini-3-flash-preview": "Gemini 3 Flash",
        "google/gemini-3.8-flash": "Gemini 3.8 Flash",
        "google/gemini-helium": "Gemini 4 Helium",
        "anthropic/claude-sonnet-5.6": "Claude Sonnet 5.6",
        "openai/gpt-6.3-astra": "ChatGPT 6.3 Astra",
    }
    MODEL_TIERS: dict = {
        "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf": "free",
        "gemini-2.5-flash": "free",
        "qwen/qwen3.8-27b": "free",
        "google/gemma-4-31b-it:free": "free",
        "openai/gpt-oss-120b": "standard",
        "qwen/qwen3-coder-next": "standard",
        "deepseek/deepseek-chat": "standard",
        "mistralai/codestral-2508": "standard",
        "openai/gpt-5-mini": "top-tier",
        "google/gemini-3-flash-preview": "top-tier",
        "google/gemini-3.8-flash": "top-tier",
        "google/gemini-helium": "frontier",
        "anthropic/claude-sonnet-5.6": "frontier",
        "openai/gpt-6.3-astra": "frontier",
    }
    MODEL_PROVIDERS: dict = {
        "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf": "local",
        "gemini-2.5-flash": "gemini",
        "qwen/qwen3.8-27b": "groq",
        "google/gemma-4-31b-it:free": "openrouter",
        "openai/gpt-oss-120b": "groq",
        "qwen/qwen3-coder-next": "openrouter",
        "deepseek/deepseek-chat": "openrouter",
        "mistralai/codestral-2508": "openrouter",
        "openai/gpt-5-mini": "openrouter",
        "google/gemini-3-flash-preview": "openrouter",
        "google/gemini-3.8-flash": "openrouter",
        "google/gemini-helium": "openrouter",
        "anthropic/claude-sonnet-5.6": "openrouter",
        "openai/gpt-6.3-astra": "openrouter",
    }
    MODEL_WEIGHTS: dict = {
        "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf": 1.0,
        "gemini-2.5-flash": 1.0,
        "qwen/qwen3.8-27b": 1.0,
        "google/gemma-4-31b-it:free": 1.0,
        "openai/gpt-oss-120b": 1.0,
        "qwen/qwen3-coder-next": 1.5,
        "deepseek/deepseek-chat": 2.0,
        "mistralai/codestral-2508": 2.0,
        "openai/gpt-5-mini": 3.0,
        "google/gemini-3-flash-preview": 5.0,
        "google/gemini-3.8-flash": 6.5,
        "google/gemini-helium": 12.5,
        "anthropic/claude-sonnet-5.6": 16.5,
        "openai/gpt-6.3-astra": 66.0,
    }
    # Official context windows (input + output token limit where unified)
    MODEL_CONTEXT_LIMITS: dict = {
        "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf": 2_048,
        "qwen/qwen3.8-27b": 131_072,
        "openai/gpt-oss-120b": 131_072,
        "deepseek/deepseek-chat": 163_840,
        "mistralai/codestral-2508": 256_000,
        "google/gemma-4-31b-it:free": 256_144,
        "qwen/qwen3-coder-next": 262_144,
        "openai/gpt-5-mini": 400_000,
        "anthropic/claude-sonnet-5.6": 1_000_000,
        "gemini-2.5-flash": 1_048_576,
        "google/gemini-3-flash-preview": 1_048_576,
        "google/gemini-3.8-flash": 1_048_576,
        "google/gemini-helium": 1_048_576,
        "openai/gpt-6.3-astra": 1_050_000,
    }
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

        if not self.allowed_origins or "*" in self.allowed_origins:
            raise RuntimeError(
                "ALLOWED_ORIGINS must list explicit HTTPS origins (cannot be empty or '*') in production."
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
