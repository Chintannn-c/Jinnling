# Jinnling Live User-Side Benchmark Checklist

Run the same 5 prompts side-by-side against **Jinnling** and a reference tool (Open WebUI, LibreChat, Claude, or ChatGPT) in the same browser/network.

## Prompts
1. **Fast short answer:** `Write a Python function to reverse words in a sentence.`
2. **Long multi-code-block reply:** `Build a FastAPI CRUD endpoint with Pydantic v2 models and pytest tests.`
3. **Debug with stack trace:** Paste a real `RenderFlex overflowed` or FastAPI `422` error.
4. **Stop mid-stream:** Trigger #2 and click **Stop** ~2 seconds after the first token.
5. **Drop & resume:** Start #2, toggle network offline for ~2 seconds, then reconnect.

## Metrics to Record
| Prompt | Tool | TTFT (ms) | Perceived Smoothness (1–5) | Stop→Reset (ms) | Error / Resume OK? |
| :--- | :--- | :---: | :---: | :---: | :---: |
| #1 Short | Jinnling | | | N/A | |
| #2 Long | Jinnling | | | N/A | |
| #3 Debug | Jinnling | | | N/A | |
| #4 Stop | Jinnling | | | | |
| #5 Resume | Jinnling | | | N/A | |

## Automated Prompt Regression Check
- **Offline (zero cost):** `python -m pytest backend/tests/test_security_and_config.py -k promptfoo -q`
- **Live Ollama (free, local):** `PROMPTFOO_OLLAMA=1 npx promptfoo eval -c evals/promptfooconfig.yaml`
