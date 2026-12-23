# Jinnling

### Hybrid Multi-Agent AI Coding Assistant

[![FastAPI](https://img.shields.io/badge/FastAPI-005571?style=for-the-badge&logo=fastapi)](https://fastapi.tiangolo.com/)
[![Flutter](https://img.shields.io/badge/Flutter-02569B?style=for-the-badge&logo=flutter)](https://flutter.dev/)
[![MongoDB](https://img.shields.io/badge/MongoDB-47A248?style=for-the-badge&logo=mongodb)](https://www.mongodb.com/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg?style=for-the-badge)](https://opensource.org/licenses/MIT)

**Jinnling** is a full-stack AI coding workspace pairing a calm, reading-first Flutter client with a FastAPI multi-agent backend, hybrid local/cloud agent routing, and automatic failover.

---

## Core Architecture

### Hybrid Agent Router (Local-First + Cloud Escalation)
Every incoming request is classified by a deterministic task router before execution:
1. **Local Agent**: Handles lightweight Q&A, quick edits, formatting, and short explanations on a local inference runtime with a fast health probe and strict first-token timeout.
2. **Cloud Agent Escalation**: Automatically escalates when `Plan` mode, `Deep` mode, attachments, multi-step coding/debugging tasks, or larger payloads are present—or seamlessly whenever the Local Agent is offline or slow.
3. **Failover & Timeout Guard**: Enforces a strict 10-second response guard across cloud agents and gracefully returns a safe fallback message if no agent can respond in time.

### Collaborative Multi-Agent Synthesis Engine
When **Deep** mode is enabled, specialized agents collaborate in parallel and stream progress over Server-Sent Events (SSE):
- **Architect Agent**, **Coding Agent**, **Reviewer Agent**, **Security Agent**, and **Optimizer Agent**
- **Synthesis Engine**: Reconciles competing recommendations by correctness, security, maintainability, and performance into a single coherent answer.

### Calm, Reading-First Flutter UI
- **Unified Design System**: Soft lime-tinted Light mode and true-black Dark mode backed by shared theme tokens (`Inter` for UI controls, `Source Serif 4` for long-form answers).
- **Smooth Streaming & Mobile Haptics**: Single-timer word-by-word reveal buffer with paragraph/stylesheet caching, coalesced auto-scroll, and throttled haptic feedback restricted strictly to native Android and iOS apps (`HapticService`).
- **Decluttered Composer**: Inside-composer file attachment strip, `+` attach menu (file upload, screenshot-to-code, workspace scan), per-chat `Plan` / `Deep` / `Web` toggles, and cross-platform voice input (Groq Whisper).
- **Rich Output & Chat Management**: Streamed Markdown, syntax-highlighted code blocks (highlighted after closing fence) with copy/share/read-aloud (`flutter_tts`), edit/unsend with stream cancellation, smart auto-scroll, and long-press chat deletion.
- **Built-in Code Editor**: Bundled Monaco Editor on editable surfaces (`CodeEditor` widget) with Vim mode, minimap, inline AI completions, linting, format-on-save, and debounced auto-save.
- **Human Support Queue**: MongoDB-backed support tickets under **Settings → Help & FAQ → Contact human support**, with staff access controlled by `SUPPORT_ADMIN_EMAILS`.

### Authentication & Integrations
- **Cross-Platform Auth**: FastAPI JWT sessions backed by MongoDB (`bcrypt`, 2FA email OTP, device session revocation) plus **Google Sign-In via Firebase Auth** (`jinnling-35639`) on Web, Android, and iOS via `POST /api/auth/firebase`.
- **Web Search with Citations**: Optional Tavily integration (`POST /api/web-search` and the chat `Web` toggle) fencing external snippets as untrusted data with inline Markdown citations.
- **Voice-to-Text & Text-to-Speech**: Server-side Groq Whisper STT (`POST /api/voice/transcribe`, 10 MB cap) and zero-backend on-device/browser `flutter_tts` playback.
- **Document Reading (RAG)**: PDF (`pypdf`), DOCX, XLSX, code/text, and image uploads with per-user ChromaDB vector retrieval.

---

## Technical Stack

| Layer | Technologies |
| :--- | :--- |
| **Frontend** | Flutter (Web, Android, iOS), Provider, Google Fonts, Flutter Animate, Monaco Editor, `firebase_auth`, `record`, `flutter_tts` |
| **Backend** | Python 3.12, FastAPI, Motor (Async MongoDB), Uvicorn, `firebase-admin`, `httpx` |
| **Agent Routing** | Hybrid Agent Router, Validated DAG Executor, Multi-Agent Failover |
| **Database & Memory** | MongoDB, ChromaDB Vector Indexing, SQLite Settings, Optional Redis Cache |
| **Integrations** | Tavily Web Search, Groq Whisper STT, Support Ticket Queue |
| **Networking** | Server-Sent Events (SSE), WebSockets |
| **Security & Evals** | Bcrypt Password Hashing, JWT + Revocable Sessions, Rate Limiting, Security Gateway, Offline Agent Evals |

---

## Quick Start

### 1. Prerequisites
- Flutter SDK (Stable)
- Python 3.12+
- MongoDB (local instance or Docker)
- Optional: Docker & Docker Compose, Ngrok CLI

### 2. Environment Setup
Copy `.env.example` to `backend/.env` and fill in your credentials (never commit `backend/.env`):
```bash
cp .env.example backend/.env
```
Key variables for optional features:
- `GEMINI_API_KEY_1` / `GROQ_API_KEY` / `MISTRAL_API_KEY` — AI providers (`GROQ_API_KEY` also powers `GROQ_WHISPER_MODEL=whisper-large-v3-turbo` STT)
- `TAVILY_API_KEY` — live web search with citations (free tier available)
- `SUPPORT_ADMIN_EMAILS` — comma-separated login emails granted staff access to the support queue
- `GOOGLE_CLIENT_ID_WEB` & `FIREBASE_SERVICE_ACCOUNT_PATH` — Firebase Google Sign-In verification on the backend

For local Firebase builds, place your own private config files locally (all gitignored):
- `backend/firebase-service-account.json`
- `android/app/google-services.json`
- `ios/Runner/GoogleService-Info.plist`

### 3. Run Locally
**Backend (Terminal 1):**
```bash
cd backend
pip install -r requirements.txt
python -m uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload --reload-dir app
```
Health check: `http://localhost:8000/api/health`.

**Frontend — Web (Terminal 2):**
```bash
flutter pub get
flutter run -d chrome --web-port=5000
```
*(Use a fixed port like `5000` that matches your Authorized JavaScript origins in Google Cloud Console.)*

**Frontend — Android:**
```bash
flutter run
```
*(In debug mode, `ApiConfig` routes Web to `http://localhost:8000` and Android emulators to `http://10.0.2.2:8000`. For a physical phone on Wi-Fi, pass `--dart-define=BASE_URL=http://<YOUR_LAN_IP>:8000`.)*

### 4. Optional: Docker Compose
```bash
docker compose up --build
```
Starts the backend with bundled MongoDB and ChromaDB services.

---

## Performance Profiling

Uses Flutter's built-in tools (no third-party profiling packages required). Enable the performance overlay in debug or profile builds only (`kReleaseMode` strips it automatically):
```bash
flutter run -d chrome --profile --web-port=5000 --dart-define=PERF_OVERLAY=true
flutter run --profile --dart-define=PERF_OVERLAY=true
```
Open Flutter DevTools → **Performance** and **Widget Rebuild Stats** to measure frame build/raster times and rebuild counts during a long streaming reply with multiple code blocks.

---

## Verification

**Backend tests:**
```bash
cd backend
python -m pytest tests/ -q
```

**Flutter analysis & tests:**
```bash
flutter analyze --no-pub
flutter test --no-pub
```

---

## Security
- Never commit `backend/.env`, `backend/firebase-service-account.json`, `android/app/google-services.json`, `ios/Runner/GoogleService-Info.plist`, local `.db`/`.sqlite` files, or secret credentials.
- Prompt injection scanning, untrusted-data XML fencing, request rate limiting, per-user tenant isolation, and token-aware agent budgets protect every route.
