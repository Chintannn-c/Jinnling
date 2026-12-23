import logging
import asyncio
from typing import AsyncGenerator
from app.services import gemini_service, groq_service, orchestrator_service
from app.services.llm_logger import llm_request_scope, llm_stage
from app.prompts.templates import SYSTEM_INSTRUCTION

logger = logging.getLogger(__name__)

async def stream_generate(
    contents: list[dict], 
    type: str = "generate",
    temperature: float = None,
    max_output_tokens: int = None,
    api_key: str = None,
    custom_api_keys: dict = None
) -> AsyncGenerator[str, None]:
    """
    Always-on Orchestration: Queries multiple models in parallel
    and streams the synthesized result.
    """
    with llm_request_scope(stage="chat"):
        try:
            logger.info(f"🚀 [AI Service] Primary stream (Gemini) initiated for: {type}")
            
            # 1. Try Gemini with a strict watchdog timer
            # If Gemini doesn't yield a single chunk in 10s, it's considered failed
            gemini_stream = gemini_service.stream_generate(
                contents,
                temperature=temperature,
                max_output_tokens=max_output_tokens,
                api_key=api_key
            )
            iterator = gemini_stream.__aiter__()
            try:
                # Wait for the first chunk to arrive to verify Gemini is healthy
                first_chunk = await asyncio.wait_for(iterator.__anext__(), timeout=10.0)
                yield first_chunk
                
                # Once started, continue the stream normally
                async for chunk in iterator:
                    yield chunk
            except (asyncio.TimeoutError, Exception) as e:
                logger.error(f"⚠️ Gemini watchdog triggered or failed: {e}. Pivoting to Groq...")
                raise e # Trigger the catch block below for Groq fallback
     
        except Exception as e:
            logger.error(f"Attempting Groq fallback due to: {e}")
            try:
                # 2. Fallback to Groq for reliability
                messages = []
                for item in contents:
                    messages.append({"role": item["role"], "content": "".join([p.get("text", "") for p in item.get("parts", [])])})
                
                with llm_stage("fallback/groq"):
                    async for chunk in groq_service.stream_generate(
                        messages,
                        temperature=temperature,
                        max_tokens=max_output_tokens,
                        api_key=custom_api_keys.get("groq") if custom_api_keys else None
                    ):
                        yield chunk
            except Exception as groq_e:
                logger.error(f"❌ All AI failovers exhausted: {groq_e}")
                yield "AI can't generate answer, please try later"

async def generate(
    contents: list[dict], 
    type: str = "generate",
    temperature: float = None,
    max_output_tokens: int = None,
    deep_mode: bool = False,
) -> str:
    """
    Generate a complete response. Uses multi-agent orchestration only when deep_mode=True.
    """
    if not deep_mode:
        with llm_request_scope(stage="chat"):
            return await gemini_service.generate(contents)

    prompt_text = ""
    for item in contents:
        for part in item.get("parts", []):
            if "text" in part:
                prompt_text += part["text"]

    result = await orchestrator_service.orchestrator.get_parallel_response(
        prompt=prompt_text,
        user_level="intermediate"
    )
    return result["answer"]
