# Code Genie

### Hybrid Multi-Agent AI Coding Assistant

[![FastAPI](https://img.shields.io/badge/FastAPI-005571?style=for-the-badge&logo=fastapi)](https://fastapi.tiangolo.com/)
[![Flutter](https://img.shields.io/badge/Flutter-02569B?style=for-the-badge&logo=flutter)](https://flutter.dev/)
[![MongoDB](https://img.shields.io/badge/MongoDB-47A248?style=for-the-badge&logo=mongodb)](https://www.mongodb.com/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg?style=for-the-badge)](https://opensource.org/licenses/MIT)

**Code Genie** is a full-stack AI coding workspace pairing a calm, reading-first Flutter client with a FastAPI multi-agent backend, hybrid local/cloud agent routing, and automatic failover.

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
- **Decluttered Composer**: Inside-composer file attachment strip, `+` attach menu (file upload, screenshot-to-code, workspace scan), and per-chat `Plan` / `Deep` toggles.
- **Rich Output & Chat Management**: Streamed Markdown, syntax-highlighted code blocks with copy and execution support, smart auto-scroll, and long-press chat deletion.

---

## Technical Stack

| Layer | Technologies |
| :--- | :--- |
| **Frontend** | Flutter, Provider, Google Fonts, Flutter Animate |
| **Backend** | Python 3.12, FastAPI, Motor (Async MongoDB), Uvicorn |
| **Agent Routing** | Hybrid Agent Router, Local Agent Runtime, Multi-Agent Failover |
| **Database & Memory** | MongoDB, Vector Indexing, Optional Redis Cache |
| **Networking** | Server-Sent Events (SSE), WebSockets, Ngrok Secure Tunneling |
| **Security & Evals** | Bcrypt Password Hashing, JWT Auth, Rate Limiting, Security Gateway, Offline Agent Evals |

---

## Quick Start

### 1. Prerequisites
- Flutter SDK (Stable)
- Python 3.12+
- MongoDB (local instance or Docker)
- Optional: Docker & Docker Compose, Ngrok CLI

### 2. Environment Setup
Copy `.env.example` to `backend/.env` and configure your database URL, auth secret, local agent endpoint, and agent credentials:
```bash
cp .env.example backend/.env
```

### 3. Run with Docker Compose
```bash
docker compose up --build
```
The backend will listen on `http://localhost:8000` and connect automatically to the bundled MongoDB container.

### 4. Run Locally (Without Docker)
**Backend:**
```bash
cd backend
pip install -r requirements.txt
python -m uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```

**Optional Ngrok Tunnel (for mobile/remote testing):**
```bash
ngrok http 8000
```

**Frontend (Flutter):**
```bash
flutter pub get
flutter run --dart-define=BASE_URL=http://localhost:8000
```
*(For physical Android devices via ngrok, pass your forwarding URL in `--dart-define=BASE_URL=...`.)*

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
- Never commit `backend/.env`, local `.db`/`.sqlite` files, or secret credentials.
- Prompt injection scanning, request rate limiting, and token-aware agent budgets protect every route.
